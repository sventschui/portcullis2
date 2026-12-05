import CoreBluetooth
import Foundation

enum SetupGATT {
  static let service = CBUUID(string: "6f7a0000-8e9f-4b15-a0a1-2c3d4e5f6071")
  static let info = CBUUID(string: "6f7a0001-8e9f-4b15-a0a1-2c3d4e5f6071")
  static let rx = CBUUID(string: "6f7a0002-8e9f-4b15-a0a1-2c3d4e5f6071")
  static let tx = CBUUID(string: "6f7a0003-8e9f-4b15-a0a1-2c3d4e5f6071")
}

/// Errors surfaced to the app by `code`; they never carry key material or payloads.
struct DeviceError: Error, Equatable {
  let code: String
  static let disconnected = DeviceError(code: "BLE_DISCONNECTED")
  static let timeout = DeviceError(code: "BLE_TIMEOUT")
  static let unavailable = DeviceError(code: "BLUETOOTH_UNAVAILABLE")
  static let notConnected = DeviceError(code: "NOT_CONNECTED")
  static let invalidInfo = DeviceError(code: "INVALID_DEVICE_INFO")
  static let windowClosed = DeviceError(code: "SETUP_WINDOW_CLOSED")
  static let protocolError = DeviceError(code: "PROTOCOL_ERROR")
  static let handshakeFailed = DeviceError(code: "HANDSHAKE_FAILED")
  static let identityChanged = DeviceError(code: "DEVICE_IDENTITY_CHANGED")
  static let unknownPeripheral = DeviceError(code: "UNKNOWN_PERIPHERAL")
  static let busy = DeviceError(code: "SETUP_BUSY")
}

/// Public info characteristic (schema `info` in `api/ble-setup-v1.schema.json`). Its fields are
/// untrusted hints until `session.open` confirms them; unknown fields are ignored.
struct DeviceInfo {
  let deviceId: UUID
  /// Nil when this boot has no admission window (owned, or BLE not ready yet).
  let windowId: UUID?
  let owned: Bool
  let admissionRemainingSeconds: Int

  static func parse(_ data: Data) throws -> DeviceInfo {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      (object["protocol_major"] as? Int ?? 1) == 1,
      (object["mode"] as? String ?? "setup") == "setup",
      let device = (object["device_id"] as? String).flatMap(UUID.init(uuidString:)),
      object.keys.contains("window_id"),
      let owned = object["owned"] as? Bool,
      let remaining = object["admission_remaining_seconds"] as? Int, remaining >= 0
    else { throw DeviceError.invalidInfo }
    let window: UUID?
    if object["window_id"] is NSNull {
      window = nil
    } else {
      guard let parsed = (object["window_id"] as? String).flatMap(UUID.init(uuidString:)) else {
        throw DeviceError.invalidInfo
      }
      window = parsed
    }
    return DeviceInfo(deviceId: device, windowId: window, owned: owned, admissionRemainingSeconds: remaining)
  }
}

/// A one-shot continuation that may be resumed from a callback or a timeout, whichever is first.
private final class Slot<T> {
  private var continuation: CheckedContinuation<T, Error>?
  init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
  var isPending: Bool { continuation != nil }
  func resume(_ result: Result<T, Error>) {
    continuation?.resume(with: result)
    continuation = nil
  }
}

private actor SerialGate {
  private var busy = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  func enter() async {
    if !busy {
      busy = true
      return
    }
    await withCheckedContinuation { waiters.append($0) }
  }
  func leave() {
    if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
  }
}

/// CoreBluetooth central for the setup service: scan, connect, framed records, Noise XX.
/// All CoreBluetooth state lives on `queue`.
///
/// `@unchecked Sendable`: every mutable property is read and written only on the serial `queue`
/// (CoreBluetooth delivers its delegate callbacks there too), and `emit` is assigned once by the
/// owner before the first call. `gate` is an actor and `reassembler` is touched only on `queue`.
final class SetupCentral: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate, @unchecked Sendable {
  /// Assign once, before any other call; it is invoked on `queue`.
  var emit: (String, [String: Any]) -> Void = { _, _ in }

  private let queue = DispatchQueue(label: "portcullis.ble")
  private var central: CBCentralManager?
  private var known: [UUID: CBPeripheral] = [:]
  private var peripheral: CBPeripheral?
  private var characteristics: [CBUUID: CBCharacteristic] = [:]
  private var channel: NoiseInitiatorChannel?
  private var connectedDevice: DeviceInfo?
  private let reassembler = Reassembler()
  private var nextMessageId: UInt16 = 1
  private var userDisconnect = false
  /// Peripherals we cancelled ourselves; their late disconnect callback must not reset a newer link.
  private var cancelled: Set<UUID> = []
  private let gate = SerialGate()

