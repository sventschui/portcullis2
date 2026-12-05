import Foundation
import PortcullisDevice

/// Keys under `errors.*` that app code raises itself (never servers).
public enum ErrorKey: String, Sendable {
  case generic, network, timeout, unexpectedResponse, sessionExpired, forbidden, notFound, conflict, expired
  case invalid, rateLimited, unavailable, requestFailed
  case codeUsernameTaken, codeAlreadyClaimed, codeSetupBusy, codeSetupLeaseExpired, codeCameraUnavailable
  case codeUserLimitReached, codeControlUnavailable, codeLiveViewBusy
  case noServer, invalidServerAddress, pushRequiresDevice, pushNotConfigured, pushDenied, pushTokenMissing
  case commandFailed, commandFailedNoReason, commandCancelled, commandExpired, commandPending
  case videoUnavailable, liveStopped, lastUser, passwordMismatch
  case codeInviteUnusable, codeInviteLimitReached, codeWeakPassword, codeOpaqueFailed, codeOpaqueUnavailable
  case codeRateLimited, passwordTooShort
}

/// An error whose user-facing text is a translation key.
public struct LocalizedFailure: Error, Equatable, Sendable {
  public let key: ErrorKey
  public let values: [String: String]

  public init(_ key: ErrorKey, _ values: [String: String] = [:]) {
    self.key = key
    self.values = values
  }
}

public enum ErrorDescription {
  static let codeKeys: [String: ErrorKey] = [
    "USERNAME_TAKEN": .codeUsernameTaken,
    "ALREADY_CLAIMED": .codeAlreadyClaimed,
    "SETUP_BUSY": .codeSetupBusy,
    "SETUP_LEASE_EXPIRED": .codeSetupLeaseExpired,
    "CAMERA_UNAVAILABLE": .codeCameraUnavailable,
    "LIVE_VIEW_BUSY": .codeLiveViewBusy,
    "LAST_USER": .lastUser,
    "USER_LIMIT_REACHED": .codeUserLimitReached,
    "REVISION_CONFLICT": .conflict,
    "IDEMPOTENCY_CONFLICT": .conflict,
    "KEY_EXPIRED": .expired,
    "CONTROL_UNAVAILABLE": .codeControlUnavailable,
    "INVITE_UNUSABLE": .codeInviteUnusable,
    "INVITE_LIMIT_REACHED": .codeInviteLimitReached,
    "WEAK_PASSWORD": .codeWeakPassword,
    "OPAQUE_FAILED": .codeOpaqueFailed,
    "OPAQUE_UNAVAILABLE": .codeOpaqueUnavailable,
    "RATE_LIMITED": .codeRateLimited,
  ]

  static let statusKeys: [Int: ErrorKey] = [
    401: .sessionExpired, 403: .forbidden, 404: .notFound, 409: .conflict, 410: .expired,
    422: .invalid, 429: .rateLimited, 503: .unavailable,
  ]

  /// Maps any thrown value to a translation key; server text other than the stable `code` is never shown.
  public static func describe(_ error: Error) -> LocalizedText {
    switch error {
    case let error as LocalizedFailure:
      return LocalizedText("errors.\(error.key.rawValue)", error.values)
    case let error as ApiError:
      if let code = error.code, let key = codeKeys[code] {
        return LocalizedText("errors.\(key.rawValue)")
      }
      if let key = statusKeys[error.status] {
        return LocalizedText("errors.\(key.rawValue)")
      }
      return error.status >= 500
        ? LocalizedText("errors.unavailable")
        : LocalizedText("errors.requestFailed", ["status": String(error.status)])
    case is UnexpectedResponse, is DecodingError:
      return LocalizedText("errors.unexpectedResponse")
    case let error as URLError where error.code == .timedOut:
      return LocalizedText("errors.timeout")
    case is URLError:
      return LocalizedText("errors.network")
    case let error as DeviceFailure:
      switch error.code {
      case "NETWORK_TIMEOUT": return LocalizedText("errors.timeout")
      case "NETWORK_UNREACHABLE", "TLS_UNTRUSTED": return LocalizedText("errors.network")
      default: return LocalizedText("errors.generic")
      }
    default:
      return LocalizedText("errors.generic")
    }
  }
}
