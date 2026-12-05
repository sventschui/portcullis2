import Foundation
import PortcullisDevice

// Pure setup state machine. Side effects live in `SetupController`, which feeds the results of
// BLE and HTTPS calls back in as events. Phases map 1:1 to the Figma setup frames (15.x).

public enum SetupPhase: String, Equatable, Sendable {
  case start  // 15.1
  case bluetoothOff  // 15.1b
  case scanning  // 15.2 (scanning)
  case devices  // 15.2
  case noDevice  // 15.2b
  case pairingFailed  // 15.2c
  case connecting  // 15.2d
  case windowClosed  // 15.2e
  case busy  // 15.2f
  case connectionLost  // 15.2g
  case leaseExpired  // 15.2h
  case identityChanged  // 15.2i
  case alreadyOnline  // 15.3a
  case country  // 15.3
  case wifiList  // 15.4
  case wifiHidden  // 15.4b
  case wifiPassword  // 15.4c
  case wifiScanning  // 15.4d
  case wifiEmpty  // 15.4e
  case joining  // 15.4f
  case reaching  // 15.5
  case wifiFailed  // 15.5b
  case verifyFailed  // 15.5c
  case owner  // 15.6, 15.6a, 15.6b
  case claiming  // 15.6c
  case claimLost  // 15.6d
  case done  // 15.7
}

public enum ConnectStep: Int, Equatable, Sendable, CaseIterable {
  case found, encrypting, remembering
}

public enum ReachStep: Equatable, Sendable {
  case linked, addressed, verifying
}

public enum OwnerError: String, Equatable, Sendable {
  case usernameTaken = "USERNAME_TAKEN"
  case passwordTooShort = "PASSWORD_TOO_SHORT"
  case invalid = "INVALID"
}

public struct ChosenNetwork: Equatable, Sendable {
  public let ssid: String
  public let security: String
  public let hidden: Bool

  public init(ssid: String, security: String, hidden: Bool) {
    self.ssid = ssid
    self.security = security
    self.hidden = hidden
  }
}

public struct SetupDevice: Equatable, Sendable {
  public var peripheralId: String
  public var name: String
  public var deviceId: String?
}

public struct SetupState: Equatable, Sendable {
  public var phase: SetupPhase = .start
  public var devices: [NearbyDevice] = []
  public var device: SetupDevice?
  public var connectStep: ConnectStep = .found
  /// Where to continue after a BLE reconnect.
  public var resumePhase: SetupPhase?
  public var country = "CH"
  public var networks: [WifiNetwork] = []
  public var network: ChosenNetwork?
  public var operationId: String?
  public var operationState: OperationState?
  /// The network the Pi was already on when the session opened.
  public var online: OnlineNetwork?
  /// True when setup keeps that network and skips joining Wi-Fi.
  public var reusing = false
  public var reachStep: ReachStep = .linked
  public var username: String?
  public var ownerError: OwnerError?
  public var errorCode: String?

  public init() {}
}

public enum SetupEvent: Equatable, Sendable {
  case reset
  case bluetoothUnavailable
  case scanStarted
  case deviceFound(NearbyDevice)
  case scanTimedOut
  case selectDevice(peripheralId: String)
  case handshakeDone(deviceId: String)
  case sessionReady(online: OnlineNetwork?, owned: Bool)
  case keepNetwork
  case chooseOtherNetwork
  case failed(code: String)
  case connectionLost
  case reconnected
  case countryConfirmed(String)
  case wifiScanned([WifiNetwork])
  case rescanWifi
  case chooseNetwork(WifiNetwork)
  case chooseHidden
  case join(ChosenNetwork, operationId: String)
  case operationUpdated(OperationState, errorCode: String?)
  case reachProgress(ReachStep)
  case reached
  case ownerInvalid(OwnerError)
  case ownerEdited
  case submitOwner(username: String)
  case claimed
  case claimLost
  case back
}

public enum SetupMachine {
  /// Phases that need the encrypted BLE session; a drop there pauses on "connection lost".
  static let sessionPhases: Set<SetupPhase> = [
    .alreadyOnline, .country, .wifiScanning, .wifiList, .wifiEmpty, .wifiPassword, .wifiHidden, .joining, .reaching, .wifiFailed, .owner,
  ]

  public static func needsSession(_ phase: SetupPhase) -> Bool { sessionPhases.contains(phase) }

