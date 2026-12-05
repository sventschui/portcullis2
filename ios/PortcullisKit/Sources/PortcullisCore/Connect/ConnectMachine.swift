import Foundation
import PortcullisDevice

// Pure state machine of "Connect to my Portcullis" (a new or replacement phone for an existing
// account, via OPAQUE). Side effects live in `ConnectFlow`, which feeds their results back as events.

public enum ConnectPhase: String, Equatable, Sendable {
  case discover  // Bonjour list, or typing an address
  case checking  // reading the chosen Portcullis over a connection that is not trusted yet
  case unreachable
  case unowned  // the Portcullis has no owner yet: set it up over Bluetooth instead
  case wrongDevice  // it is not the device Bonjour announced
  case credentials
  case verifying  // creating KE1, asking the server, verifying KE2 locally
  case signingIn  // KE2 verified: sending KE3
  case verificationFailed  // "Couldn't verify this Portcullis": no instant retry
  case rejected  // the server did not accept KE3 (login expired or password changed meanwhile)
  case rateLimited
  case failed  // another failure after the credentials were entered; safe to try again
  case done
}

public struct ConnectTarget: Equatable, Sendable {
  public let endpoint: Endpoint
  /// The device ID Bonjour announced, when the target came from the list.
  public let expectedDeviceId: String?
  public let name: String?
}

public struct ObservedDevice: Equatable, Sendable {
  public let deviceId: String
  public let fingerprint: String
}

public struct ConnectState: Equatable, Sendable {
  public var phase: ConnectPhase = .discover
  public var devices: [DiscoveredDevice] = []
  public var browsing = false
  public var target: ConnectTarget?
  /// What the Portcullis said about itself over the untrusted connection.
  public var observed: ObservedDevice?
  /// Before this instant "Start over" is disabled after a verification failure.
  public var cooldownUntil: Date?
  public var errorCode: String?
  /// Seconds from a `Retry-After`, when the server sent one.
  public var retryAfterSeconds: Int?

  public init() {}
}

public enum ConnectEvent: Equatable, Sendable {
  case browseStarted
  case browseFailed(code: String?)
  case deviceFound(DiscoveredDevice)
  case deviceLost(name: String)
  case chooseDevice(DiscoveredDevice)
  case chooseAddress(Endpoint)
  case observed(deviceId: String, fingerprint: String)
  case observeFailed(code: String?)
  case unowned
  case wrongDevice
  case submit
  case signingIn
  case verificationFailed(now: Date)
  case rejected(code: String?)
  case rateLimited(retryAfterSeconds: Int?)
  case failed(code: String?)
  case connected
  case back
  case retry
  case startOver(now: Date)
}

public enum ConnectMachine {
  /// The wait before "Start over" works after a verification failure.
  public static let verificationCooldown: TimeInterval = 30

  public static func sorted(_ devices: [DiscoveredDevice]) -> [DiscoveredDevice] {
    devices.sorted {
      let byName = $0.name.localizedCompare($1.name)
      return byName != .orderedSame ? byName == .orderedAscending : $0.deviceId < $1.deviceId
    }
  }

  /// Seconds until "Start over" works; 0 when it does.
  public static func cooldownRemainingSeconds(_ state: ConnectState, now: Date) -> Int {
    guard state.phase == .verificationFailed, let until = state.cooldownUntil else { return 0 }
    return max(0, Int(until.timeIntervalSince(now).rounded(.up)))
  }

  // swiftlint:disable:next function_body_length
  public static func reduce(_ state: ConnectState, _ event: ConnectEvent) -> ConnectState {
    var next = state
    switch event {
    case .browseStarted:
      next.browsing = true
    case .browseFailed(let code):
      next.browsing = false
      next.errorCode = code
    case .deviceFound(let device):
      next.devices = sorted(state.devices.filter { $0.name != device.name } + [device])
    case .deviceLost(let name):
      next.devices = state.devices.filter { $0.name != name }
    case .chooseDevice(let device):
      guard state.phase == .discover else { return state }
      next.phase = .checking
      next.target = ConnectTarget(endpoint: Endpoint(host: device.host, port: device.port), expectedDeviceId: device.deviceId, name: device.name)
      next.observed = nil
      next.errorCode = nil
    case .chooseAddress(let endpoint):
      guard state.phase == .discover else { return state }
      next.phase = .checking
      next.target = ConnectTarget(endpoint: endpoint, expectedDeviceId: nil, name: nil)
      next.observed = nil
      next.errorCode = nil
    case .observed(let deviceId, let fingerprint):
      guard state.phase == .checking else { return state }
      next.phase = .credentials
      next.observed = ObservedDevice(deviceId: deviceId, fingerprint: fingerprint)
    case .observeFailed(let code):
      guard state.phase == .checking else { return state }
      next.phase = .unreachable
      next.errorCode = code
    case .unowned:
      guard state.phase == .checking else { return state }
      next.phase = .unowned
    case .wrongDevice:
      guard state.phase == .checking else { return state }
      next.phase = .wrongDevice
    case .submit:
      guard state.phase == .credentials else { return state }
      next.phase = .verifying
      next.errorCode = nil
      next.retryAfterSeconds = nil
    case .signingIn:
      guard state.phase == .verifying else { return state }
      next.phase = .signingIn
    case .verificationFailed(let now):
      guard state.phase == .verifying || state.phase == .signingIn else { return state }
      next.phase = .verificationFailed
      next.cooldownUntil = now.addingTimeInterval(verificationCooldown)
    case .rejected(let code):
      guard state.phase == .signingIn || state.phase == .verifying else { return state }
      next.phase = .rejected
      next.errorCode = code
    case .rateLimited(let seconds):
      guard state.phase == .verifying || state.phase == .signingIn else { return state }
      next.phase = .rateLimited
      next.retryAfterSeconds = seconds
    case .failed(let code):
      guard state.phase == .verifying || state.phase == .signingIn else { return state }
      next.phase = .failed
      next.errorCode = code
    case .connected:
      guard state.phase == .signingIn else { return state }
      next.phase = .done
    case .retry:
      // Back to the credentials after a failure that says nothing about the Portcullis.
      switch state.phase {
      case .failed, .rejected, .rateLimited:
        next.phase = .credentials
        next.errorCode = nil
      case .unreachable:
        next.phase = .checking
        next.errorCode = nil
      default:
        return state
      }
    case .back:
      // A verification failure has no way back except the cooldown-gated "Start over".
      switch state.phase {
      case .credentials, .unreachable, .unowned, .wrongDevice, .checking:
        next.phase = .discover
        next.target = nil
        next.observed = nil
        next.errorCode = nil
      default:
        return state
      }
    case .startOver(let now):
      switch state.phase {
      case .verificationFailed:
        if let until = state.cooldownUntil, now < until { return state }
        next.phase = .discover
        next.target = nil
        next.observed = nil
        next.cooldownUntil = nil
      case .failed, .rejected, .rateLimited:
        next.phase = .discover
        next.target = nil
        next.observed = nil
        next.errorCode = nil
      default:
        return state
      }
    }
    return next
  }
}
