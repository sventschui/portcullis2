import Dependencies
import Foundation
import PortcullisDevice
import Testing

@testable import PortcullisCore

private let fingerprintBytes = (1...32).map { UInt8($0) }
private let fingerprint = Encoding.base64urlEncode(fingerprintBytes)
private let token = Encoding.base64urlEncode((0..<32).map { UInt8(200 - $0) })
private let deviceId = "2f58a1c4-1d2e-4f00-9a7b-0c1d2e3f4a5b"
private let link =
  "https://portcullis.sventschui.ch/invite#v=1&d=\(deviceId)&h=portcullis-ab12.local:8443&a=192.168.1.20:8443&fp=\(fingerprint)&t=\(token)"
private let goodPassword = "a long enough passphrase"

@MainActor
private func setup() -> (FakeDevice, JoinFlow) {
  let device = FakeDevice()
  device.routes["POST /invites/inspect"] = { _ in .json(200, ["inviter": "owner", "expiresAt": 1_800_000_000_000]) }
  device.routes["POST /invites/redeem"] = { _ in
    .json(201, ["user": ["id": "u", "username": "Sam"], "mustChangePassword": false])
  }
  let flow = withDependencies { $0.device = device.client } operation: { JoinFlow() }
  return (device, flow)
}

@MainActor
@Suite("Join via invite")
struct JoinFlowTests {
  @Test func rejectsAnInvalidLinkWithoutTouchingTheNetwork() async {
    let (device, flow) = setup()
    await flow.begin("https://portcullis.sventschui.ch/invite#v=1")
    #expect(flow.state.phase == .invalidLink)
    #expect(flow.state.problem == .badDevice)
    await flow.begin(nil)
    #expect(flow.state.phase == .invalidLink)
    #expect(device.calls.isEmpty)
  }

  @Test func pinsTheCAByTheFingerprintInTheLinkThenLooksTheInviteUp() async {
    let (device, flow) = setup()
    let body = LockedValue<[String: Any]?>(nil)
    device.routes["POST /invites/inspect"] = { received in
      body.value = received
      return .json(200, ["inviter": "owner", "expiresAt": 1_800_000_000_000])
    }
    await flow.begin(link)
    #expect(device.calls.first == .init(name: "pinFromFingerprint", args: [deviceId, "portcullis-ab12.local", "8443", Encoding.hex(fingerprintBytes)]))
    #expect(device.requests == ["POST /invites/inspect"])
    #expect(body.value?["token"] as? String == token)
    #expect(flow.state.phase == .form)
    #expect(flow.state.inviter == "owner")
    #expect(flow.state.expiresAt == 1_800_000_000_000)
    #expect(flow.state.endpoint == Endpoint(host: "portcullis-ab12.local", port: 8443))
  }

  @Test func fallsBackToTheLANAddressWhenTheHostnameDoesNotAnswer() async {
    let (device, flow) = setup()
    device.pin = { host, _, _ in
      if host.hasSuffix(".local") { throw DeviceFailure(code: "NETWORK_UNREACHABLE") }
    }
    await flow.begin(link)
    #expect(device.names.filter { $0 == "pinFromFingerprint" }.count == 2)
    #expect(flow.state.phase == .form)
    #expect(flow.state.endpoint?.host == "192.168.1.20")
  }

  @Test func neverTrustsAHostPresentingAnotherCA() async {
    let (device, flow) = setup()
    device.pin = { _, _, _ in throw DeviceFailure(code: "FINGERPRINT_MISMATCH") }
    await flow.begin(link)
    #expect(flow.state.phase == .identityMismatch)
    #expect(device.requests.isEmpty)
    await flow.retry()
    #expect(flow.state.phase == .identityMismatch)
  }

  @Test func reportsAnUnreachablePortcullisAndRetries() async {
    let (device, flow) = setup()
    let reachable = LockedValue(false)
    device.pin = { _, _, _ in
      if !reachable.value { throw DeviceFailure(code: "NETWORK_TIMEOUT") }
    }
    await flow.begin(link)
    #expect(flow.state.phase == .unreachable)
    #expect(flow.state.errorCode == "NETWORK_TIMEOUT")
    reachable.value = true
    await flow.retry()
    #expect(flow.state.phase == .form)
  }

  @Test func doesNotTryAnotherAddressAfterAnUnexpectedDeviceFailure() async {
    let (device, flow) = setup()
    device.pin = { _, _, _ in throw DeviceFailure(code: "DEVICE_IDENTITY_CHANGED") }
    await flow.begin(link)
    #expect(device.names == ["pinFromFingerprint"])
    #expect(flow.state.phase == .unreachable)
    #expect(flow.state.errorCode == "DEVICE_IDENTITY_CHANGED")
  }

