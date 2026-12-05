import Foundation

/// The rules for account names shared by every username field.
public enum Username {
  /// The server accepts at most this many characters (code points).
  public static let maxLength = 128

  public static func limited(_ value: String, to length: Int = maxLength) -> String {
    value.unicodeScalars.count <= length ? value : String(String.UnicodeScalarView(value.unicodeScalars.prefix(length)))
  }

  /// Equal for two spellings the server treats as the same account.
  public static func key(_ value: String) -> String {
    value.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

/// What to do after a failed `POST /users` (the contract has no idempotency key for it).
public enum CreateOutcome: Equatable, Sendable {
  /// The username exists already: nothing was lost, the user needs another name.
  case taken
  /// The server answered with a definite rejection; show it.
  case failed
  /// No answer came back, and the account exists: its one-time password was lost.
  case lost(User)
  /// No answer came back and the account does not exist: creating again is safe.
  case retry
  /// No answer came back and the list couldn't be read: the account may or may not exist.
  case unknown

  /// Decides from the error and, for an ambiguous failure (timeout, dropped connection), from a
  /// fresh list of users whether the account was created without its password reaching the app.
  /// `knownBefore` are the account IDs listed before the request was sent.
  public init(error: Error, usersAfter: [User]?, username: String, knownBefore: Set<String> = []) {
    if let error = error as? ApiError {
      self = error.status == 409 && (error.code == nil || error.code == "USERNAME_TAKEN") ? .taken : .failed
    } else if error is LocalizedFailure {
      // Raised by the app before anything was sent.
      self = .failed
    } else {
      self = .unanswered(usersAfter: usersAfter, username: username, knownBefore: knownBefore)
    }
  }

  /// What became of a request that got no answer, judged by the list read afterwards (nil when it
  /// couldn't be read). An account that was listed before the request, or that someone has already
  /// signed in to, is not the one just requested: it must not be offered for deletion.
  public static func unanswered(usersAfter: [User]?, username: String, knownBefore: Set<String> = []) -> CreateOutcome {
    guard let usersAfter else { return .unknown }
    let wanted = Username.key(username)
    guard let existing = usersAfter.first(where: { Username.key($0.username) == wanted }) else { return .retry }
    return knownBefore.contains(existing.id) || !existing.mustChangePassword ? .taken : .lost(existing)
  }
}