  private var stateSlots: [Slot<CBManagerState>] = []
  private var linkSlot: Slot<Void>?
  private var readSlot: Slot<Data>?
  private var writeSlot: Slot<Void>?
  private var recordSlot: (messageId: UInt16, slot: Slot<SetupRecord>)?
  /// The reply a request is waiting for is registered before its fragments are written, because
  /// a fast server can answer before the continuation that installs `recordSlot` has run.
  private var awaitedMessageId: UInt16?
  private var earlyRecord: SetupRecord?

  // MARK: Public API

  func bluetoothState() async -> String {
    let state = (try? await managerState()) ?? .unknown
    return Self.describe(state)
  }

  func startScan() async throws {
    guard try await managerState() == .poweredOn else { throw DeviceError.unavailable }
    queue.async {
      self.central?.scanForPeripherals(
        withServices: [SetupGATT.service],
        options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
      )
    }
  }

  func stopScan() {
    queue.async { self.central?.stopScan() }
  }

  /// Connects, reads the info characteristic, sends the prelude and runs the Noise handshake.
  /// A pinned device whose BLE key differs fails with `DEVICE_IDENTITY_CHANGED`.
  func connect(peripheralId: String) async throws -> [String: Any] {
    await gate.enter()
    defer { Task { await gate.leave() } }
    guard try await managerState() == .poweredOn else { throw DeviceError.unavailable }
    guard let id = UUID(uuidString: peripheralId) else { throw DeviceError.unknownPeripheral }
    await teardown(userInitiated: true)
    do {
      // Inside the do/catch so a link that never comes up cancels the pending `central.connect`.
      try await wait(timeout: 15, failure: .timeout) { (slot: Slot<Void>) in
        let target = self.known[id] ?? self.central?.retrievePeripherals(withIdentifiers: [id]).first
        guard let target, let central = self.central else {
          slot.resume(.failure(DeviceError.unknownPeripheral))
          return
        }
        self.userDisconnect = false
        self.peripheral = target
        target.delegate = self
        self.linkSlot = slot
        central.connect(target)
      }
      let infoData = try await wait(timeout: 10, failure: .timeout) { (slot: Slot<Data>) in
        guard let peripheral = self.peripheral, let info = self.characteristics[SetupGATT.info] else {
          slot.resume(.failure(DeviceError.protocolError))
          return
        }
        self.readSlot = slot
        peripheral.readValue(for: info)
      }
      let info = try DeviceInfo.parse(infoData)
      guard let window = info.windowId, !info.owned else { throw DeviceError.windowClosed }
      let deviceId = info.deviceId.uuidString.lowercased()
      let identity = try ClientIdentity.loadOrCreate(deviceId: deviceId)
      let channel = try NoiseInitiatorChannel(
        staticKey: identity.privateKey,
        prologue: SetupPrologue.make(device: info.deviceId, window: window, client: identity.clientId)
      )
      _ = try await send(kind: .prelude, payload: Data(identity.clientId.rawBytes), expectReply: false)
      guard
        let reply = try await send(kind: .handshake, payload: try channel.writeMessage1(), expectReply: true),
        reply.kind == .handshake
      else { throw DeviceError.protocolError }
      let remoteKey: Data
      do {
        remoteKey = try channel.readMessage2(reply.payload)
      } catch {
        throw DeviceError.handshakeFailed
      }
      do {
        try TrustRecord.checkHandshakeKey(existing: try TrustStore.shared.record(deviceId), key: remoteKey)
      } catch TrustError.identityChanged {
        throw DeviceError.identityChanged
      }
      _ = try await send(kind: .handshake, payload: try channel.writeMessage3(), expectReply: false)
      queue.sync {
        self.channel = channel
        self.connectedDevice = info
      }
      return [
        "peripheralId": peripheralId,
        "deviceId": deviceId,
        "windowId": window.uuidString.lowercased(),
        "name": queue.sync { self.peripheral?.name } ?? "",
        "blePublicKey": remoteKey.base64EncodedString(),
      ]
    } catch {
      await teardown(userInitiated: true)
      if let error = error as? DeviceError { throw error }
      if error is FramingError || error is NoiseChannelError { throw DeviceError.protocolError }
      throw error
    }
  }

