import Foundation

// Pure state machine of "Join via invite". Side effects live in `JoinFlow`, which feeds the
// results of the device and HTTPS calls back in as events.

public enum JoinPhase: String, Equatable, Sendable {
  case checking  // reading the link
  case invalidLink  // not a valid invite link at all
  case pinning  // connecting and checking the CA fingerprint against the link
  case unreachable  // no address in the link answered
  case identityMismatch  // something answered, but with another CA than the link names
  case inspecting  // asking who invited
  case unusable  // unknown, expired, revoked or used
  case form  // choose username and password
  case redeeming
  case done
}

public enum JoinFormError: String, Equatable, Sendable {
  case usernameRequired = "USERNAME_REQUIRED"
  case passwordTooShort = "PASSWORD_TOO_SHORT"
  case passwordsDiffer = "PASSWORDS_DIFFER"
  case usernameTaken = "USERNAME_TAKEN"
  case weakPassword = "WEAK_PASSWORD"
  case rateLimited = "RATE_LIMITED"
  case failed = "FAILED"
}

public struct JoinState: Equatable, Sendable {
  public var phase: JoinPhase = .checking
  public var link: InviteLink?
  public var problem: InviteLink.Problem?
  /// The address that answered with the expected CA.
  public var endpoint: Endpoint?
  public var inviter: String?
  public var expiresAt: Millis?
  public var formError: JoinFormError?
  /// The last error code of the failing step, for the diagnostic line.
  public var errorCode: String?

  public init() {}
}

public enum JoinEvent: Equatable, Sendable {
  case linkChecked(Result<InviteLink, InviteLink.Problem>)
  case pinned(Endpoint)
  case pinFailed(mismatch: Bool, code: String?)
  case retry
  case inspected(inviter: String, expiresAt: Millis)
  case inspectFailed(code: String?)
  case inviteUnusable
  case formEdited
  case formInvalid(JoinFormError)
  case submit
  case redeemed
  case redeemFailed(JoinFormError, code: String?)
  case redeemUnusable
}

public enum JoinMachine {
  public static let minimumPasswordLength = 12

  /// Client-side checks before anything is sent; the server enforces the strength policy.
  public static func validate(username: String, password: String, confirmation: String) -> JoinFormError? {
    if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .usernameRequired }
    if password.unicodeScalars.count < minimumPasswordLength { return .passwordTooShort }
    return password == confirmation ? nil : .passwordsDiffer
  }

  public static func reduce(_ state: JoinState, _ event: JoinEvent) -> JoinState {
    var next = state
    switch event {
    case .linkChecked(.success(let link)):
      next = JoinState()
      next.phase = .pinning
      next.link = link
    case .linkChecked(.failure(let problem)):
      next = JoinState()
      next.phase = .invalidLink
      next.problem = problem
    case .pinned(let endpoint):
      guard state.phase == .pinning else { return state }
      next.phase = .inspecting
      next.endpoint = endpoint
      next.errorCode = nil
    case .pinFailed(let mismatch, let code):
      guard state.phase == .pinning else { return state }
      next.phase = mismatch ? .identityMismatch : .unreachable
      next.errorCode = code
    case .retry:
      // Only the failures that may be transient can be retried; a mismatch never is.
      if state.phase == .unreachable {
        next.phase = .pinning
        next.errorCode = nil
      } else if state.phase == .form, state.formError == .failed {
        next.formError = nil
      } else {
        return state
      }
    case .inspected(let inviter, let expiresAt):
      guard state.phase == .inspecting else { return state }
      next.phase = .form
      next.inviter = inviter
      next.expiresAt = expiresAt
      next.formError = nil
    case .inspectFailed(let code):
      guard state.phase == .inspecting else { return state }
      next.phase = .unreachable
      next.errorCode = code
    case .inviteUnusable, .redeemUnusable:
      guard state.phase == .inspecting || state.phase == .redeeming else { return state }
      next.phase = .unusable
      next.formError = nil
    case .formEdited:
      guard state.phase == .form, state.formError != nil else { return state }
      next.formError = nil
    case .formInvalid(let error):
      guard state.phase == .form else { return state }
      next.formError = error
    case .submit:
      guard state.phase == .form else { return state }
      next.phase = .redeeming
      next.formError = nil
    case .redeemed:
      guard state.phase == .redeeming else { return state }
      next.phase = .done
    case .redeemFailed(let error, let code):
      guard state.phase == .redeeming else { return state }
      next.phase = .form
      next.formError = error
      next.errorCode = code
    }
    return next
  }
}