  @Test(arguments: [
    (404, "INVITE_UNUSABLE" as String?, JoinPhase.unusable),
    (429, "RATE_LIMITED", .unreachable),
    (503, nil, .unreachable),
  ])
  func handlesFailuresWhileInspecting(status: Int, code: String?, phase: JoinPhase) async {
    let (device, flow) = setup()
    device.routes["POST /invites/inspect"] = { _ in .json(status, ["detail": "x", "code": code as Any? ?? NSNull()]) }
    await flow.begin(link)
    #expect(flow.state.phase == phase)
  }

  @Test func validatesTheFormBeforeSendingAnything() async {
    let (device, flow) = setup()
    await flow.begin(link)
    let before = device.calls.count
    await flow.submit(username: "  ", password: goodPassword, confirmation: goodPassword)
    #expect(flow.state.phase == .form)
    #expect(flow.state.formError == .usernameRequired)
    await flow.submit(username: "Sam", password: "short", confirmation: "short")
    #expect(flow.state.formError == .passwordTooShort)
    await flow.submit(username: "Sam", password: goodPassword, confirmation: "another long passphrase")
    #expect(flow.state.formError == .passwordsDiffer)
    #expect(device.calls.count == before)
  }

  @Test func redeemsWithTheTrimmedUsernameAndHandsOverTheDeviceToAdopt() async {
    let (device, flow) = setup()
    let body = LockedValue<[String: Any]?>(nil)
    device.routes["POST /invites/redeem"] = { received in
      body.value = received
      return .json(201, [:])
    }
    await flow.begin(link)
    await flow.submit(username: "  Sam ", password: goodPassword, confirmation: goodPassword)
    #expect(body.value?["token"] as? String == token)
    #expect(body.value?["username"] as? String == "Sam")
    #expect(body.value?["password"] as? String == goodPassword)
    #expect(flow.state.phase == .done)
    #expect(flow.result == AdoptableDevice(deviceId: deviceId, origin: "https://portcullis-ab12.local:8443"))
  }

  @Test func neverKeepsThePasswordInState() async {
    let (_, flow) = setup()
    await flow.begin(link)
    await flow.submit(username: "Sam", password: goodPassword, confirmation: goodPassword)
    #expect(!String(describing: flow.state).contains("passphrase"))
  }

  @Test(arguments: [
    (409, "USERNAME_TAKEN" as String?, JoinFormError.usernameTaken),
    (422, "WEAK_PASSWORD", .weakPassword),
    (429, "RATE_LIMITED", .rateLimited),
    (503, nil, .failed),
  ])
  func returnsToTheFormAfterAFailureAndClearsTheErrorWhenEditing(status: Int, code: String?, formError: JoinFormError) async {
    let (device, flow) = setup()
    await flow.begin(link)
    device.routes["POST /invites/redeem"] = { _ in .json(status, ["detail": "x", "code": code as Any? ?? NSNull()]) }
    await flow.submit(username: "Sam", password: goodPassword, confirmation: goodPassword)
    #expect(flow.state.phase == .form)
    #expect(flow.state.formError == formError)
    flow.dispatch(.formEdited)
    #expect(flow.state.formError == nil)
  }

  @Test func letsATakenUsernameBeFixedAndTheInviteRedeemedAfterwards() async {
    let (device, flow) = setup()
    await flow.begin(link)
    device.routes["POST /invites/redeem"] = { _ in .json(409, ["detail": "x", "code": "USERNAME_TAKEN"]) }
    await flow.submit(username: "Sam", password: goodPassword, confirmation: goodPassword)
    device.routes["POST /invites/redeem"] = { _ in .json(201, [:]) }
    await flow.submit(username: "Samuel", password: goodPassword, confirmation: goodPassword)
    #expect(flow.state.phase == .done)
  }

  @Test func showsAnInviteThatWasUsedMeanwhileAsUnusable() async {
    let (device, flow) = setup()
    await flow.begin(link)
    device.routes["POST /invites/redeem"] = { _ in .json(410, ["detail": "x", "code": "INVITE_UNUSABLE"]) }
    await flow.submit(username: "Sam", password: goodPassword, confirmation: goodPassword)
    #expect(flow.state.phase == .unusable)
    #expect(flow.result == nil)
  }
}

@Suite("Join reducer")
struct JoinReducerTests {
  @Test func ignoresEventsThatDoNotBelongToTheCurrentPhase() {
    #expect(JoinMachine.reduce(JoinState(), .redeemed) == JoinState())
    #expect(JoinMachine.reduce(JoinState(), .submit) == JoinState())
    #expect(JoinMachine.reduce(JoinState(), .inspected(inviter: "a", expiresAt: 1)) == JoinState())
  }

  @Test func checksTheFormFieldsInOrder() {
    #expect(JoinMachine.validate(username: "", password: "x", confirmation: "y") == .usernameRequired)
    #expect(JoinMachine.validate(username: "a", password: "x", confirmation: "y") == .passwordTooShort)
    #expect(JoinMachine.validate(username: "a", password: String(repeating: "x", count: 12), confirmation: "y") == .passwordsDiffer)
    let twelve = String(repeating: "x", count: 12)
    #expect(JoinMachine.validate(username: "a", password: twelve, confirmation: twelve) == nil)
  }
}
