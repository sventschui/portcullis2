import Dependencies
import Foundation
import PortcullisDevice
import Testing

@testable import PortcullisCore

private let contract = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../api")

private func json(_ path: String) throws -> [String: Any] {
  try JSONSerialization.jsonObject(with: Data(contentsOf: contract.appending(path: path))) as! [String: Any]
}

@Suite("BLE setup envelopes")
struct SetupProtocolTests {
  @Test func knowsExactlyTheContractsOperations() throws {
    let schema = try json("ble-setup-v1.schema.json")
    let request = schema["request"] as! [String: Any]
    let operations = ((request["$defs"] as! [String: Any])["Operation"] as! [String: Any])["enum"] as! [String]
    #expect(Set(SetupOperation.allCases.map(\.rawValue)) == Set(operations))
  }

  @Test func buildsEnvelopesLikeTheSharedValidRequests() throws {
    let fixtures = try json("fixtures/ble-setup-v1/envelopes.json")["valid_requests"] as! [[String: Any]]
    for fixture in fixtures {
      let operation = try #require(SetupOperation(rawValue: fixture["operation"] as! String))
      let built = try SetupProtocol.envelope(
        operation: operation, requestId: fixture["request_id"] as! String,
        operationId: fixture["operation_id"] as? String, payload: fixture["payload"] as? [String: Any] ?? [:]
      )
      let parsed = try JSONSerialization.jsonObject(with: Data(built.utf8)) as! NSDictionary
      var expected = fixture
      expected["payload"] = fixture["payload"] ?? [String: Any]()
      #expect(parsed == expected as NSDictionary)
    }
  }

  @Test func returnsAValidatedPayload() throws {
    let raw = #"{"v":1,"request_id":"r1","operation":"operation.get","ok":true,"payload":{"operation_id":"op","state":"API_READY"}}"#
    let result = try SetupProtocol.parse(raw, operation: .operationGet, requestId: "r1", as: OperationResult.self)
    #expect(result.state == .apiReady)
  }

  @Test func surfacesContractErrorsByCode() {
    let raw = #"{"request_id":"r1","operation":"session.open","ok":false,"error":{"code":"SETUP_BUSY","retryable":true}}"#
    #expect(throws: SetupError(code: "SETUP_BUSY", retryable: true)) {
      try SetupProtocol.parse(raw, operation: .sessionOpen, as: SessionOpenResult.self)
    }
  }

  @Test func rejectsRepliesToAnotherRequestOrWithMalformedPayloads() {
    let other = #"{"request_id":"r2","operation":"operation.get","ok":true,"payload":{"operation_id":"op","state":"PENDING"}}"#
    #expect(throws: SetupError(code: "INVALID_RESPONSE")) {
      try SetupProtocol.parse(other, operation: .operationGet, requestId: "r1", as: OperationResult.self)
    }
    let malformed = #"{"request_id":"r1","operation":"operation.get","ok":true,"payload":{"operation_id":"op","state":"SOMETHING"}}"#
    #expect(throws: SetupError(code: "INVALID_RESPONSE")) {
      try SetupProtocol.parse(malformed, operation: .operationGet, as: OperationResult.self)
    }
    let unexpected = #"{"request_id":"r1","operation":"x","ok":true,"unexpected":1}"#
    #expect(throws: SetupError(code: "INVALID_RESPONSE")) { try SetupProtocol.parse(unexpected, operation: .setupStatus, as: EmptyResult.self) }
  }

  @Test func readsTheNetworkThePiIsAlreadyOn() throws {
    func parse(_ extra: String) throws -> OnlineNetwork? {
      // swiftlint:disable:next line_length
      let raw = #"{"hostname":"portcullis-1.local","port":8443,"addresses":["192.168.100.38"],"ca_der_b64":"Y2E=","ca_sha256":"\#(String(repeating: "0", count: 64))","ble_public_key_b64":"a2V5"\#(extra)}"#
      return try JSONDecoder().decode(EndpointResult.self, from: Data(raw.utf8)).onlineNetwork
    }
    #expect(try parse(#","connection":{"kind":"wifi","ssid":"Internetz"}"#) == OnlineNetwork(kind: .wifi, ssid: "Internetz"))
    #expect(try parse(#","connection":{"kind":"ethernet","ssid":null}"#) == OnlineNetwork(kind: .ethernet, ssid: nil))
    #expect(try parse(#","connection":null"#) == nil)
    // Older firmware leaves the connection out: any address means a cable.
    #expect(try parse("") == OnlineNetwork(kind: .ethernet, ssid: nil))
    #expect(throws: (any Error).self) { try parse(#","connection":{"kind":"lte","ssid":null}"#) }
  }

  @Test func dedupesBySSIDKeepsTheStrongestAndHidesEmptyNames() {
    let networks = SetupProtocol.visibleNetworks([
      WifiNetwork(ssid: "home", signal: 40, security: "wpa2"),
      WifiNetwork(ssid: "", signal: 90, security: "wpa2"),
      WifiNetwork(ssid: "home", signal: 80, security: "wpa2"),
      WifiNetwork(ssid: "cafe", signal: 60, security: "open"),
    ])
    #expect(networks == [WifiNetwork(ssid: "home", signal: 80, security: "wpa2"), WifiNetwork(ssid: "cafe", signal: 60, security: "open")])
  }

  @Test func describesSecurityAndStrength() {
    #expect(SetupProtocol.securityKey("WPA3") == "wpa3")
    #expect(SetupProtocol.securityKey("WPA2/WPA3") == nil)
    #expect(SetupProtocol.signalKey(WifiNetwork(ssid: "a", signal: 90, security: "wpa3")) == "strong")
    #expect(SetupProtocol.signalKey(WifiNetwork(ssid: "a", signal: 10, security: "open")) == "weak")
    #expect(SetupProtocol.signalKey(WifiNetwork(ssid: "a", signal: 90, security: "enterprise")) == "unsupported")
    #expect(!SetupProtocol.isOpenNetwork("wpa2"))
    #expect(SetupProtocol.isOpenNetwork("open"))
    #expect(!SetupProtocol.isSupportedNetwork("wep"))
  }

  @Test func blamesThePasswordOnlyForWrongPassword() {
    #expect(SetupProtocol.networkFailureKey("WRONG_PASSWORD") == "wrongPassword")
    for code in ["NETWORK_NOT_FOUND", "ASSOCIATION_FAILED", "ADDRESS_TIMEOUT", "UNSUPPORTED_SECURITY", "WIFI_UNAVAILABLE", "NETWORK_ERROR", nil] {
      #expect(SetupProtocol.networkFailureKey(code) != "wrongPassword")
    }
  }
}

