import Foundation
import PortcullisDevice

@testable import PortcullisCore

/// A device-layer double: records every call and answers with configurable behavior.
final class FakeDevice: @unchecked Sendable {
  struct Call: Equatable {
    let name: String
    let args: [String]
  }

  struct Response {
    let status: Int
    let body: Data
  }

  private let lock = NSRecursiveLock()
  private var _calls: [Call] = []
  /// Answers for `observeFetch`/`fetch`, by `METHOD /path` (without `/api/v1`), given the JSON body.
  var routes: [String: ([String: Any]?) throws -> Response] = [:]
  var caFingerprint = String(repeating: "ab", count: 32)
  var pin: (String, Int, String) throws -> Void = { _, _, _ in }
  var opaque = (handle: "h1", ke1: "KE1")
  var finish: () throws -> String = { "KE3" }
  /// Answers for BLE setup requests by operation, given the request payload.
  var setup: [String: ([String: Any]) throws -> [String: Any]] = [:]
  var connectResult: () throws -> ConnectedDevice = {
    ConnectedDevice(peripheralId: "p1", deviceId: "dev-1", windowId: "w1", name: "PC-2F58A1")
  }
  let eventStream: AsyncStream<DeviceEvent>
  let eventSink: AsyncStream<DeviceEvent>.Continuation

  init() {
    (eventStream, eventSink) = AsyncStream.makeStream()
  }

  var calls: [Call] { lock.withLock { _calls } }
  var names: [String] { calls.map(\.name) }

  /// Requests (observed or pinned) as `METHOD /path` in call order.
  var requests: [String] { calls.filter { $0.name == "observeFetch" || $0.name == "fetch" }.map { $0.args[0] } }

  /// BLE setup operations in call order.
  var operations: [String] { calls.filter { $0.name == "request" }.map { $0.args[0] } }

  func record(_ name: String, _ args: [String] = []) {
    lock.withLock { _calls.append(Call(name: name, args: args)) }
  }

  static func describe(_ request: URLRequest) -> String {
    let path = request.url?.path().replacingOccurrences(of: "/api/v1", with: "") ?? ""
    return "\(request.httpMethod ?? "GET") \(path)"
  }

  private func answer(_ request: URLRequest) throws -> Response {
    let key = Self.describe(request)
    guard let route = lock.withLock({ routes[key] }) else { throw DeviceFailure(code: "NETWORK_UNREACHABLE") }
    let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    return try route(body)
  }

  var client: DeviceClient {
    var client = DeviceClient.testValue
    client.observeFetch = { request in
      self.record("observeFetch", [Self.describe(request)])
      let response = try self.answer(request)
      return ObservedResponse(status: response.status, body: response.body, caFingerprint: self.caFingerprint)
    }
    client.fetch = { deviceId, request in
      self.record("fetch", [Self.describe(request), deviceId])
      let response = try self.answer(request)
      return (response.body, HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: nil, headerFields: nil)!)
    }
    client.adoptObserved = { deviceId, origin, fingerprint in
      self.record("adoptObserved", [deviceId, origin, fingerprint])
      return TrustedDevice(deviceId: deviceId, hostname: URL(string: origin)!.host()!, port: URL(string: origin)!.port ?? 443)
    }
    client.pinFromFingerprint = { deviceId, host, port, fingerprint in
      self.record("pinFromFingerprint", [deviceId, host, String(port), fingerprint])
      try self.pin(host, port, fingerprint)
      return TrustedDevice(deviceId: deviceId, hostname: host, port: port)
    }
    client.forget = { self.record("forget", [$0]) }
    client.opaqueStart = { password in
      self.record("opaqueStart", [password])
      return self.opaque
    }
    client.opaqueFinish = { handle, ke2, username, deviceId, fingerprint in
      self.record("opaqueFinish", [handle, ke2, username, deviceId, fingerprint])
      return try self.finish()
    }
    client.opaqueCancel = { self.record("opaqueCancel", [$0]) }
    client.events = { self.eventStream }
    client.stopScan = { self.record("stopScan") }
    client.scan = { self.record("scan") }
    client.disconnect = { self.record("disconnect") }
    client.bluetoothState = { .poweredOn }
    client.connect = { id in
      self.record("connect", [id])
      return try self.connectResult()
    }
    client.trustEndpoint = { deviceId, endpoint in
      self.record("trustEndpoint", [deviceId, endpoint.hostname])
      return TrustedDevice(deviceId: deviceId, hostname: endpoint.hostname, port: endpoint.port)
    }
    client.request = { envelope, _ in
      let object = try JSONSerialization.jsonObject(with: Data(envelope.utf8)) as! [String: Any]
      let operation = object["operation"] as! String
      self.record("request", [operation])
      guard let handler = self.lock.withLock({ self.setup[operation] }) else { throw DeviceFailure(code: "BLE_TIMEOUT") }
      let payload = try handler(object["payload"] as? [String: Any] ?? [:])
      let reply: [String: Any] = ["v": 1, "request_id": object["request_id"]!, "operation": operation, "ok": true, "payload": payload]
      return String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
    }
    return client
  }
}

extension FakeDevice.Response {
  static func json(_ status: Int, _ body: Any? = nil) -> FakeDevice.Response {
    FakeDevice.Response(status: status, body: body.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data())
  }
}

/// A BLE setup failure reply for `FakeDevice.setup`.
struct SetupReplyError: Error {
  let code: String
}
