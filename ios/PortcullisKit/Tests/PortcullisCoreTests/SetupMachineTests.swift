import PortcullisDevice
import Testing

@testable import PortcullisCore

private let device = NearbyDevice(peripheralId: "p1", name: "PC-2F58A1", rssi: -50)
private let ethernet = OnlineNetwork(kind: .ethernet, ssid: nil)
private let homeWifi = OnlineNetwork(kind: .wifi, ssid: "Internetz")

private func run(_ events: [SetupEvent], from state: SetupState = SetupState()) -> SetupState {
  events.reduce(state, SetupMachine.reduce)
}

private let connected = run([
  .scanStarted, .deviceFound(device), .selectDevice(peripheralId: "p1"), .handshakeDone(deviceId: "dev-1"),
])

private func at(_ phase: SetupPhase, _ change: (inout SetupState) -> Void = { _ in }) -> SetupState {
  var state = connected
  state.phase = phase
  change(&state)
  return state
}

private func reduce(_ state: SetupState, _ event: SetupEvent) -> SetupState { SetupMachine.reduce(state, event) }

@Suite("Setup machine: pairing")
struct SetupPairingTests {
  @Test func listsNearbyDevicesStrongestFirstAndSelectsOne() {
    let state = run([
      .scanStarted,
      .deviceFound(NearbyDevice(peripheralId: "weak", name: device.name, rssi: -90)),
      .deviceFound(device),
      .deviceFound(NearbyDevice(peripheralId: "p1", name: device.name, rssi: -40)),
    ])
    #expect(state.phase == .devices)
    #expect(state.devices.map { [$0.peripheralId, "\($0.rssi)"] } == [["p1", "-40"], ["weak", "-90"]])
    let selected = reduce(state, .selectDevice(peripheralId: "p1"))
    #expect(selected.phase == .connecting)
    #expect(selected.connectStep == .encrypting)
    #expect(selected.device == SetupDevice(peripheralId: "p1", name: "PC-2F58A1", deviceId: nil))
  }

  @Test func showsNoDeviceFoundAfterTheScanTimeout() {
    #expect(run([.scanStarted, .scanTimedOut]).phase == .noDevice)
  }

  @Test func doesNotTimeOutOnceSomethingWasFound() {
    #expect(run([.scanStarted, .deviceFound(device), .scanTimedOut]).phase == .devices)
  }

  @Test func remembersTheDeviceAfterTheHandshake() {
    #expect(connected.phase == .connecting)
    #expect(connected.connectStep == .remembering)
    #expect(connected.device?.deviceId == "dev-1")
  }

  @Test func asksForWifiWhenThePiHasNoNetworkYet() {
    let state = reduce(connected, .sessionReady(online: nil, owned: false))
    #expect(state.phase == .country)
    #expect(state.online == nil)
    #expect(state.reusing == false)
  }

  @Test func skipsWifiOnEthernet() {
    let state = reduce(connected, .sessionReady(online: ethernet, owned: false))
    #expect(state.phase == .reaching)
    #expect(state.reusing)
    #expect(state.reachStep == .addressed)
  }

  @Test func routesAnAlreadyOwnedPiToSignIn() {
    #expect(reduce(connected, .sessionReady(online: ethernet, owned: true)).phase == .claimLost)
  }

  @Test(arguments: [
    ("SETUP_WINDOW_CLOSED", SetupPhase.windowClosed),
    ("SETUP_BUSY", .busy),
    ("DEVICE_IDENTITY_CHANGED", .identityChanged),
    ("HANDSHAKE_FAILED", .pairingFailed),
    ("BLE_TIMEOUT", .pairingFailed),
    ("CLIENT_NOT_AUTHORIZED", .pairingFailed),
    ("RATE_LIMITED", .pairingFailed),
    ("BLUETOOTH_UNAVAILABLE", .bluetoothOff),
  ])
  func mapsFailuresWhileConnecting(code: String, phase: SetupPhase) {
    #expect(reduce(connected, .failed(code: code)).phase == phase)
  }

