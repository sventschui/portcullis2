import Foundation
import Observation
import PortcullisAPI

/// A new account's one-time password. Memory only, until the user dismisses it.
public struct AccountPassword: Equatable, Sendable {
  public let userId: String
  public let username: String
  public let password: String

  public init(userId: String, username: String, password: String) {
    self.userId = userId
    self.username = username
    self.password = password
  }
}

/// What the Accounts screen still has to tell about one username.
public enum AccountNotice: Equatable, Sendable, Identifiable {
  /// Created: here is the password.
  case created(AccountPassword)
  /// The account exists, but its password never arrived. `failure` says why replacing it failed.
  case lost(User, failure: LocalizedText? = nil)
  /// No answer, and the list couldn't be read. `failure` says why the last check failed.
  case unknown(username: String, failure: LocalizedText? = nil)

  public var username: String {
    switch self {
    case .created(let account): return account.username
    case .lost(let user, _): return user.username
    case .unknown(let username, _): return username
    }
  }

  public var id: String { Username.key(username) }
}

/// Why the last attempt left no new account behind.
public struct AccountNotAdded: Equatable, Sendable {
  public let username: String
  public let reason: LocalizedText

  public init(username: String, reason: LocalizedText) {
    self.username = username
    self.reason = reason
  }
}

/// News a screen reader should speak; `id` changes even when the same news repeats.
public struct AccountAnnouncement: Equatable, Sendable {
  public let id: Int
  public let title: LocalizedText
  public let message: LocalizedText
}

/// Adding accounts. Every attempt ends in something to show: a password, a lost password, "not
/// added", or "unknown" with a way to check again. `POST /users` has no idempotency key, so a
/// request is never repeated blindly: usernames are unique on the server, and after a request
/// without an answer the account list decides what happened.
@MainActor
@Observable
public final class AccountCreation {
  public enum Activity: Equatable, Sendable {
    case adding
    /// Checking again for the notice with this `id`.
    case checking(String)
    /// Replacing the account with this user ID.
    case recreating(String)
  }

  /// The username field. Editing it dismisses the previous "not added".
  public var username = "" {
    didSet { if username != oldValue { notAdded = nil } }
  }
  /// One per username, newest first. Another attempt never silently drops a password.
  public private(set) var notices: [AccountNotice] = []
  public private(set) var notAdded: AccountNotAdded?
  public private(set) var activity: Activity?
  public private(set) var announcement: AccountAnnouncement?

  /// Names whose request got no answer, with the account IDs listed before it was sent. Such a
  /// request may still go through after the list no longer showed it.
  @ObservationIgnored private var unanswered: [String: Set<String>] = [:]
  @ObservationIgnored private let api: APIClient?
  @ObservationIgnored private let queries: QueryClient

  public static let queryKey = QueryKey("users")

  public init(api: APIClient?, queries: QueryClient) {
    self.api = api
    self.queries = queries
  }

  public static func list(_ api: APIClient) async throws -> [User] {
    try await api.call { try await $0.listUsers().ok.body.json }
  }