  /// Maps a contract or native error code to the screen that explains it.
  public static func phase(forError code: String, in phase: SetupPhase) -> SetupPhase {
    switch code {
    case "BLUETOOTH_UNAVAILABLE": return .bluetoothOff
    case "SETUP_WINDOW_CLOSED": return .windowClosed
    case "SETUP_BUSY": return .busy
    case "SETUP_LEASE_EXPIRED", "CLIENT_NOT_AUTHORIZED": return phase == .connecting ? .pairingFailed : .leaseExpired
    case "DEVICE_IDENTITY_CHANGED": return phase == .reaching ? .verifyFailed : .identityChanged
    case "TLS_UNTRUSTED": return .verifyFailed
    case "ALREADY_CLAIMED": return .claimLost
    case "USERNAME_TAKEN": return .owner
    case "NETWORK_UNREACHABLE", "NETWORK_TIMEOUT", "NOT_DISCOVERED":
      return phase == .reaching || phase == .joining ? .wifiFailed : phase
    case "BLE_DISCONNECTED", "BLE_TIMEOUT", "NOT_CONNECTED", "PROTOCOL_ERROR":
      // The link broke under an in-flight request: pause and reconnect instead of blaming the network.
      return needsSession(phase) || phase == .connectionLost ? .connectionLost : otherError(phase)
    default:
      return otherError(phase)
    }
  }

  static func otherError(_ phase: SetupPhase) -> SetupPhase {
    switch phase {
    case .joining, .reaching: return .wifiFailed
    case .wifiScanning: return .wifiEmpty
    case .claiming: return .owner
    default: return needsSession(phase) || phase == .connectionLost ? .connectionLost : .pairingFailed
    }
  }

  /// Where BACK goes; nil hides the back button.
  public static func backTarget(_ state: SetupState) -> SetupPhase? {
    switch state.phase {
    case .bluetoothOff, .scanning, .devices, .noDevice: return .start
    case .pairingFailed, .connecting, .windowClosed, .busy, .identityChanged, .leaseExpired, .alreadyOnline: return .devices
    case .country: return state.online?.kind == .wifi ? .alreadyOnline : .devices
    case .wifiList, .wifiEmpty, .wifiScanning: return .country
    case .wifiPassword, .wifiHidden: return state.networks.isEmpty ? .wifiEmpty : .wifiList
    case .wifiFailed: return state.reusing ? nil : .wifiList
    default: return nil
    }
  }