  @Test func treatsABLEDropDuringPairingAsAFailedPairing() {
    #expect(reduce(connected, .connectionLost).phase == .pairingFailed)
  }

  @Test func canRetryTheSameDeviceAfterAFailure() {
    let failed = reduce(connected, .failed(code: "HANDSHAKE_FAILED"))
    #expect(reduce(failed, .selectDevice(peripheralId: "p1")).phase == .connecting)
  }
}

@Suite("Setup machine: Pi already on Wi-Fi")
struct SetupAlreadyOnlineTests {
  let offered = reduce(connected, .sessionReady(online: homeWifi, owned: false))

  @Test func offersToKeepTheNetworkInsteadOfJoining() {
    #expect(offered.phase == .alreadyOnline)
    #expect(offered.online == homeWifi)
    #expect(offered.reusing == false)
    #expect(SetupMachine.screen(for: .alreadyOnline) == .wifi)
    #expect(SetupMachine.step(for: .alreadyOnline) == (2, "wifi"))
  }

  @Test func continuesOnTheCurrentNetwork() {
    let state = reduce(offered, .keepNetwork)
    #expect(state.phase == .reaching)
    #expect(state.reusing)
    #expect(state.reachStep == .addressed)
  }

  @Test func canChooseADifferentNetworkAndComeBack() {
    let choosing = reduce(offered, .chooseOtherNetwork)
    #expect(choosing.phase == .country)
    #expect(choosing.reusing == false)
    #expect(SetupMachine.backTarget(choosing) == .alreadyOnline)
    #expect(reduce(choosing, .back).phase == .alreadyOnline)
    #expect(SetupMachine.backTarget(offered) == .devices)
  }

  @Test func offersAnotherNetworkWhenThePiCantBeReachedOnTheCurrentOne() {
    let failed = run([.keepNetwork, .failed(code: "NOT_DISCOVERED")], from: offered)
    #expect(failed.phase == .wifiFailed)
    #expect(failed.reusing)
    #expect(SetupMachine.backTarget(failed) == nil)
    let other = reduce(failed, .chooseOtherNetwork)
    #expect(other.phase == .country)
    #expect(other.reusing == false)
    #expect(other.errorCode == nil)
  }

  @Test func ignoresKeepAndChooseOutsideTheirScreens() {
    #expect(reduce(connected, .keepNetwork) == connected)
    #expect(reduce(connected, .chooseOtherNetwork) == connected)
  }

  @Test func pausesOnADroppedLinkAndResumesOnTheOffer() {
    let lost = reduce(offered, .connectionLost)
    #expect(lost.phase == .connectionLost)
    #expect(lost.resumePhase == .alreadyOnline)
    #expect(reduce(lost, .reconnected).phase == .alreadyOnline)
  }
}

@Suite("Setup machine: network")
struct SetupNetworkTests {
  let networks = [WifiNetwork(ssid: "Home network", signal: 80, security: "WPA2/WPA3")]

  @Test func scansAfterTheCountryIsConfirmed() {
    let scanning = reduce(at(.country), .countryConfirmed("DE"))
    #expect(scanning.phase == .wifiScanning)
    #expect(scanning.country == "DE")
    #expect(reduce(scanning, .wifiScanned(networks)).phase == .wifiList)
    #expect(reduce(scanning, .wifiScanned([])).phase == .wifiEmpty)
  }

  @Test func asksForThePasswordOfAVisibleNetworkOrTheDetailsOfAHiddenOne() {
    let list = at(.wifiList) { $0.networks = networks }
    let chosen = reduce(list, .chooseNetwork(networks[0]))
    #expect(chosen.phase == .wifiPassword)
    #expect(chosen.network == ChosenNetwork(ssid: "Home network", security: "WPA2/WPA3", hidden: false))
    #expect(reduce(list, .chooseHidden).phase == .wifiHidden)
  }