  /// Sends one UTF-8 JSON envelope over the encrypted channel and returns the decrypted reply.
  func request(_ json: String, timeout: TimeInterval) async throws -> String {
    await gate.enter()
    defer { Task { await gate.leave() } }
    guard let channel = queue.sync(execute: { self.channel }) else { throw DeviceError.notConnected }
    let ciphertext = try channel.encrypt(Data(json.utf8))
    let reply: SetupRecord?
    do {
      reply = try await send(kind: .transport, payload: ciphertext, expectReply: true, timeout: timeout)
    } catch let error as DeviceError where error == .timeout {
      // The late reply would arrive against a receive nonce that never advanced, so the channel is unusable.
      await loseConnection()
      throw error
    }
    guard let reply, reply.kind == .transport else { throw DeviceError.protocolError }
    do {
      return String(decoding: try channel.decrypt(reply.payload), as: UTF8.self)
    } catch {
      await loseConnection()
      throw DeviceError.protocolError
    }
  }

  /// The authenticated static key of the connected device, if the handshake completed.
  func handshakeKey(deviceId: String) -> Data? {
    queue.sync {
      guard connectedDevice?.deviceId.uuidString.lowercased() == deviceId.lowercased() else { return nil }
      return channel?.remoteStatic
    }
  }

  func disconnect() async {
    await teardown(userInitiated: true)
  }

  // MARK: Records

  private func send(
    kind: RecordKind,
    payload: Data,
    expectReply: Bool,
    timeout: TimeInterval = 15
  ) async throws -> SetupRecord? {
    let (messageId, fragments): (UInt16, [Data]) = try queue.sync {
      guard let peripheral = self.peripheral, peripheral.state == .connected else { throw DeviceError.disconnected }
      let messageId = self.nextMessageId
      self.nextMessageId = self.nextMessageId == UInt16.max ? 1 : self.nextMessageId + 1
      self.awaitedMessageId = expectReply ? messageId : nil
      self.earlyRecord = nil
      let size = Framing.fragmentSize(maximumWriteLength: peripheral.maximumWriteValueLength(for: .withoutResponse))
      return (messageId, try Framing.fragment(SetupRecord(kind: kind, messageId: messageId, payload: payload), fragmentSize: size))
    }
    for fragment in fragments {
      try await wait(timeout: 10, failure: .timeout) { (slot: Slot<Void>) in
        guard let peripheral = self.peripheral, let rx = self.characteristics[SetupGATT.rx] else {
          slot.resume(.failure(DeviceError.disconnected))
          return
        }
        self.writeSlot = slot
        peripheral.writeValue(fragment, for: rx, type: .withResponse)
      }
    }
    guard expectReply else { return nil }
    return try await wait(timeout: timeout, failure: .timeout) { (slot: Slot<SetupRecord>) in
      if let early = self.earlyRecord, early.messageId == messageId {
        self.earlyRecord = nil
        self.awaitedMessageId = nil
        slot.resume(.success(early))
        return
      }
      self.recordSlot = (messageId, slot)
    }
  }

