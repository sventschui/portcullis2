import Clocks
import ConcurrencyExtras
import Dependencies
import Foundation
import PortcullisDevice
import Testing

@testable import PortcullisCore

private let pinned = AdoptableDevice(deviceId: "dev-1", origin: "https://portcullis-1.local:8443")

/// A Pi on Ethernet whose claim never gets an answer (there is no route for it).
private func device(owned: Bool = false) -> FakeDevice {
  let device = FakeDevice()
  device.setup["session.open"] = { _ in
    ["device_id": "dev-1", "hostname": "portcullis-1.local", "owned": owned, "revision": 1, "admission_remaining_seconds": 100, "lease_id": "l"]
  }
  device.setup["clock.set"] = { _ in [:] }
  device.setup["endpoint.get"] = { _ in
    [
      "hostname": "portcullis-1.local", "port": 8443, "addresses": [String](), "ca_der_b64": "Y2E=",
      "ca_sha256": String(repeating: "0", count: 64), "ble_public_key_b64": "a2V5", "connection": ["kind": "ethernet"],
    ]
  }
  device.setup["claim.ticket"] = { _ in ["ticket": "t1", "device_id": "dev-1", "hostname": "portcullis-1.local"] }
  device.setup["session.cancel"] = { _ in [:] }
  device.routes["GET /health"] = { _ in .json(200, ["status": "ok"]) }
  device.routes["POST /setup/network-confirm"] = { _ in .json(200, ["committed": 0]) }
  device.routes["GET /auth/info"] = { _ in
    .json(200, ["bootstrapAvailable": false, "deviceId": NSNull(), "opaqueReady": false, "session": NSNull()])
  }
  return device
}

/// Runs `body` with a controller that has gone through pairing (and, for an unowned Pi, a claim).
@MainActor
private func withLostClaim(
  _ device: FakeDevice,
  _ body: (SetupController) async throws -> Void
) async throws {
  try await withDependencies {
    $0.device = device.client
    $0.date = .constant(Date(timeIntervalSince1970: 1_800_000_000))
    $0.continuousClock = ImmediateClock()
    $0.secureStorage = .inMemory()
  } operation: {
    let controller = SetupController()
    controller.dispatch(.scanStarted)
    controller.dispatch(.deviceFound(NearbyDevice(peripheralId: "p1", name: "PC", rssi: -40)))
    await controller.select("p1")
    if controller.state.phase == .owner {
      await controller.submitOwner(username: "sven", password: String(repeating: "x", count: 12))
    }
    try #require(controller.state.phase == .claimLost)
    try await body(controller)
  }
}

@MainActor
@Suite("Setup: sign in after a lost claim")
struct SetupSignInTests {
  @Test func releasesTheLeaseThenAdoptsThePinnedDeviceWithoutFallingBackToTheStart() async throws {
    let device = device()
    try await withLostClaim(device) { controller in
      let before = device.calls.count
      var adopted: [AdoptableDevice] = []
      var phases: [SetupPhase] = []
      try await controller.signInAfterLostClaim {
        adopted.append($0)
        phases.append(controller.state.phase)
        #expect(Array(device.names.dropFirst(before)) == ["stopScan", "request", "disconnect"])
      }
      #expect(adopted == [pinned])
      #expect(phases == [.claimLost])
      #expect(controller.state.phase == .claimLost)
      #expect(device.operations.last == "session.cancel")
    }
  }

  @Test func leavesThePinnedDeviceUsableForTheSignIn() async throws {
    let device = device()
    try await withLostClaim(device) { controller in
      let app = AppModel()
      try await controller.signInAfterLostClaim { try app.adopt($0) }
      #expect(app.record == DeviceRecord(deviceId: "dev-1", origin: pinned.origin))
      for _ in 0..<100 where app.session.restoring { await Task.megaYield() }
      #expect(!app.session.restoring)
      #expect(app.session.session == nil)
      #expect(app.session.restoreError == nil)
      // The new session asks for the sign-in through the pin made during setup.
      #expect(device.calls.contains(FakeDevice.Call(name: "fetch", args: ["GET /auth/info", "dev-1"])))
      #expect(!device.names.contains("forget"))
      #expect(!device.names.contains("clearCookies"))
    }
  }

  @Test func keepsTheScreenWhenTheDeviceCannotBeAdoptedSoItCanBeTriedAgain() async throws {
    struct Refused: Error {}
    try await withLostClaim(device()) { controller in
      await #expect(throws: Refused.self) {
        try await controller.signInAfterLostClaim { _ in throw Refused() }
      }
      #expect(controller.state.phase == .claimLost)
      var adopted: [AdoptableDevice] = []
      try await controller.signInAfterLostClaim { adopted.append($0) }
      #expect(adopted == [pinned])
    }
  }

  @Test func hasNothingToAdoptWhenThePiWasAlreadyOwned() async throws {
    // An owned Pi ends the pairing before its HTTPS identity is verified.
    let device = device(owned: true)
    try await withLostClaim(device) { controller in
      #expect(controller.origin == nil)
      var adopted: [AdoptableDevice] = []
      try await controller.signInAfterLostClaim { adopted.append($0) }
      #expect(adopted.isEmpty)
      #expect(device.operations.last == "session.cancel")
      #expect(controller.state.phase == .claimLost)
    }
  }

  @Test func doesNotSwitchServersOnceSetupWasLeft() async throws {
    try await withLostClaim(device()) { controller in
      controller.detach()
      var adopted: [AdoptableDevice] = []
      try await controller.signInAfterLostClaim { adopted.append($0) }
      #expect(adopted.isEmpty)
    }
  }
}