  // swiftlint:disable:next cyclomatic_complexity function_body_length
  public static func reduce(_ state: SetupState, _ event: SetupEvent) -> SetupState {
    var next = state
    switch event {
    case .reset:
      next = SetupState()
      next.country = state.country
    case .bluetoothUnavailable:
      next.phase = .bluetoothOff
    case .scanStarted:
      next.phase = .scanning
      next.devices = []
      next.device = nil
      next.errorCode = nil
      next.resumePhase = nil
    case .deviceFound(let device):
      guard state.phase == .scanning || state.phase == .devices else { return state }
      next.phase = .devices
      next.devices = (state.devices.filter { $0.peripheralId != device.peripheralId } + [device])
        .sorted { $0.rssi > $1.rssi }
    case .scanTimedOut:
      guard state.phase == .scanning else { return state }
      next.phase = .noDevice
    case .selectDevice(let peripheralId):
      let found = state.devices.first { $0.peripheralId == peripheralId }
      let reuse = state.device?.peripheralId == peripheralId ? state.device : nil
      guard found != nil || reuse != nil else { return state }
      next.phase = .connecting
      next.connectStep = .encrypting
      next.device = reuse ?? SetupDevice(peripheralId: peripheralId, name: found?.name ?? "", deviceId: nil)
      next.errorCode = nil
    case .handshakeDone(let deviceId):
      guard state.phase == .connecting || state.phase == .connectionLost else { return state }
      next.connectStep = .remembering
      next.device?.deviceId = deviceId
    case .sessionReady(let online, let owned):
      if owned {
        next.phase = .claimLost
        next.resumePhase = nil
      } else if state.phase == .connectionLost, let resume = state.resumePhase {
        next.phase = resume
        next.resumePhase = nil
      } else if state.phase != .connecting {
        return state
      } else {
        next.online = online
        switch online?.kind {
        case .ethernet:
          next.phase = .reaching
          next.reusing = true
          next.reachStep = .addressed
        case .wifi:
          // Offer to keep it (15.3a) rather than joining a network it is already on.
          next.phase = .alreadyOnline
          next.reusing = false
        case nil:
          next.phase = .country
          next.reusing = false
        }
      }
    case .keepNetwork:
      guard state.phase == .alreadyOnline else { return state }
      next.phase = .reaching
      next.reusing = true
      next.reachStep = .addressed
    case .chooseOtherNetwork:
      guard state.phase == .alreadyOnline || (state.phase == .wifiFailed && state.online?.kind == .wifi) else { return state }
      next.phase = .country
      next.reusing = false
      next.errorCode = nil
    case .failed(let code):
      let phase = phase(forError: code, in: state.phase)
      next.phase = phase
      next.errorCode = code
      if code == "USERNAME_TAKEN" {
        next.ownerError = .usernameTaken
      } else if phase == .connectionLost {
        next.resumePhase = state.resumePhase ?? (state.phase == .wifiScanning ? .country : state.phase)
      }
    case .connectionLost:
      guard needsSession(state.phase) else {
        guard state.phase == .connecting else { return state }
        next.phase = .pairingFailed
        next.errorCode = "BLE_DISCONNECTED"
        return next
      }
      next.phase = .connectionLost
      next.resumePhase = state.phase == .wifiScanning ? .country : state.phase
    case .reconnected:
      guard state.phase == .connectionLost, let resume = state.resumePhase else { return state }
      next.phase = resume
      next.resumePhase = nil
    case .countryConfirmed(let country):
      next.phase = .wifiScanning
      next.country = country
      next.networks = []
    case .rescanWifi:
      next.phase = .wifiScanning
      next.networks = []
    case .wifiScanned(let networks):
      guard state.phase == .wifiScanning else { return state }
      next.phase = networks.isEmpty ? .wifiEmpty : .wifiList
      next.networks = networks
    case .chooseNetwork(let network):
      next.phase = .wifiPassword
      next.network = ChosenNetwork(ssid: network.ssid, security: network.security, hidden: false)
    case .chooseHidden:
      next.phase = .wifiHidden
      next.network = nil
    case .join(let network, let operationId):
      next.phase = .joining
      next.network = network
      next.operationId = operationId
      next.operationState = .pending
      next.errorCode = nil
    case .operationUpdated(let operationState, let errorCode):
      guard state.phase == .joining || state.phase == .connectionLost else { return state }
      next.operationState = operationState
      switch operationState {
      case .failed, .rolledBack:
        next.phase = .wifiFailed
        next.resumePhase = nil
        next.errorCode = errorCode ?? operationState.rawValue
      case .apiReady, .committed:
        if state.phase == .connectionLost {
          next.resumePhase = .reaching
        } else {
          next.phase = .reaching
        }
        next.reachStep = .verifying
      default:
        break
      }
    case .reachProgress(let step):
      guard state.phase == .reaching else { return state }
      next.reachStep = step
    case .reached:
      guard state.phase == .reaching else { return state }
      next.phase = .owner
    case .ownerInvalid(let error):
      next.phase = .owner
      next.ownerError = error
    case .ownerEdited:
      guard state.phase == .owner, state.ownerError != nil else { return state }
      next.ownerError = nil
    case .submitOwner(let username):
      guard state.phase == .owner else { return state }
      next.phase = .claiming
      next.username = username
      next.ownerError = nil
    case .claimed:
      guard state.phase == .claiming else { return state }
      next.phase = .done
    case .claimLost:
      guard state.phase == .claiming else { return state }
      next.phase = .claimLost
    case .back:
      guard let target = backTarget(state) else { return state }
      if target == .start {
        next = SetupState()
        next.country = state.country
      } else {
        next.phase = target
        next.ownerError = nil
      }
    }
    return next
  }

  public enum Screen: Equatable, Sendable {
    case start, nearby, wifi, network, owner, done
  }

  public static func screen(for phase: SetupPhase) -> Screen {
    switch phase {
    case .start, .bluetoothOff: return .start
    case .scanning, .devices, .noDevice, .pairingFailed, .connecting, .windowClosed, .busy, .connectionLost,
      .leaseExpired, .identityChanged:
      return .nearby
    case .alreadyOnline, .country, .wifiList, .wifiHidden, .wifiPassword, .wifiScanning, .wifiEmpty: return .wifi
    case .joining, .reaching, .wifiFailed, .verifyFailed: return .network
    case .owner, .claiming, .claimLost: return .owner
    case .done: return .done
    }
  }

  /// Setup bar step (1 Pair device · 2 Wi-Fi · 3 Owner account · 4 Done); `label` is a key under `setup.step`.
  public static func step(for phase: SetupPhase) -> (step: Int, label: String) {
    switch screen(for: phase) {
    case .wifi, .network: return (2, "wifi")
    case .owner: return (3, "owner")
    case .done: return (4, "done")
    default: return (1, "pair")
    }
  }

  public static let minimumPasswordLength = 12

  public static func validateOwner(username: String, password: String) -> OwnerError? {
    let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed.count > 128 { return .invalid }
    if password.count < minimumPasswordLength || password.count > 1024 { return .passwordTooShort }
    return nil
  }
}
