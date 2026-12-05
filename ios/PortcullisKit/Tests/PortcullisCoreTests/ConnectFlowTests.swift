import Dependencies
import Foundation
import PortcullisDevice
import Testing

@testable import PortcullisCore

private let deviceId = "2f58a1c4-1d2e-4f00-9a7b-0c1d2e3f4a5b"
private let fp = String(repeating: "ab", count: 32)
private let found = DiscoveredDevice(deviceId: deviceId, name: "Portcullis 2f58a1", host: "portcullis-2f58a1.local", port: 8443)
private let origin = "https://portcullis-2f58a1.local:8443"

@MainActor
private func setup(now: LockedValue<Date> = LockedValue(Date(timeIntervalSince1970: 1))) -> (FakeDevice, ConnectFlow) {
  let device = FakeDevice()
  device.caFingerprint = fp
  device.routes["GET /auth/info"] = { _ in
    .json(200, ["bootstrapAvailable": false, "deviceId": deviceId, "opaqueReady": false, "session": NSNull()])
  }
  device.routes["POST /auth/opaque/login/start"] = { _ in .json(200, ["loginId": "L1", "ke2": "KE2"]) }
  device.routes["POST /auth/opaque/login/finish"] = { _ in .json(204) }
  let flow = withDependencies {
    $0.device = device.client
    $0.date = DateGenerator { now.value }
  } operation: {
    ConnectFlow()
  }
  return (device, flow)
}

@MainActor
@Suite("Connect with my account")
struct ConnectFlowTests {
  @Test func observesVerifiesKE2AgainstTheObservedCASendsKE3ThenPins() async {
    let (device, flow) = setup()
    await flow.choose(found)
    #expect(flow.state.phase == .credentials)
    #expect(flow.state.observed == ObservedDevice(deviceId: deviceId, fingerprint: fp))
    await flow.submit(username: " Sam ", password: "secret passphrase", signOutOtherPhones: false)
    #expect(device.names == ["observeFetch", "opaqueStart", "observeFetch", "opaqueFinish", "observeFetch", "adoptObserved"])
    #expect(device.requests == ["GET /auth/info", "POST /auth/opaque/login/start", "POST /auth/opaque/login/finish"])
    #expect(device.calls.first { $0.name == "opaqueFinish" }?.args == ["h1", "KE2", "Sam", deviceId, fp])
    #expect(device.calls.last == .init(name: "adoptObserved", args: [deviceId, origin, fp]))
    #expect(flow.state.phase == .done)
    #expect(flow.result == AdoptableDevice(deviceId: deviceId, origin: origin))
  }

  @Test func sendsTheLostPhonesChoiceWithKE3() async {
    let (device, flow) = setup()
    let body = LockedValue<[String: Any]?>(nil)
    device.routes["POST /auth/opaque/login/finish"] = { received in
      body.value = received
      return .json(204)
    }
    await flow.choose(found)
    await flow.submit(username: "Sam", password: "secret passphrase", signOutOtherPhones: true)
    #expect(body.value?["loginId"] as? String == "L1")
    #expect(body.value?["ke3"] as? String == "KE3")
    #expect(body.value?["signOutOtherPhones"] as? Bool == true)
  }

  @Test func abortsBeforeKE3WhenKE2DoesNotVerifyAndGatesTheRestart() async {
    let now = LockedValue(Date(timeIntervalSince1970: 1))
    let (device, flow) = setup(now: now)
    device.finish = { throw DeviceFailure(code: "OPAQUE_VERIFICATION_FAILED") }
    await flow.choose(found)
    await flow.submit(username: "Sam", password: "secret passphrase", signOutOtherPhones: false)
    #expect(flow.state.phase == .verificationFailed)
    #expect(!device.requests.contains("POST /auth/opaque/login/finish"))
    #expect(!device.names.contains("adoptObserved"))
    // No instant retry: the only way out is gated by the cooldown.
    flow.dispatch(.retry)
    flow.dispatch(.back)
    flow.dispatch(.startOver(now: now.value))
    #expect(flow.state.phase == .verificationFailed)
    #expect(ConnectMachine.cooldownRemainingSeconds(flow.state, now: now.value) == Int(ConnectMachine.verificationCooldown))
    flow.dispatch(.startOver(now: now.value.addingTimeInterval(ConnectMachine.verificationCooldown)))
    #expect(flow.state.phase == .discover)
  }

