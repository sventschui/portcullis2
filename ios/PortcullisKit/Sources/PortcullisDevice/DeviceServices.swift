import Foundation

/// A failure with the stable code the app branches on (`BLE_TIMEOUT`, `TLS_UNTRUSTED`, …). It never
/// carries key material, payloads or server text.
public struct DeviceFailure: Error, Equatable, Sendable {
  public let code: String
  public init(code: String) { self.code = code }
}

public enum BluetoothState: String, Sendable {
  case poweredOn, poweredOff, unauthorized, unsupported, resetting, unknown
}

public struct NearbyDevice: Equatable, Hashable, Sendable {
  public let peripheralId: String
  public let name: String
  public let rssi: Int
  public init(peripheralId: String, name: String, rssi: Int) {
    self.peripheralId = peripheralId
    self.name = name
    self.rssi = rssi
  }
}

public struct ConnectedDevice: Equatable, Sendable {
  public let peripheralId: String
  public let deviceId: String
  public let windowId: String
  public let name: String

  public init(peripheralId: String, deviceId: String, windowId: String, name: String) {
    self.peripheralId = peripheralId
    self.deviceId = deviceId
    self.windowId = windowId
    self.name = name
  }
}

/// `endpoint.get` over the encrypted BLE session.
public struct SetupEndpoint: Equatable, Sendable {
  public let hostname: String
  public let port: Int
  public let caDerBase64: String
  public let caSha256: String
  public let blePublicKeyBase64: String
  public init(hostname: String, port: Int, caDerBase64: String, caSha256: String, blePublicKeyBase64: String) {
    self.hostname = hostname
    self.port = port
    self.caDerBase64 = caDerBase64
    self.caSha256 = caSha256
    self.blePublicKeyBase64 = blePublicKeyBase64
  }
}

public struct TrustedDevice: Equatable, Sendable {
  public let deviceId: String
  public let hostname: String
  public let port: Int

  public init(deviceId: String, hostname: String, port: Int) {
    self.deviceId = deviceId
    self.hostname = hostname
    self.port = port
  }
}

/// A Portcullis found through Bonjour (`_portcullis._tcp`). Nothing about it is trusted.
public struct DiscoveredDevice: Equatable, Hashable, Sendable {
  public let deviceId: String
  public let name: String
  public let host: String
  public let port: Int
  public init(deviceId: String, name: String, host: String, port: Int) {
    self.deviceId = deviceId
    self.name = name
    self.host = host
    self.port = port
  }
}

/// What an invite link for a pinned device needs.
public struct DeviceLinkInfo: Equatable, Sendable {
  public let hostname: String
  public let port: Int
  /// SHA-256 of the CA's SubjectPublicKeyInfo, lowercase hex.
  public let caFingerprint: String
  /// The current IPv4 address of the hostname, when it resolves.
  public let address: String?

  public init(hostname: String, port: Int, caFingerprint: String, address: String?) {
    self.hostname = hostname
    self.port = port
    self.caFingerprint = caFingerprint
    self.address = address
  }
}

/// A response from a Portcullis that is not trusted yet, with the fingerprint of the CA it presented.
public struct ObservedResponse: Sendable {
  public let status: Int
  public let body: Data
  public let caFingerprint: String

  public init(status: Int, body: Data, caFingerprint: String) {
    self.status = status
    self.body = body
    self.caFingerprint = caFingerprint
  }
}

public enum DeviceEvent: Equatable, Sendable {
  case bluetoothState(BluetoothState)
  case deviceFound(NearbyDevice)
  case connectionLost(peripheralId: String)
  case deviceDiscovered(DiscoveredDevice)
  case deviceLost(name: String)
}

public enum WebSocketEvent: Equatable, Sendable {
  case open
  case message(String)
  case error
  case close
}

/// A WebSocket on a device's pinned-trust session. `events` finishes after `.close`.
public final class DeviceWebSocket: @unchecked Sendable {
  public let events: AsyncStream<WebSocketEvent>
  private let closeHandler: () -> Void