  @Test func followsTheWifiOperationToTheTrustedLocalConnection() {
    let joining = reduce(
      at(.wifiPassword) { $0.networks = networks },
      .join(ChosenNetwork(ssid: "Home network", security: "WPA2/WPA3", hidden: false), operationId: "op-1")
    )
    #expect(joining.phase == .joining)
    #expect(joining.operationId == "op-1")
    #expect(joining.operationState == .pending)
    let linked = reduce(joining, .operationUpdated(.linkConnected, errorCode: nil))
    #expect(linked.phase == .joining)
    #expect(linked.operationState == .linkConnected)
    let ready = reduce(linked, .operationUpdated(.apiReady, errorCode: nil))
    #expect(ready.phase == .reaching)
    #expect(ready.reachStep == .verifying)
    #expect(reduce(ready, .reached).phase == .owner)
  }

  @Test func showsAWrongPasswordAsAFailedJoin() {
    let state = reduce(at(.joining), .operationUpdated(.failed, errorCode: "WRONG_PASSWORD"))
    #expect(state.phase == .wifiFailed)
    #expect(state.errorCode == "WRONG_PASSWORD")
  }

  @Test func stopsBeforeCredentialsWhenThePisTLSIdentityDoesNotVerify() {
    #expect(reduce(at(.reaching), .failed(code: "TLS_UNTRUSTED")).phase == .verifyFailed)
    #expect(reduce(at(.reaching), .failed(code: "DEVICE_IDENTITY_CHANGED")).phase == .verifyFailed)
  }

  @Test func treatsAnUnreachablePiAsAFailedConnection() {
    #expect(reduce(at(.reaching), .failed(code: "NETWORK_UNREACHABLE")).phase == .wifiFailed)
  }
}

@Suite("Setup machine: BLE drop and resume")
struct SetupResumeTests {
  @Test func pausesOnConnectionLostAndResumesTheSameStep() {
    let lost = reduce(at(.wifiList), .connectionLost)
    #expect(lost.phase == .connectionLost)
    #expect(lost.resumePhase == .wifiList)
    let resumed = reduce(lost, .reconnected)
    #expect(resumed.phase == .wifiList)
    #expect(resumed.resumePhase == nil)
  }

  @Test func rescansRatherThanResumingAHalfFinishedScan() {
    #expect(reduce(at(.wifiScanning), .connectionLost).resumePhase == .country)
  }

  @Test func resumesAJoinFromTheOperationStateReadAfterReconnecting() {
    let lost = reduce(at(.joining) { $0.operationId = "op-1" }, .connectionLost)
    let advanced = reduce(lost, .operationUpdated(.apiReady, errorCode: nil))
    #expect(advanced.phase == .connectionLost)
    #expect(advanced.resumePhase == .reaching)
    #expect(reduce(advanced, .reconnected).phase == .reaching)
    let failed = reduce(lost, .operationUpdated(.failed, errorCode: "WRONG_PASSWORD"))
    #expect(failed.phase == .wifiFailed)
    #expect(failed.resumePhase == nil)
  }

  @Test func showsAnExpiredLeaseAfterReconnectingTooLate() {
    let lost = reduce(at(.owner), .connectionLost)
    #expect(reduce(lost, .failed(code: "SETUP_LEASE_EXPIRED")).phase == .leaseExpired)
  }

  @Test(arguments: ["BLE_DISCONNECTED", "BLE_TIMEOUT", "NOT_CONNECTED", "PROTOCOL_ERROR"])
  func treatsLinkFailuresDuringAJoinAsALostConnection(code: String) {
    for phase in [SetupPhase.joining, .reaching] {
      let state = reduce(at(phase), .failed(code: code))
      #expect(state.phase == .connectionLost)
      #expect(state.resumePhase == phase)
      #expect(state.errorCode == code)
    }
  }

  @Test func resumesALostWifiScanFromTheCountryStep() {
    let state = reduce(at(.wifiScanning), .failed(code: "BLE_DISCONNECTED"))
    #expect(state.phase == .connectionLost)
    #expect(state.resumePhase == .country)
  }

