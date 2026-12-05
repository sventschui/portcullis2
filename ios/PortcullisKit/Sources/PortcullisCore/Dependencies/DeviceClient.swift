import Dependencies
import Foundation
import PortcullisDevice

/// The device layer (`PortcullisDevice.DeviceServices`) as closures, so flows can be driven by
/// fakes in tests. Unstubbed closures fail the test that reaches them.
public struct DeviceClient: Sendable {
  // BLE setup
  public var events: @Sendable () -> AsyncStream<DeviceEvent>
  public var bluetoothState: @Sendable () async -> BluetoothState
  public var scan: @Sendable () async throws -> Void
  public var stopScan: @Sendable () -> Void
  public var connect: @Sendable (_ peripheralId: String) async throws -> ConnectedDevice
  public var request: @Sendable (_ envelope: String, _ timeout: TimeInterval) async throws -> String
  public var disconnect: @Sendable () async -> Void
  public var trustEndpoint: @Sendable (_ deviceId: String, _ endpoint: SetupEndpoint) throws -> TrustedDevice
  public var forget: @Sendable (_ deviceId: String) throws -> Void
  // Pinned HTTPS
  public var fetch: @Sendable (_ deviceId: String, _ request: URLRequest) async throws -> (Data, HTTPURLResponse)
  public var clearCookies: @Sendable (_ deviceId: String) throws -> Void
  public var openWebSocket: @Sendable (_ deviceId: String, _ url: URL) throws -> DeviceWebSocket
  /// A raw WebSocket task on the pinned session, for binary streams such as live video.
  public var webSocketTask: @Sendable (_ deviceId: String, _ url: URL) throws -> URLSessionWebSocketTask
  public var mediaURL: @Sendable (_ deviceId: String, _ path: String) async throws -> URL
  // Invites and connecting with an account
  public var observeFetch: @Sendable (_ request: URLRequest) async throws -> ObservedResponse
  public var adoptObserved: @Sendable (_ deviceId: String, _ origin: String, _ fingerprint: String) throws -> TrustedDevice
  public var pinFromFingerprint:
    @Sendable (_ deviceId: String, _ host: String, _ port: Int, _ fingerprint: String) async throws -> TrustedDevice
  public var deviceLinkInfo: @Sendable (_ deviceId: String) throws -> DeviceLinkInfo
  public var opaqueStart: @Sendable (_ password: String) throws -> (handle: String, ke1: String)
  public var opaqueFinish:
    @Sendable (_ handle: String, _ ke2: String, _ username: String, _ deviceId: String, _ fingerprint: String) throws -> String
  public var opaqueCancel: @Sendable (_ handle: String) -> Void
  public var startBrowse: @Sendable () throws -> Void
  public var stopBrowse: @Sendable () -> Void
}

extension DeviceClient: DependencyKey {
  public static var liveValue: DeviceClient {
    let services = DeviceServices.shared
    return DeviceClient(
      events: { services.events() },
      bluetoothState: { await services.bluetoothState() },
      scan: { try await services.scan() },
      stopScan: { services.stopScan() },
      connect: { try await services.connect(peripheralId: $0) },
      request: { try await services.request(envelope: $0, timeout: $1) },
      disconnect: { await services.disconnect() },
      trustEndpoint: { try services.trustEndpoint(deviceId: $0, endpoint: $1) },
      forget: { try services.forget(deviceId: $0) },
      fetch: { try await services.fetch(deviceId: $0, request: $1) },
      clearCookies: { try services.clearCookies(deviceId: $0) },
      openWebSocket: { try services.openWebSocket(deviceId: $0, url: $1) },
      webSocketTask: { try services.webSocketTask(deviceId: $0, url: $1) },
      mediaURL: { try await services.mediaURL(deviceId: $0, path: $1) },
      observeFetch: { try await services.observeFetch($0) },
      adoptObserved: { try services.adoptObserved(deviceId: $0, origin: $1, fingerprint: $2) },
      pinFromFingerprint: { try await services.pinFromFingerprint(deviceId: $0, host: $1, port: $2, fingerprint: $3) },
      deviceLinkInfo: { try services.deviceLinkInfo(deviceId: $0) },
      opaqueStart: { try services.opaqueStart(password: $0) },
      opaqueFinish: { try services.opaqueFinish(handle: $0, ke2: $1, username: $2, deviceId: $3, fingerprint: $4) },
      opaqueCancel: { services.opaqueCancel(handle: $0) },
      startBrowse: { try services.startBrowse() },
      stopBrowse: { services.stopBrowse() }
    )
  }