  init(events: AsyncStream<WebSocketEvent>, close: @escaping () -> Void) {
    self.events = events
    self.closeHandler = close
  }

  public func close() { closeHandler() }
}

/// The phone side of every app-to-Pi channel: BLE setup, pinned HTTPS, WebSocket and media, invite
/// pinning, observed connections and OPAQUE. Ported from the Expo module's bridge
/// (`app/modules/portcullis-device/ios/PortcullisDeviceModule.swift`); errors surface as
/// `DeviceFailure` with the same codes.
public final class DeviceServices: @unchecked Sendable {
  public static let shared = DeviceServices()

  private let central = SetupCentral()
  private let sessions = TrustedSessions()
  private lazy var media = MediaProxy(sessions: sessions)
  private let logins = OpaqueLogins()
  private let browser = PortcullisBrowser()
  private let lock = NSLock()
  private var subscribers: [UUID: AsyncStream<DeviceEvent>.Continuation] = [:]
  private var sockets: [String: AsyncStream<WebSocketEvent>.Continuation] = [:]

  init() {
    central.emit = { [weak self] name, body in self?.forward(name, body) }
    browser.emit = { [weak self] name, body in self?.forward(name, body) }
    sessions.onWebSocketEvent = { [weak self] type, body in self?.socketEvent(type, body) }
  }

  /// BLE and Bonjour events; every caller gets its own stream.
  public func events() -> AsyncStream<DeviceEvent> {
    let id = UUID()
    return AsyncStream { continuation in
      lock.lock()
      subscribers[id] = continuation
      lock.unlock()
      continuation.onTermination = { [weak self] _ in
        guard let self else { return }
        self.lock.lock()
        self.subscribers[id] = nil
        self.lock.unlock()
      }
    }
  }

  private func broadcast(_ event: DeviceEvent) {
    lock.lock()
    let targets = Array(subscribers.values)
    lock.unlock()
    targets.forEach { $0.yield(event) }
  }

  private func forward(_ name: String, _ body: [String: Any]) {
    switch name {
    case "onBluetoothState":
      broadcast(.bluetoothState(BluetoothState(rawValue: body["state"] as? String ?? "") ?? .unknown))
    case "onDeviceFound":
      guard let id = body["peripheralId"] as? String else { return }
      broadcast(.deviceFound(NearbyDevice(peripheralId: id, name: body["name"] as? String ?? "", rssi: body["rssi"] as? Int ?? 0)))
    case "onConnectionLost":
      broadcast(.connectionLost(peripheralId: body["peripheralId"] as? String ?? ""))
    case "onDeviceDiscovered":
      guard let deviceId = body["deviceId"] as? String, let name = body["name"] as? String,
        let host = body["host"] as? String, let port = body["port"] as? Int
      else { return }
      broadcast(.deviceDiscovered(DiscoveredDevice(deviceId: deviceId, name: name, host: host, port: port)))
    case "onDeviceLost":
      broadcast(.deviceLost(name: body["name"] as? String ?? ""))
    default:
      break
    }
  }

  // MARK: BLE setup

  public func bluetoothState() async -> BluetoothState {
    BluetoothState(rawValue: await central.bluetoothState()) ?? .unknown
  }

  public func scan() async throws {
    try await coded { try await self.central.startScan() }
  }

  public func stopScan() { central.stopScan() }

  public func connect(peripheralId: String) async throws -> ConnectedDevice {
    try await coded {
      let raw = try await self.central.connect(peripheralId: peripheralId)
      return ConnectedDevice(
        peripheralId: raw["peripheralId"] as? String ?? peripheralId,
        deviceId: raw["deviceId"] as? String ?? "",
        windowId: raw["windowId"] as? String ?? "",
        name: raw["name"] as? String ?? ""
      )
    }
  }

  /// Sends one setup envelope (UTF-8 JSON) over the encrypted session and returns the reply.
  public func request(envelope: String, timeout: TimeInterval) async throws -> String {
    try await coded { try await self.central.request(envelope, timeout: max(1, min(timeout, 120))) }
  }