  @Test func keepsTheResumeTargetAcrossRepeatedFailures() {
    let lost = reduce(at(.joining), .connectionLost)
    let again = reduce(lost, .failed(code: "BLE_TIMEOUT"))
    #expect(again.phase == .connectionLost)
    #expect(again.resumePhase == .joining)
  }
}

@Suite("Setup machine: owner")
struct SetupOwnerTests {
  @Test func validatesThePasswordLengthLocally() {
    #expect(SetupMachine.validateOwner(username: "sam", password: "short") == .passwordTooShort)
    #expect(SetupMachine.validateOwner(username: " ", password: "long enough password") == .invalid)
    #expect(SetupMachine.validateOwner(username: "sam", password: "long enough password") == nil)
  }

  @Test func clearsAFieldErrorOnceTheOwnerEditsTheForm() {
    #expect(reduce(at(.owner) { $0.ownerError = .usernameTaken }, .ownerEdited).ownerError == nil)
  }

  @Test func claimsAndFinishes() {
    let claiming = reduce(at(.owner), .submitOwner(username: "sam"))
    #expect(claiming.phase == .claiming)
    #expect(claiming.username == "sam")
    #expect(reduce(claiming, .claimed).phase == .done)
  }

  @Test func returnsToTheFormWhenTheUsernameIsTaken() {
    let state = reduce(at(.claiming), .failed(code: "USERNAME_TAKEN"))
    #expect(state.phase == .owner)
    #expect(state.ownerError == .usernameTaken)
  }

  @Test func fallsBackToSignInWhenTheClaimResponseIsLost() {
    #expect(reduce(at(.claiming), .claimLost).phase == .claimLost)
    #expect(reduce(at(.claiming), .failed(code: "ALREADY_CLAIMED")).phase == .claimLost)
  }
}

@Suite("Setup machine: navigation")
struct SetupNavigationTests {
  @Test func mapsEveryPhaseToASetupScreenAndStep() {
    #expect(SetupMachine.screen(for: .start) == .start)
    #expect(SetupMachine.screen(for: .connectionLost) == .nearby)
    #expect(SetupMachine.screen(for: .wifiHidden) == .wifi)
    #expect(SetupMachine.screen(for: .verifyFailed) == .network)
    #expect(SetupMachine.screen(for: .claimLost) == .owner)
    #expect(SetupMachine.screen(for: .done) == .done)
    #expect(SetupMachine.step(for: .joining) == (2, "wifi"))
    #expect(SetupMachine.step(for: .owner) == (3, "owner"))
  }

  @Test func goesBackWithinAStepAndHidesBackWhileWorkIsInFlight() {
    #expect(SetupMachine.backTarget(at(.wifiPassword) { $0.networks = [] }) == .wifiEmpty)
    #expect(SetupMachine.backTarget(at(.wifiList)) == .country)
    #expect(SetupMachine.backTarget(at(.joining)) == nil)
    #expect(SetupMachine.backTarget(at(.claiming)) == nil)
    #expect(reduce(at(.devices), .back).phase == .start)
    #expect(reduce(at(.claiming), .back).phase == .claiming)
  }

  @Test func keepsTheChosenCountryOnReset() {
    let state = reduce(at(.done) { $0.country = "DE" }, .reset)
    #expect(state.phase == .start)
    #expect(state.country == "DE")
    #expect(state.device == nil)
  }

  @Test func mapsUnknownFailuresByContext() {
    #expect(SetupMachine.phase(forError: "WEIRD", in: .wifiScanning) == .wifiEmpty)
    #expect(SetupMachine.phase(forError: "WEIRD", in: .country) == .connectionLost)
    #expect(SetupMachine.phase(forError: "WEIRD", in: .claiming) == .owner)
    #expect(SetupMachine.phase(forError: "BLE_TIMEOUT", in: .claiming) == .owner)
  }
}
