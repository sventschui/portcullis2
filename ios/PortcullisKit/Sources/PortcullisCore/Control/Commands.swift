import Foundation
import PortcullisAPI

/// Ordinary control and settings operations. Each user intent gets one UUIDv7 retry key;
/// transport retries resend the identical body (ARCHITECTURE.md §6.2, §9.2).
public enum ControlOperation: String, Equatable, Sendable {
  case lock, unlock
  case clearOverride = "clear_override"
  case resetPreyBlock = "reset_prey_block"
  case resetEmergencyStop = "reset_emergency_stop"
  case setAutomation = "set_automation"
  case setCamera = "set_camera"

  var endpoint: (method: String, path: String) {
    switch self {
    case .lock: return ("POST", "/control/lock")
    case .unlock: return ("POST", "/control/unlock")
    case .clearOverride: return ("DELETE", "/control/override")
    case .resetPreyBlock: return ("POST", "/control/prey-block/reset")
    case .resetEmergencyStop: return ("POST", "/control/emergency-stop/reset")
    case .setAutomation: return ("PATCH", "/settings/automation")
    case .setCamera: return ("PATCH", "/settings/camera")
    }
  }

  /// Settings changes are not bound to the observed flap revision; flap actions are.
  var revisionBound: Bool {
    switch self {
    case .setAutomation, .setCamera: return false
    default: return true
    }
  }
}

public enum OverrideDuration: Equatable, Sendable, CaseIterable {
  case minutes15, hour1, hours8, indefinite

  /// Seconds, or nil for an explicitly indefinite override.
  public var seconds: Int? {
    switch self {
    case .minutes15: return 900
    case .hour1: return 3600
    case .hours8: return 28_800
    case .indefinite: return nil
    }
  }

  /// Key under `control`.
  public var labelKey: String {
    switch self {
    case .minutes15: return "duration15m"
    case .hour1: return "duration1h"
    case .hours8: return "duration8h"
    case .indefinite: return "durationIndefinite"
    }
  }
}

public enum ControlOptions: Equatable, Sendable {
  case none
  case duration(OverrideDuration)
  case enabled(Bool)
  case rotate180(Bool)
}

/// A JSON value of a control request body; `.null` is sent as an explicit `null`.
public enum BodyValue: Equatable, Sendable {
  case string(String), int(Int), bool(Bool), null

  var json: Any? {
    switch self {
    case .string(let value): return value
    case .int(let value): return value
    case .bool(let value): return value
    case .null: return nil
    }
  }
}

public struct ControlIntent: Equatable, Sendable {
  public let operation: ControlOperation
  public let method: String
  public let path: String
  public let body: [String: BodyValue]

  /// Builds the request for a new intent. Flap actions carry the revision the user saw, so a
  /// concurrent change by another phone is rejected (409) instead of applied blindly.
  public init(_ operation: ControlOperation, _ options: ControlOptions, key: String, status: (bootId: String, revision: Int)?) {
    var body: [String: BodyValue] = ["idempotencyKey": .string(key)]
    if operation.revisionBound, let status {
      body["expectedBootId"] = .string(status.bootId)
      body["expectedRevision"] = .int(status.revision)
    }
    if operation == .lock || operation == .unlock {
      var seconds: Int? = 900
      if case .duration(let duration) = options { seconds = duration.seconds }
      body["durationSeconds"] = seconds.map(BodyValue.int) ?? .null
    }
    if operation == .setAutomation {
      if case .enabled(let enabled) = options { body["enabled"] = .bool(enabled) } else { body["enabled"] = .bool(false) }
    }
    if operation == .setCamera {
      if case .rotate180(let rotate) = options { body["rotate180"] = .bool(rotate) } else { body["rotate180"] = .bool(false) }
    }
    self.operation = operation
    (method, path) = operation.endpoint
    self.body = body
  }

  /// The body as JSON values for `APIClient.json`, where an explicit `null` is kept.
  public var jsonBody: [String: Any?] { body.mapValues(\.json) }
}

public enum Commands {
  static let terminal: Set<Components.Schemas.CommandStatus> = [.confirmed, .failed, .cancelled, .expired]

  public static func isTerminal(_ status: Components.Schemas.CommandStatus) -> Bool { terminal.contains(status) }

  /// Whether another ordinary action must wait: a submission is in flight, or the admitted command
  /// is still moving. A command whose progress cannot be read does not block the screen.
  public static func isBusy(submitting: Bool, command: Command?, progressUnreadable: Bool) -> Bool {
    submitting || (command.map { !isTerminal($0.status) } ?? false && !progressUnreadable)
  }

  public enum Tone: Equatable, Sendable { case progress, success, error }

  public static func tone(_ status: Components.Schemas.CommandStatus) -> Tone {
    if status == .confirmed { return .success }
    return isTerminal(status) ? .error : .progress
  }

  /// The failure to show for a finished command, or nil while pending or confirmed.
  public static func failure(_ command: Command) -> LocalizedFailure? {
    switch command.status {
    case .failed:
      return command.failureReason.map { LocalizedFailure(.commandFailed, ["reason": $0]) } ?? LocalizedFailure(.commandFailedNoReason)
    case .cancelled: return LocalizedFailure(.commandCancelled)
    case .expired: return LocalizedFailure(.commandExpired)
    default: return nil
    }
  }

  /// Whether a failed submission may have been admitted. Then the same key and body must be
  /// retried; a definite rejection (4xx except 408/429) means a new intent needs a new key.
  public static func outcomeUnknown(_ error: Error) -> Bool {
    if let error = error as? ApiError { return error.status >= 500 || error.status == 408 || error.status == 429 }
    return !(error is LocalizedFailure)
  }
}