  public var canAdd: Bool { activity == nil && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  public func add() async {
    let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
    guard canAdd else { return }
    activity = .adding
    defer { activity = nil }
    notAdded = nil
    // An earlier request for this name is still unaccounted for: find out first.
    if case .unknown = notice(Username.key(name)) {
      guard await check(unknown: name) == .retry else { return }
      notAdded = nil
    }
    await send(name)
  }

  /// "Check again" on an unknown outcome.
  public func checkAgain(_ name: String) async {
    guard activity == nil, case .unknown = notice(Username.key(name)) else { return }
    activity = .checking(Username.key(name))
    defer { activity = nil }
    notAdded = nil
    await check(unknown: name)
  }

  /// Deletes the account whose password was lost, then creates it again for a new one.
  public func recreate(_ user: User) async {
    guard activity == nil else { return }
    activity = .recreating(user.id)
    defer { activity = nil }
    let key = Username.key(user.username)
    notAdded = nil
    replace(key, with: .lost(user))
    do {
      let api = try requireAPI()
      do {
        _ = try await api.call { try await $0.deleteUser(path: .init(userId: user.id), headers: .init(xPortcullisClient: clientHeader)).noContent }
      } catch let error as ApiError where error.status == 404 {
        // Already gone, e.g. deleted by an earlier attempt whose answer was lost.
      }
    } catch {
      let failure = ErrorDescription.describe(error)
      replace(key, with: .lost(user, failure: failure))
      announce(LocalizedText("users.createdUnknownTitle", ["username": user.username]), failure)
      queries.invalidate(Self.queryKey)
      return
    }
    await send(user.username)
    // The old account is gone, so "created, but the password was lost" no longer holds.
    if case .lost(let old, _) = notice(key), old.id == user.id { remove(key) }
    if let rejected = notAdded, username.isEmpty {
      // Offer the name for another try.
      username = user.username
      notAdded = rejected
    }
  }

  public func dismissPassword(userId: String) {
    notices.removeAll { if case .created(let account) = $0 { account.userId == userId } else { false } }
  }

  /// An account was deleted from the list: whatever was said about it is over.
  public func accountDeleted(_ user: User) {
    let key = Username.key(user.username)
    remove(key)
    unanswered[key] = nil
    notAdded = nil
  }

  /// The account list was loaded (again). An account that turns up after a request without an
  /// answer settles that request; a missing one is left to "Check again".
  public func accountsLoaded(_ users: [User]) {
    guard activity == nil else { return }
    for (key, knownBefore) in unanswered {
      if case .lost(let user) = CreateOutcome.unanswered(usersAfter: users, username: key, knownBefore: knownBefore) {
        if let notAdded, Username.key(notAdded.username) == key { self.notAdded = nil }
        lost(user, key: key)
      }
    }
  }

  // MARK: Steps

  private func send(_ name: String) async {
    let key = Username.key(name)
    let knownBefore = unanswered[key] ?? Set((queries.data(Self.queryKey, as: [User].self) ?? []).map(\.id))
    do {
      let api = try requireAPI()
      let result = try await api.call {
        try await $0.createUser(headers: .init(xPortcullisClient: clientHeader), body: .json(.init(username: name))).created.body.json
      }
      await succeeded(result, key: key)
    } catch {
      let answered = error is ApiError || error is LocalizedFailure
      if !answered { unanswered[key] = knownBefore }
      let usersAfter = answered ? nil : try? await list()
      var outcome = CreateOutcome(error: error, usersAfter: usersAfter, username: name, knownBefore: knownBefore)
      // "Taken" after a request without an answer may be that very request, gone through late.
      if outcome == .taken, answered, unanswered[key] != nil {
        outcome = .unanswered(usersAfter: try? await list(), username: name, knownBefore: knownBefore)
        // The server says the name exists even though the list doesn't show it.
        if outcome == .retry { outcome = .taken }
      }
      switch outcome {
      case .taken: rejectTaken(name)
      case .failed: reject(name, ErrorDescription.describe(error))
      case .retry: reject(name, LocalizedText("users.notAddedBody"))
      case .unknown: stillUnknown(name, failure: nil)
      case .lost(let user): lost(user, key: key)
      }
      queries.invalidate(Self.queryKey)
    }
  }

  /// Looks up what became of an unknown attempt. Returns the outcome after showing it.
  @discardableResult
  private func check(unknown name: String) async -> CreateOutcome {
    let key = Username.key(name)
    let users: [User]
    do {
      users = try await list()
    } catch {
      stillUnknown(name, failure: ErrorDescription.describe(error))
      return .unknown
    }
    let outcome = CreateOutcome.unanswered(usersAfter: users, username: name, knownBefore: unanswered[key] ?? [])
    switch outcome {
    case .lost(let user): lost(user, key: key)
    case .taken: rejectTaken(name)
    default: reject(name, LocalizedText("users.notAddedBody"))
    }
    queries.invalidate(Self.queryKey)
    return outcome
  }

  private func succeeded(_ result: Components.Schemas.CreatedUser, key: String) async {
    unanswered[key] = nil
    let account = AccountPassword(userId: result.user.id, username: result.user.username, password: result.initialPassword)
    replace(key, with: .created(account))
    clearField(key)
    queries.invalidate(Self.queryKey)
    // The server is reachable again: settle what was left unknown, so nothing stale lingers.
    for case .unknown(let other, _) in notices { await check(unknown: other) }
    announce(LocalizedText("users.initialTitle"), LocalizedText("users.initialBody", ["username": account.username]))
  }

  private func lost(_ user: User, key: String) {
    unanswered[key] = nil
    replace(key, with: .lost(user))
    clearField(key)
    announce(LocalizedText("users.createdUnknownTitle", ["username": user.username]), LocalizedText("users.createdUnknownBody"))
    queries.invalidate(Self.queryKey)
  }

  /// A definite "this name belongs to someone else": nothing of ours is outstanding under it.
  private func rejectTaken(_ name: String) {
    unanswered[Username.key(name)] = nil
    reject(name, ErrorDescription.describe(LocalizedFailure(.codeUsernameTaken)))
  }

  private func reject(_ name: String, _ reason: LocalizedText) {
    let key = Username.key(name)
    if case .unknown = notice(key) { remove(key) }
    notAdded = AccountNotAdded(username: name, reason: reason)
    announce(LocalizedText("users.notAddedTitle", ["username": name]), reason)
  }

  private func stillUnknown(_ name: String, failure: LocalizedText?) {
    replace(Username.key(name), with: .unknown(username: name, failure: failure))
    announce(LocalizedText("users.unknownTitle", ["username": name]), failure ?? LocalizedText("users.unknownBody"))
  }

  private func list() async throws -> [User] { try await Self.list(requireAPI()) }

  private func requireAPI() throws -> APIClient {
    guard let api else { throw LocalizedFailure(.noServer) }
    return api
  }

  private func notice(_ key: String) -> AccountNotice? { notices.first { $0.id == key } }

  private func remove(_ key: String) { notices.removeAll { $0.id == key } }

  /// Updates the notice of this name in place, or puts a new one first.
  private func replace(_ key: String, with next: AccountNotice) {
    if let index = notices.firstIndex(where: { $0.id == key }) {
      notices[index] = next
    } else {
      notices.insert(next, at: 0)
    }
  }

  /// Empties the field, unless the user has typed another name meanwhile.
  private func clearField(_ key: String) {
    if Username.key(username) == key { username = "" }
  }

  private func announce(_ title: LocalizedText, _ message: LocalizedText) {
    announcement = AccountAnnouncement(id: (announcement?.id ?? 0) + 1, title: title, message: message)
  }
}