  public func disconnect() async { await central.disconnect() }

  /// Pins the identity from `endpoint.get`. Its BLE key must equal the key of the live Noise
  /// session with that device; an existing pin with another key or CA is never replaced.
  public func trustEndpoint(deviceId: String, endpoint: SetupEndpoint) throws -> TrustedDevice {
    try codedSync {
      guard let key = self.central.handshakeKey(deviceId: deviceId) else { throw DeviceError.notConnected }
      let candidate = try TrustRecord.fromEndpoint(
        deviceId: deviceId.lowercased(),
        hostname: endpoint.hostname,
        port: endpoint.port,
        caDerBase64: endpoint.caDerBase64,
        caSha256Hex: endpoint.caSha256,
        blePublicKeyBase64: endpoint.blePublicKeyBase64,
        handshakeKey: key
      )
      return self.adopt(try TrustStore.shared.pin(candidate))
    }
  }

  public func trustedDevices() throws -> [TrustedDevice] {
    try codedSync { try TrustStore.shared.all().map { TrustedDevice(deviceId: $0.deviceId, hostname: $0.hostname, port: $0.port) } }
  }

  /// Drops the pin, the cookies and the BLE client identity of a device.
  public func forget(deviceId: String) throws {
    sessions.reset(deviceId)
    CookieJar.delete(deviceId: deviceId)
    try codedSync {
      try TrustStore.shared.forget(deviceId)
      try ClientIdentity.delete(deviceId: deviceId)
    }
  }

  // MARK: Trusted HTTPS

  /// HTTPS through the device's pinned-CA session with its own cookie jar. Caller-supplied
  /// `Cookie` headers are dropped; `Set-Cookie` never leaves this module.
  public func fetch(deviceId: String, request original: URLRequest) async throws -> (Data, HTTPURLResponse) {
    try await coded {
      var request = original
      request.setValue(nil, forHTTPHeaderField: "Cookie")
      return try await self.sessions.session(for: deviceId).data(for: request)
    }
  }

  public func clearCookies(deviceId: String) throws {
    try codedSync { try self.sessions.session(for: deviceId).cookies.clear() }
  }

  public func openWebSocket(deviceId: String, url: URL) throws -> DeviceWebSocket {
    try codedSync {
      let session = try self.sessions.session(for: deviceId)
      var continuation: AsyncStream<WebSocketEvent>.Continuation!
      let stream = AsyncStream<WebSocketEvent> { continuation = $0 }
      // Registered before the task starts so an early `open` is not lost.
      let id = UUID().uuidString
      self.lock.lock()
      self.sockets[id] = continuation
      self.lock.unlock()
      do {
        try session.openWebSocket(url: url, id: id)
      } catch {
        self.lock.lock()
        self.sockets[id] = nil
        self.lock.unlock()
        throw error
      }
      return DeviceWebSocket(events: stream) { [weak self] in
        session.closeWebSocket(id: id)
        self?.finishSocket(id)
      }
    }
  }

  /// A raw WebSocket task through the device's pinned session (binary messages and close reasons).
  public func webSocketTask(deviceId: String, url: URL) throws -> URLSessionWebSocketTask {
    try codedSync { try self.sessions.session(for: deviceId).makeWebSocketTask(url: url) }
  }

  private func socketEvent(_ type: String, _ body: [String: Any]) {
    guard let id = body["id"] as? String else { return }
    lock.lock()
    let continuation = sockets[id]
    lock.unlock()
    switch type {
    case "open": continuation?.yield(.open)
    case "message": continuation?.yield(.message(body["data"] as? String ?? ""))
    case "error": continuation?.yield(.error)
    default:
      continuation?.yield(.close)
      finishSocket(id)
    }
  }

  private func finishSocket(_ id: String) {
    lock.lock()
    let continuation = sockets.removeValue(forKey: id)
    lock.unlock()
    continuation?.finish()
  }