  public static var testValue: DeviceClient {
    DeviceClient(
      events: unimplemented("DeviceClient.events", placeholder: AsyncStream { $0.finish() }),
      bluetoothState: unimplemented("DeviceClient.bluetoothState", placeholder: .unknown),
      scan: unimplemented("DeviceClient.scan"),
      stopScan: unimplemented("DeviceClient.stopScan"),
      connect: unimplemented("DeviceClient.connect"),
      request: unimplemented("DeviceClient.request"),
      disconnect: unimplemented("DeviceClient.disconnect"),
      trustEndpoint: unimplemented("DeviceClient.trustEndpoint"),
      forget: unimplemented("DeviceClient.forget"),
      fetch: unimplemented("DeviceClient.fetch"),
      clearCookies: unimplemented("DeviceClient.clearCookies"),
      openWebSocket: unimplemented("DeviceClient.openWebSocket"),
      webSocketTask: unimplemented("DeviceClient.webSocketTask"),
      mediaURL: unimplemented("DeviceClient.mediaURL"),
      observeFetch: unimplemented("DeviceClient.observeFetch"),
      adoptObserved: unimplemented("DeviceClient.adoptObserved"),
      pinFromFingerprint: unimplemented("DeviceClient.pinFromFingerprint"),
      deviceLinkInfo: unimplemented("DeviceClient.deviceLinkInfo"),
      opaqueStart: unimplemented("DeviceClient.opaqueStart"),
      opaqueFinish: unimplemented("DeviceClient.opaqueFinish"),
      opaqueCancel: unimplemented("DeviceClient.opaqueCancel"),
      startBrowse: unimplemented("DeviceClient.startBrowse"),
      stopBrowse: unimplemented("DeviceClient.stopBrowse")
    )
  }

  /// Previews: nothing nearby, nothing trusted, every network call fails as unreachable.
  public static var previewValue: DeviceClient {
    let unreachable = DeviceFailure(code: "NETWORK_UNREACHABLE")
    return DeviceClient(
      events: { AsyncStream { _ in } },
      bluetoothState: { .poweredOn },
      scan: {},
      stopScan: {},
      connect: { _ in throw DeviceFailure(code: "BLE_TIMEOUT") },
      request: { _, _ in throw DeviceFailure(code: "NOT_CONNECTED") },
      disconnect: {},
      trustEndpoint: { _, _ in throw DeviceFailure(code: "NOT_CONNECTED") },
      forget: { _ in },
      fetch: { _, _ in throw unreachable },
      clearCookies: { _ in },
      openWebSocket: { _, _ in throw unreachable },
      webSocketTask: { _, _ in throw unreachable },
      mediaURL: { _, _ in throw unreachable },
      observeFetch: { _ in throw unreachable },
      adoptObserved: { _, _, _ in throw unreachable },
      pinFromFingerprint: { _, _, _, _ in throw unreachable },
      deviceLinkInfo: { _ in throw DeviceFailure(code: "UNKNOWN_DEVICE") },
      opaqueStart: { _ in ("preview", "ke1") },
      opaqueFinish: { _, _, _, _, _ in throw DeviceFailure(code: "OPAQUE_VERIFICATION_FAILED") },
      opaqueCancel: { _ in },
      startBrowse: {},
      stopBrowse: {}
    )
  }
}

extension DependencyValues {
  public var device: DeviceClient {
    get { self[DeviceClient.self] }
    set { self[DeviceClient.self] = newValue }
  }
}