  @Test func treatsAChangedCertificateBetweenRequestsAsAFailedVerification() async {
    let (device, flow) = setup()
    device.routes["POST /auth/opaque/login/start"] = { _ in
      device.caFingerprint = String(repeating: "cd", count: 32)
      return .json(200, ["loginId": "L1", "ke2": "KE2"])
    }
    await flow.choose(found)
    await flow.submit(username: "Sam", password: "secret passphrase", signOutOtherPhones: false)
    #expect(flow.state.phase == .verificationFailed)
    #expect(!device.names.contains("opaqueFinish"))
    #expect(device.names.contains("opaqueCancel"))
  }

  @Test func refusesADeviceThatIsNotTheOneBonjourAnnounced() async {
    let (_, flow) = setup()
    await flow.choose(DiscoveredDevice(deviceId: "00000000-0000-4000-8000-000000000000", name: found.name, host: found.host, port: found.port))
    #expect(flow.state.phase == .wrongDevice)
  }

  @Test func sendsOwnerlessDevicesToBluetoothSetup() async {
    let (device, flow) = setup()
    device.routes["GET /auth/info"] = { _ in .json(200, ["bootstrapAvailable": true, "deviceId": deviceId, "opaqueReady": false, "session": NSNull()]) }
    await flow.choose(Endpoint(host: "192.168.1.20", port: 8443))
    #expect(flow.state.phase == .unowned)
  }

  @Test func retriesAnUnreachableAddress() async {
    let (device, flow) = setup()
    let info = device.routes["GET /auth/info"]
    device.routes["GET /auth/info"] = nil
    await flow.choose(Endpoint(host: "192.168.1.20", port: 8443))
    #expect(flow.state.phase == .unreachable)
    #expect(flow.state.errorCode == "NETWORK_UNREACHABLE")
    device.routes["GET /auth/info"] = info
    await flow.retry()
    #expect(flow.state.phase == .credentials)
  }

  @Test func handlesRateLimitsAndARejectedKE3WithoutCallingItAVerificationFailure() async {
    let (device, flow) = setup()
    await flow.choose(found)
    device.routes["POST /auth/opaque/login/start"] = { _ in .json(429, ["detail": "x", "code": "RATE_LIMITED"]) }
    await flow.submit(username: "Sam", password: "secret passphrase", signOutOtherPhones: false)
    #expect(flow.state.phase == .rateLimited)
    await flow.retry()
    #expect(flow.state.phase == .credentials)
    device.routes["POST /auth/opaque/login/start"] = { _ in .json(200, ["loginId": "L1", "ke2": "KE2"]) }
    device.routes["POST /auth/opaque/login/finish"] = { _ in .json(401, ["detail": "x", "code": "OPAQUE_FAILED"]) }
    await flow.submit(username: "Sam", password: "secret passphrase", signOutOtherPhones: false)
    #expect(flow.state.phase == .rejected)
    #expect(flow.state.errorCode == "OPAQUE_FAILED")
    #expect(!device.names.contains("adoptObserved"))
  }

  @Test func keepsThePasswordOutOfState() async {
    let (_, flow) = setup()
    await flow.choose(found)
    await flow.submit(username: "Sam", password: "secret passphrase", signOutOtherPhones: false)
    #expect(!String(describing: flow.state).contains("passphrase"))
  }
}

@Suite("Connect reducer")
struct ConnectReducerTests {
  @Test func keepsASortedDeDuplicatedDeviceList() {
    func named(_ name: String, port: Int = 8443) -> DiscoveredDevice {
      DiscoveredDevice(deviceId: deviceId, name: name, host: found.host, port: port)
    }
    var state = ConnectState()
    state = ConnectMachine.reduce(state, .deviceFound(named("B")))
    state = ConnectMachine.reduce(state, .deviceFound(named("A")))
    state = ConnectMachine.reduce(state, .deviceFound(named("A", port: 9)))
    #expect(state.devices.map { "\($0.name):\($0.port)" } == ["A:9", "B:8443"])
    state = ConnectMachine.reduce(state, .deviceLost(name: "A"))
    #expect(state.devices.map(\.name) == ["B"])
  }

  @Test func ignoresOutOfPhaseEvents() {
    #expect(ConnectMachine.reduce(ConnectState(), .submit) == ConnectState())
    #expect(ConnectMachine.reduce(ConnectState(), .connected) == ConnectState())
  }
}
