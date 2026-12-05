import CoreMedia
import Foundation

/// One binary message of `WS /camera/live` (`api/live-video-v1.md`): flags, a big-endian
/// presentation time in microseconds, then the access unit as Annex B NAL units.
public struct LiveVideoFrame: Equatable, Sendable {
  public let keyframe: Bool
  public let discontinuity: Bool
  public let ptsMicroseconds: UInt64
  public let payload: Data

  static let headerSize = 9

  public init(keyframe: Bool, discontinuity: Bool, ptsMicroseconds: UInt64, payload: Data) {
    self.keyframe = keyframe
    self.discontinuity = discontinuity
    self.ptsMicroseconds = ptsMicroseconds
    self.payload = payload
  }

  /// Parses a message; `nil` when it is shorter than the header.
  public init?(message: Data) {
    guard message.count > Self.headerSize else { return nil }
    let bytes = [UInt8](message.prefix(Self.headerSize))
    keyframe = bytes[0] & 0x01 != 0
    discontinuity = bytes[0] & 0x02 != 0
    ptsMicroseconds = bytes[1...].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    payload = Data(message.dropFirst(Self.headerSize))
  }
}

/// Splits Annex B byte streams into NAL units (without start codes).
public enum AnnexB {
  public static func split(_ data: Data) -> [Data] {
    let bytes = [UInt8](data)
    var units: [Data] = []
    var start: Int?
    var index = 0
    while index + 2 < bytes.count {
      if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
        if let start { units.append(unit(bytes, start, index)) }
        index += 3
        start = index
      } else {
        index += 1
      }
    }
    if let start, start < bytes.count { units.append(unit(bytes, start, bytes.count)) }
    return units.filter { !$0.isEmpty }
  }

  /// A NAL unit never ends in a zero byte, so trailing zeros belong to the next (4-byte) start code.
  private static func unit(_ bytes: [UInt8], _ start: Int, _ end: Int) -> Data {
    var end = end
    while end > start, bytes[end - 1] == 0 { end -= 1 }
    return Data(bytes[start..<end])
  }
}

public enum H264FramerError: Error, Equatable {
  case formatDescription(OSStatus)
  case blockBuffer(OSStatus)
  case sampleBuffer(OSStatus)
}

/// Turns live frames into `CMSampleBuffer`s for `AVSampleBufferDisplayLayer`: tracks SPS/PPS,
/// rewrites Annex B to AVCC (4-byte lengths) and marks every sample for immediate display.
public struct H264Framer {
  private var sps: Data?
  private var pps: Data?
  public private(set) var format: CMVideoFormatDescription?
  private var needKeyframe = true

  public init() {}

  /// Wait for the next keyframe, e.g. after a discontinuity or a decoder flush.
  public mutating func reset() {
    needKeyframe = true
  }

  /// The sample for a frame, or `nil` while waiting for a keyframe with parameter sets.
  public mutating func sample(for frame: LiveVideoFrame) throws -> CMSampleBuffer? {
    var newSPS: Data?
    var newPPS: Data?
    var slices: [Data] = []
    for unit in AnnexB.split(frame.payload) {
      switch unit[unit.startIndex] & 0x1F {
      case 7: newSPS = unit
      case 8: newPPS = unit
      case 9: continue  // access unit delimiter
      default: slices.append(unit)
      }
    }
    if let newSPS, let newPPS, format == nil || newSPS != sps || newPPS != pps {
      format = try Self.makeFormat(sps: newSPS, pps: newPPS)
      sps = newSPS
      pps = newPPS
    }
    if needKeyframe {
      guard frame.keyframe, format != nil else { return nil }
      needKeyframe = false
    }
    guard let format, !slices.isEmpty else { return nil }
    return try Self.makeSample(slices: slices, format: format, frame: frame)
  }

  static func makeFormat(sps: Data, pps: Data) throws -> CMVideoFormatDescription {
    var format: CMVideoFormatDescription?
    let status = sps.withUnsafeBytes { spsBytes in
      pps.withUnsafeBytes { ppsBytes in
        let pointers = [
          spsBytes.bindMemory(to: UInt8.self).baseAddress!,
          ppsBytes.bindMemory(to: UInt8.self).baseAddress!,
        ]
        let sizes = [sps.count, pps.count]
        return CMVideoFormatDescriptionCreateFromH264ParameterSets(
          allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: pointers,
          parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &format)
      }
    }
    guard status == noErr, let format else { throw H264FramerError.formatDescription(status) }
    return format
  }

  static func makeSample(slices: [Data], format: CMVideoFormatDescription, frame: LiveVideoFrame) throws
    -> CMSampleBuffer
  {
    var avcc = Data(capacity: slices.reduce(0) { $0 + $1.count + 4 })
    for slice in slices {
      var length = UInt32(slice.count).bigEndian
      withUnsafeBytes(of: &length) { avcc.append(contentsOf: $0) }
      avcc.append(slice)
    }
    var block: CMBlockBuffer?
    var status = CMBlockBufferCreateWithMemoryBlock(
      allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: avcc.count, blockAllocator: kCFAllocatorDefault,
      customBlockSource: nil, offsetToData: 0, dataLength: avcc.count, flags: kCMBlockBufferAssureMemoryNowFlag,
      blockBufferOut: &block)
    guard status == noErr, let block else { throw H264FramerError.blockBuffer(status) }
    status = avcc.withUnsafeBytes {
      CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count)
    }
    guard status == noErr else { throw H264FramerError.blockBuffer(status) }

    var timing = CMSampleTimingInfo(
      duration: .invalid, presentationTimeStamp: CMTime(value: Int64(clamping: frame.ptsMicroseconds), timescale: 1_000_000),
      decodeTimeStamp: .invalid)
    var size = avcc.count
    var sample: CMSampleBuffer?
    status = CMSampleBufferCreateReady(
      allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
      sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
      sampleBufferOut: &sample)
    guard status == noErr, let sample else { throw H264FramerError.sampleBuffer(status) }
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
      CFArrayGetCount(attachments) > 0
    {
      let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
      // Live view: show each picture as soon as it is decoded instead of on a presentation clock.
      CFDictionarySetValue(
        dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
        Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
      if !frame.keyframe {
        CFDictionarySetValue(
          dictionary, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
          Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
      }
    }
    return sample
  }
}
