import Foundation

/// Record kinds from `api/ble-setup-v1.md` § Framing.
enum RecordKind: UInt8 {
  case prelude = 0
  case handshake = 1
  case transport = 2
}

struct SetupRecord: Equatable {
  let kind: RecordKind
  let messageId: UInt16
  let payload: Data
}

enum FramingError: Error, Equatable {
  case shortFragment
  case unknownKind
  case invalidNumbering
  case notRecordStart
  case foreignFragment
  case outOfOrder
  case longerThanDeclared
  case shorterThanDeclared
  case recordTooLarge
  case fragmentSizeTooSmall
  case recordTimedOut
}

/// 9-byte big-endian header `kind(u8) message_id(u16) fragment_index(u16) fragment_count(u16)
/// total_bytes(u16)`, then payload. One record per direction is in flight at a time.
enum Framing {
  static let headerSize = 9
  static let maxRecordBytes = 4096
  static let maxFragmentBytes = 244
  static let reassemblyTimeout: TimeInterval = 10

  /// `min(att_mtu - 3, 244)`, header included. CoreBluetooth reports `att_mtu - 3` as the
  /// maximum write-without-response length.
  static func fragmentSize(maximumWriteLength: Int) -> Int {
    max(headerSize + 1, min(maximumWriteLength, maxFragmentBytes))
  }

  static func fragment(_ record: SetupRecord, fragmentSize: Int) throws -> [Data] {
    guard fragmentSize > headerSize else { throw FramingError.fragmentSizeTooSmall }
    let payload = [UInt8](record.payload)
    guard payload.count <= maxRecordBytes else { throw FramingError.recordTooLarge }
    let chunk = fragmentSize - headerSize
    var pieces: [ArraySlice<UInt8>] = stride(from: 0, to: payload.count, by: chunk).map {
      payload[$0..<min($0 + chunk, payload.count)]
    }
    if pieces.isEmpty { pieces = [[]] }
    return pieces.enumerated().map { index, piece in
      var bytes: [UInt8] = [record.kind.rawValue]
      bytes += bigEndian(record.messageId)
      bytes += bigEndian(UInt16(index))
      bytes += bigEndian(UInt16(pieces.count))
      bytes += bigEndian(UInt16(payload.count))
      bytes += piece
      return Data(bytes)
    }
  }

  private static func bigEndian(_ value: UInt16) -> [UInt8] {
    [UInt8(value >> 8), UInt8(value & 0xff)]
  }
}

/// Strict in-order reassembly of one record at a time. Any violation resets and throws, and the
/// caller drops the connection.
final class Reassembler {
  private let clock: () -> TimeInterval
  private let timeout: TimeInterval
  private var kind: RecordKind?
  private var messageId: UInt16 = 0
  private var count = 0
  private var total = 0
  private var next = 0
  private var buffer: [UInt8] = []
  private var started: TimeInterval = 0

  init(
    clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    timeout: TimeInterval = Framing.reassemblyTimeout
  ) {
    self.clock = clock
    self.timeout = timeout
  }

  func reset() {
    kind = nil
    messageId = 0
    count = 0
    total = 0
    next = 0
    buffer = []
    started = 0
  }

  /// True while a partial record has been waiting longer than the timeout.
  var isStale: Bool {
    kind != nil && clock() - started > timeout
  }

  func feed(_ data: Data) throws -> SetupRecord? {
    do {
      return try process([UInt8](data))
    } catch {
      reset()
      throw error
    }
  }

  private func process(_ bytes: [UInt8]) throws -> SetupRecord? {
    guard bytes.count >= Framing.headerSize else { throw FramingError.shortFragment }
    guard let fragmentKind = RecordKind(rawValue: bytes[0]) else { throw FramingError.unknownKind }
    let fragmentMessageId = UInt16(bytes[1]) << 8 | UInt16(bytes[2])
    let index = Int(UInt16(bytes[3]) << 8 | UInt16(bytes[4]))
    let fragmentCount = Int(UInt16(bytes[5]) << 8 | UInt16(bytes[6]))
    let totalBytes = Int(UInt16(bytes[7]) << 8 | UInt16(bytes[8]))
    guard fragmentCount > 0, index < fragmentCount, totalBytes <= Framing.maxRecordBytes else {
      throw FramingError.invalidNumbering
    }
    // A record incomplete for too long violates the contract; the caller drops the connection.
    if isStale { throw FramingError.recordTimedOut }
    if kind == nil {
      guard index == 0 else { throw FramingError.notRecordStart }
      kind = fragmentKind
      messageId = fragmentMessageId
      count = fragmentCount
      total = totalBytes
      started = clock()
    } else if fragmentKind != kind || fragmentMessageId != messageId || fragmentCount != count
      || totalBytes != total
    {
      throw FramingError.foreignFragment
    } else if index != next {
      throw FramingError.outOfOrder
    }
    buffer += bytes[Framing.headerSize...]
    next = index + 1
    guard buffer.count <= total else { throw FramingError.longerThanDeclared }
    guard next == count else { return nil }
    guard buffer.count == total, let recordKind = kind else { throw FramingError.shorterThanDeclared }
    let record = SetupRecord(kind: recordKind, messageId: messageId, payload: Data(buffer))
    reset()
    return record
  }
}