  // MARK: Invite links and connecting with an account

  /// HTTPS to a Portcullis that is not trusted yet. The chain must end in a self-issued CA that
  /// signed the leaf for this host; the CA's fingerprint comes back with the response.
  public func observeFetch(_ original: URLRequest) async throws -> ObservedResponse {
    try await coded {
      guard let target = original.url, let origin = originOf(target) else { throw TrustedHTTPError.forbiddenURL }
      var request = original
      request.setValue(nil, forHTTPHeaderField: "Cookie")
      let jar = ObservedStore.shared.jar(for: origin)
      let (data, response, ca) = try await ObservedRequest.perform(request, cookies: jar)
      ObservedStore.shared.remember(ca, origin: origin)
      return ObservedResponse(status: response.statusCode, body: data, caFingerprint: ca.fingerprint)
    }
  }

  /// Pins the CA observed on `origin` once OPAQUE has verified it, and keeps the session cookie.
  public func adoptObserved(deviceId: String, origin: String, fingerprint: String) throws -> TrustedDevice {
    try codedSync {
      guard let url = URL(string: origin), let key = originOf(url), let host = url.host,
        let ca = ObservedStore.shared.ca(origin: key, fingerprint: fingerprint)
      else { throw TrustError.invalidEndpoint }
      let candidate = try TrustRecord.fromObservedCA(deviceId: deviceId, hostname: host, port: url.port ?? 443, caDer: ca.der)
      let pinned = self.adopt(try TrustStore.shared.pin(candidate))
      ObservedStore.shared.jar(for: key).transfer(to: try self.sessions.session(for: pinned.deviceId).cookies)
      ObservedStore.shared.forget(origin: key)
      return pinned
    }
  }

  /// Invite links: reaches `host:port`, requires the presented CA to have `fingerprint`, then pins it.
  public func pinFromFingerprint(deviceId: String, host: String, port: Int, fingerprint: String) async throws -> TrustedDevice {
    try await coded {
      let bracketed = host.contains(":") ? "[\(host)]" : host
      guard let url = URL(string: "https://\(bracketed):\(port)/api/v1/health"), let origin = originOf(url) else {
        throw TrustedHTTPError.forbiddenURL
      }
      let jar = CookieJar(deviceId: "observed:\(origin)", persistent: false)
      let (_, _, ca) = try await ObservedRequest.perform(URLRequest(url: url, timeoutInterval: 10), cookies: jar)
      guard ca.fingerprint == fingerprint.lowercased() else { throw DeviceError(code: "FINGERPRINT_MISMATCH") }
      let candidate = try TrustRecord.fromObservedCA(deviceId: deviceId, hostname: host, port: port, caDer: ca.der)
      return self.adopt(try TrustStore.shared.pin(candidate))
    }
  }

  public func deviceLinkInfo(deviceId: String) throws -> DeviceLinkInfo {
    try codedSync {
      guard let record = try TrustStore.shared.record(deviceId) else { throw TrustError.unknownDevice }
      return DeviceLinkInfo(
        hostname: record.hostname,
        port: record.port,
        caFingerprint: record.caSpkiSha256,
        address: isAddressLiteral(record.hostname) ? record.hostname : resolveIPv4(record.hostname)
      )
    }
  }

  /// Starts an OPAQUE login. The password-bearing state stays in this module behind `handle`.
  public func opaqueStart(password: String) throws -> (handle: String, ke1: String) {
    try codedSync {
      let start = try Opaque.start(password: password)
      return (self.logins.store(start.state), base64url(start.ke1))
    }
  }

  /// Verifies KE2 locally and returns KE3; fails with `OPAQUE_VERIFICATION_FAILED` otherwise.
  public func opaqueFinish(handle: String, ke2: String, username: String, deviceId: String, fingerprint: String) throws -> String {
    try codedSync {
      guard let state = self.logins.take(handle), let message = fromBase64url(ke2),
        let pin = Data(hexOrNil: fingerprint)
      else { throw Opaque.Failure.invalidInput }
      let finish = try Opaque.finish(state: state, ke2: message, username: username, deviceId: deviceId, fingerprint: pin)
      return base64url(finish.ke3)
    }
  }