  private func wait<T>(
    timeout: TimeInterval,
    failure: DeviceError,
    start: @escaping (Slot<T>) -> Void
  ) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async {
        let slot = Slot(continuation)
        start(slot)
        self.queue.asyncAfter(deadline: .now() + timeout) {
          if slot.isPending { slot.resume(.failure(failure)) }
        }
      }
    }
  }

  private func managerState() async throws -> CBManagerState {
    try await wait(timeout: 5, failure: .unavailable) { (slot: Slot<CBManagerState>) in
      if self.central == nil {
        self.central = CBCentralManager(
          delegate: self,
          queue: self.queue,
          options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )
      }
      if let central = self.central, central.state != .unknown, central.state != .resetting {
        slot.resume(.success(central.state))
      } else {
        self.stateSlots.append(slot)
      }
    }
  }

  private func teardown(userInitiated: Bool) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      queue.async {
        self.userDisconnect = userInitiated
        if let peripheral = self.peripheral, peripheral.state != .disconnected {
          self.cancelled.insert(peripheral.identifier)
          self.central?.cancelPeripheralConnection(peripheral)
        }
        self.reset(error: DeviceError.disconnected)
        continuation.resume()
      }
    }
  }

  /// Drops the link after a failure the controller must hear about: it reconnects on `onConnectionLost`.
  private func loseConnection() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      queue.async {
        self.dropEstablishedLink()
        continuation.resume()
      }
    }
  }

  /// Must run on `queue`. Emits `onConnectionLost` once, and only for an established channel.
  private func dropEstablishedLink() {
    guard let peripheral else { return }
    userDisconnect = false
    cancelled.insert(peripheral.identifier)
    central?.cancelPeripheralConnection(peripheral)
    let wasEstablished = channel != nil
    recordSlot?.slot.resume(.failure(DeviceError.protocolError))
    recordSlot = nil
    reset(error: DeviceError.disconnected)
    if wasEstablished { emit("onConnectionLost", ["peripheralId": peripheral.identifier.uuidString]) }
  }

  /// Must run on `queue`.
  private func reset(error: Error) {
    peripheral = nil
    characteristics = [:]
    channel = nil
    connectedDevice = nil
    reassembler.reset()
    linkSlot?.resume(.failure(error))
    readSlot?.resume(.failure(error))
    writeSlot?.resume(.failure(error))
    awaitedMessageId = nil
    earlyRecord = nil
    recordSlot?.slot.resume(.failure(error))
    linkSlot = nil
    readSlot = nil
    writeSlot = nil
    recordSlot = nil
  }

  private static func describe(_ state: CBManagerState) -> String {
    switch state {
    case .poweredOn: return "poweredOn"
    case .poweredOff: return "poweredOff"
    case .unauthorized: return "unauthorized"
    case .unsupported: return "unsupported"
    case .resetting: return "resetting"
    default: return "unknown"
    }
  }

  // MARK: CBCentralManagerDelegate

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    emit("onBluetoothState", ["state": Self.describe(central.state)])
    if central.state != .unknown && central.state != .resetting {
      let waiting = stateSlots
      stateSlots = []
      waiting.forEach { $0.resume(.success(central.state)) }
    }
    if central.state != .poweredOn, peripheral != nil {
      reset(error: DeviceError.disconnected)
    }
  }

  func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi RSSI: NSNumber
  ) {
    known[peripheral.identifier] = peripheral
    let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? ""
    emit("onDeviceFound", ["peripheralId": peripheral.identifier.uuidString, "name": name, "rssi": RSSI.intValue])
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    peripheral.discoverServices([SetupGATT.service])
  }

  func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    linkSlot?.resume(.failure(DeviceError.disconnected))
    linkSlot = nil
  }

  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    if cancelled.remove(peripheral.identifier) != nil { return }
    guard peripheral.identifier == self.peripheral?.identifier else { return }
    let wasEstablished = channel != nil
    reset(error: DeviceError.disconnected)
    if !userDisconnect && wasEstablished {
      emit("onConnectionLost", ["peripheralId": peripheral.identifier.uuidString])
    }
  }

  // MARK: CBPeripheralDelegate

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == SetupGATT.service }) else {
      linkSlot?.resume(.failure(DeviceError.protocolError))
      linkSlot = nil
      return
    }
    peripheral.discoverCharacteristics([SetupGATT.info, SetupGATT.rx, SetupGATT.tx], for: service)
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    for characteristic in service.characteristics ?? [] {
      characteristics[characteristic.uuid] = characteristic
    }
    guard error == nil, let tx = characteristics[SetupGATT.tx], characteristics[SetupGATT.rx] != nil,
      characteristics[SetupGATT.info] != nil
    else {
      linkSlot?.resume(.failure(DeviceError.protocolError))
      linkSlot = nil
      return
    }
    peripheral.setNotifyValue(true, for: tx)
  }

  func peripheral(
    _ peripheral: CBPeripheral,
    didUpdateNotificationStateFor characteristic: CBCharacteristic,
    error: Error?
  ) {
    guard characteristic.uuid == SetupGATT.tx else { return }
    linkSlot?.resume(error == nil && characteristic.isNotifying ? .success(()) : .failure(DeviceError.protocolError))
    linkSlot = nil
  }

  func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
    // The Pi serves one phone at a time: while another phone holds the link, RX writes fail
    // with the ATT error BlueZ maps from org.bluez.Error.InProgress.
    let failure: DeviceError = (error as NSError?)?.domain == CBATTErrorDomain ? .busy : .disconnected
    writeSlot?.resume(error == nil ? .success(()) : .failure(failure))
    writeSlot = nil
  }

  func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
    if characteristic.uuid == SetupGATT.info {
      readSlot?.resume(error == nil ? .success(characteristic.value ?? Data()) : .failure(DeviceError.protocolError))
      readSlot = nil
      return
    }
    guard characteristic.uuid == SetupGATT.tx, error == nil, let value = characteristic.value else { return }
    do {
      guard let record = try reassembler.feed(value) else { return }
      // One record in flight: a reply must echo the outstanding message ID.
      guard record.messageId == awaitedMessageId else { throw FramingError.foreignFragment }
      guard let pending = recordSlot, pending.messageId == record.messageId else {
        // The reply beat the registration of its waiter; hand it over when that runs.
        earlyRecord = record
        return
      }
      recordSlot = nil
      awaitedMessageId = nil
      pending.slot.resume(.success(record))
    } catch {
      dropEstablishedLink()
    }
  }
}