@MainActor
@Suite("Setup controller")
struct SetupControllerTests {
  func endpoint(connection: String) -> [String: Any] {
    var endpoint: [String: Any] = [
      "hostname": "portcullis-1.local", "port": 8443, "addresses": ["192.168.1.20"], "ca_der_b64": "Y2E=",
      "ca_sha256": String(repeating: "0", count: 64), "ble_public_key_b64": "a2V5",
    ]
    endpoint["connection"] = try! JSONSerialization.jsonObject(with: Data(connection.utf8), options: .fragmentsAllowed)
    return endpoint
  }

  func session(_ device: FakeDevice) {
    device.setup["session.open"] = { _ in
      ["device_id": "dev-1", "hostname": "portcullis-1.local", "owned": false, "revision": 1, "admission_remaining_seconds": 100, "lease_id": "l"]
    }
    device.setup["clock.set"] = { _ in [:] }
  }

  @Test func pairsAndOffersToKeepTheWifiThePiIsAlreadyOn() async {
    let device = FakeDevice()
    session(device)
    device.setup["endpoint.get"] = { _ in self.endpoint(connection: #"{"kind":"wifi","ssid":"Internetz"}"#) }
    let controller = withDependencies {
      $0.device = device.client
      $0.date = .constant(Date(timeIntervalSince1970: 1_800_000_000))
      $0.continuousClock = ImmediateClock()
    } operation: { SetupController() }
    controller.dispatch(.scanStarted)
    controller.dispatch(.deviceFound(NearbyDevice(peripheralId: "p1", name: "PC", rssi: -40)))
    await controller.select("p1")
    #expect(device.operations == ["session.open", "clock.set", "endpoint.get"])
    #expect(controller.state.phase == .alreadyOnline)
    #expect(controller.state.online == OnlineNetwork(kind: .wifi, ssid: "Internetz"))
  }

  @Test func mapsATimeoutWhileConnectingToAFailedPairing() async {
    let device = FakeDevice()
    device.connectResult = { throw DeviceFailure(code: "BLE_TIMEOUT") }
    let controller = withDependencies {
      $0.device = device.client
      $0.continuousClock = ImmediateClock()
    } operation: { SetupController() }
    controller.dispatch(.scanStarted)
    controller.dispatch(.deviceFound(NearbyDevice(peripheralId: "p1", name: "PC", rssi: -40)))
    await controller.select("p1")
    #expect(controller.state.phase == .pairingFailed)
    #expect(controller.state.errorCode == "BLE_TIMEOUT")
  }
}