  public func opaqueCancel(handle: String) { logins.cancel(handle) }

  /// Starts Bonjour browsing for `_portcullis._tcp`; results arrive as `deviceDiscovered`.
  public func startBrowse() throws {
    try codedSync { try self.browser.start() }
  }

  public func stopBrowse() { browser.stop() }

  // MARK: Media

  /// A loopback URL that AVPlayer can load; it forwards to the device through its pinned session.
  public func mediaURL(deviceId: String, path: String) async throws -> URL {
    try await coded {
      guard let url = URL(string: try await self.media.url(deviceId: deviceId, path: path)) else {
        throw TrustedHTTPError.forbiddenURL
      }
      return url
    }
  }

  // MARK: Helpers

  private func adopt(_ record: TrustRecord) -> TrustedDevice {
    sessions.reset(record.deviceId)
    return TrustedDevice(deviceId: record.deviceId, hostname: record.hostname, port: record.port)
  }

  private func coded<T>(_ body: () async throws -> T) async throws -> T {
    do { return try await body() } catch { throw Self.failure(for: error) }
  }

  private func codedSync<T>(_ body: () throws -> T) throws -> T {
    do { return try body() } catch { throw Self.failure(for: error) }
  }

  static func failure(for error: Error) -> DeviceFailure {
    switch error {
    case let error as DeviceFailure: return error
    case let error as DeviceError: return DeviceFailure(code: error.code)
    case TrustError.identityChanged: return DeviceFailure(code: "DEVICE_IDENTITY_CHANGED")
    case TrustError.unknownDevice: return DeviceFailure(code: "UNKNOWN_DEVICE")
    case TrustError.invalidEndpoint: return DeviceFailure(code: "INVALID_ENDPOINT")
    case ObserveError.untrusted, ObserveError.missingChain: return DeviceFailure(code: "TLS_UNTRUSTED")
    case Opaque.Failure.verificationFailed: return DeviceFailure(code: "OPAQUE_VERIFICATION_FAILED")
    case Opaque.Failure.invalidInput: return DeviceFailure(code: "OPAQUE_INVALID_INPUT")
    case TrustedHTTPError.forbiddenURL: return DeviceFailure(code: "FORBIDDEN_URL")
    case let error as URLError
    where error.code == .cancelled || error.code == .secureConnectionFailed || error.code == .serverCertificateHasBadDate
      || error.code == .serverCertificateUntrusted || error.code == .serverCertificateHasUnknownRoot:
      // A cancelled challenge is how the pinned-trust delegate rejects a certificate.
      return DeviceFailure(code: "TLS_UNTRUSTED")
    case let error as URLError where error.code == .timedOut: return DeviceFailure(code: "NETWORK_TIMEOUT")
    case is URLError: return DeviceFailure(code: "NETWORK_UNREACHABLE")
    case is CancellationError: return DeviceFailure(code: "CANCELLED")
    default: return DeviceFailure(code: "INTERNAL_ERROR")
    }
  }
}

func base64url(_ data: Data) -> String {
  data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    .replacingOccurrences(of: "=", with: "")
}

func fromBase64url(_ text: String) -> Data? {
  guard text.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return nil }
  var padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
  padded += String(repeating: "=", count: (4 - padded.count % 4) % 4)
  return Data(base64Encoded: padded)
}

extension Data {
  /// Parses hex of even length; nil for anything else.
  init?(hexOrNil hex: String) {
    guard hex.count % 2 == 0, hex.range(of: "^[0-9a-fA-F]*$", options: .regularExpression) != nil else { return nil }
    var bytes: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
      let next = hex.index(index, offsetBy: 2)
      bytes.append(UInt8(hex[index..<next], radix: 16)!)
      index = next
    }
    self.init(bytes)
  }
}
