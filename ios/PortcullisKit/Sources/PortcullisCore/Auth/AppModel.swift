import Dependencies
import Foundation
import Observation

/// The saved destination. Devices set up over BLE, an invite or OPAQUE carry their ID, and every
/// request then goes through that device's pinned trust; a manually entered address without an ID
/// uses the system trust store (a CA profile installed on the phone).
public struct DeviceRecord: Codable, Equatable, Sendable {
  public let deviceId: String?
  public let origin: String

  public init(deviceId: String?, origin: String) {
    self.deviceId = deviceId
    self.origin = origin
  }
}

/// App-wide state: the chosen device, its session and the preferences. Replacing the device
/// replaces the whole `SessionModel`, so no data of one server leaks into another's screens.
@MainActor
@Observable
public final class AppModel {
  public private(set) var record: DeviceRecord?
  public private(set) var session: SessionModel
  public let preferences = Preferences()
  /// An invite link that opened the app; the join screen takes it once. Memory only: it carries a token.
  public var pendingInvite: String?
  /// A tapped notification waiting for the signed-in screens.
  public var pendingNotification: NotificationTarget?

  @ObservationIgnored @Dependency(\.secureStorage) private var storage
  @ObservationIgnored @Dependency(\.systemExchange) private var systemExchange
  @ObservationIgnored private var foreground = true

  static let recordKey = "device-record"

  public init() {
    @Dependency(\.secureStorage) var storage
    let saved = storage.get(Self.recordKey)
      .flatMap { try? JSONDecoder().decode(DeviceRecord.self, from: Data($0.utf8)) }
      .flatMap { record in (try? ServerOrigin.parse(record.origin)).map { DeviceRecord(deviceId: record.deviceId, origin: $0.absoluteString) } }
    record = saved
    session = SessionModel(record: saved)
  }

  /// Makes a manually entered address the destination after checking that it answers; without a
  /// port the daemon's is tried first, then 443. Cancel the calling task to give up: a cancelled
  /// attempt throws and never switches servers, even when an answer still arrives.
  public func connect(address: String) async throws {
    // Verify before persisting, so a mistyped address cannot strand the next launch.
    let origin = try await ManualServer.firstAnswering(ManualServer.candidates(address), exchange: systemExchange)
    // Checked here on the main actor, so nothing can cancel between this and the switch.
    try Task.checkCancellation()
    use(DeviceRecord(deviceId: nil, origin: origin.absoluteString))
  }

  /// Makes a device paired over BLE, an invite or OPAQUE the destination.
  public func adopt(_ device: AdoptableDevice) throws {
    use(DeviceRecord(deviceId: device.deviceId, origin: try ServerOrigin.parse(device.origin).absoluteString))
  }

  private func use(_ next: DeviceRecord) {
    storage.set(Self.recordKey, String(decoding: (try? JSONEncoder().encode(next)) ?? Data(), as: UTF8.self))
    session.close()
    record = next
    session = SessionModel(record: next)
    session.setForeground(foreground)
  }

  public func setForeground(_ value: Bool) {
    foreground = value
    session.setForeground(value)
  }
}

/// One server session: its API client, query cache, live status socket and signed-in user.
@MainActor
@Observable
public final class SessionModel {
  public let api: APIClient?
  public let queries: QueryClient
  public let live: LiveStatusController?
  public private(set) var session: Session?
  public private(set) var restoring: Bool
  public private(set) var restoreError: Error?

  @ObservationIgnored @Dependency(\.device) private var device
  @ObservationIgnored @Dependency(\.push) private var push
  @ObservationIgnored private var restoreTask: Task<Void, Never>?
  /// One per session: automatic registration, the Settings switch and sign-out take turns.
  private let notifications = NotificationRegistration()
  /// Asks `keepPushRegistered` to register again; only the newest request waits while one runs.
  @ObservationIgnored private var pushRequests: AsyncStream<Data?>.Continuation?
  @ObservationIgnored private var foreground = true
  @ObservationIgnored private var signingOut = false
  @ObservationIgnored private var closed = false

  init(record: DeviceRecord?) {
    @Dependency(\.device) var device
    @Dependency(\.systemExchange) var systemExchange
    let api = record.flatMap { record -> APIClient? in
      guard let origin = try? ServerOrigin.parse(record.origin) else { return nil }
      let exchange: HTTPExchange = record.deviceId.map { PinnedExchange(deviceId: $0, device: device) } ?? systemExchange
      return APIClient(origin: origin, deviceId: record.deviceId, exchange: exchange)
    }
    self.api = api
    let queries = QueryClient()
    self.queries = queries
    live = api.map { LiveStatusController(api: $0, queries: queries, open: LiveSocket.opener(device: device)) }
    restoring = api != nil
    // Any 401 outside /auth/* ends the local session the same way, wherever it came from.
    api?.onUnauthorized { [weak self] in
      Task { @MainActor in self?.dropRevokedSession() }
    }
    live?.activate()
    if api != nil { restoreTask = Task { await self.restore() } }
  }

  func close() {
    closed = true
    pushRequests?.finish()
    restoreTask?.cancel()
    live?.dispose()
    api?.onUnauthorized(nil)
    queries.clear()
  }

  func setForeground(_ value: Bool) {
    // Only a return from the background: `inactive` blips never left the foreground.
    if value, !foreground { pushRequests?.yield(nil) }
    foreground = value
    queries.setForeground(value)
    live?.setForeground(value)
  }

  private func restore() async {
    guard let api else { return }
    defer { restoring = false }
    do {
      session = try await api.call { try await $0.getAuthInfo().ok.body.json }.currentSession
    } catch let error as ApiError where error.status == 401 {
    } catch {
      restoreError = error
    }
  }

  private func dropRevokedSession() {
    session = nil
    // Drop all user-specific cached data when server access is revoked.
    queries.clear()
  }

  /// Re-reads the session after sign-in, a password change or adopting a device.
  public func refreshSession() async throws {
    guard let api else { return }
    let info = try await api.call { try await $0.getAuthInfo().ok.body.json }
    queries.clear()
    session = info.currentSession
    restoreError = nil
  }

  public func login(username: String, password: String) async throws {
    guard let api else { throw LocalizedFailure(.noServer) }
    _ = try await api.call {
      try await $0.login(headers: .init(xPortcullisClient: clientHeader), body: .json(.init(username: username, password: password))).ok
    }
    try await refreshSession()
  }

  /// Drops the local session after the server already revoked it (e.g. self-deletion), or when
  /// the user chose to sign out on this phone only.
  public func endLocalSession() async {
    guard let api else { return }
    if let deviceId = api.deviceId {
      try? device.clearCookies(deviceId)
    } else {
      SystemExchange.clearSessionCookie(origin: api.origin)
    }
    queries.clear()
    session = nil
  }

  /// A network failure or 5xx keeps the session visible so sign-out can be retried, or ended on
  /// this phone only; a 401 means the server already ended it.
  public func logout() async throws {
    guard let api else { return }
    // An automatic registration must not undo the removal while the session still exists.
    signingOut = true
    defer { signingOut = false }
    let registration = notifications
    try await SignOut.perform(
      mustChangePassword: session?.mustChangePassword == true,
      unregister: { try await registration.unregister(api) },
      markUnregisterPending: { registration.markUnregisterPending(api) },
      logout: { _ = try await api.call { try await $0.logout(headers: .init(xPortcullisClient: clientHeader)).noContent } },
      endLocalSession: { await self.endLocalSession() }
    )
  }

  /// The Settings switch: the only place that prompts for permission or turns alerts off.
  public func setPushAlerts(_ enabled: Bool) async throws {
    let api = try requireAPI()
    if enabled {
      try await notifications.register(api)
    } else {
      try await notifications.unregister(api, forget: true)
    }
  }

  /// Keeps the server's APNs registration current while the user has alerts enabled: now (after
  /// sign-in), on every return from the background and whenever iOS rotates the token, one at a
  /// time. Never prompts. Runs until cancelled or until another server replaces this session.
  public func keepPushRegistered() async {
    guard !closed, let api, let session, !session.mustChangePassword else { return }
    let (requests, request) = AsyncStream.makeStream(of: Data?.self, bufferingPolicy: .bufferingNewest(1))
    pushRequests = request
    request.yield(nil)
    // Subscribed before the first registration, so a rotation during it is not missed.
    let tokens = push.tokenUpdates()
    let rotations = Task { for await token in tokens { request.yield(token) } }
    defer { rotations.cancel() }
    for await token in requests {
      await notifications.refresh(api, token: token) { [weak self] in await self?.wantsPushRegistration == true }
      if closed || Task.isCancelled { break }
      // Permission may have changed in iOS Settings meanwhile.
      queries.invalidate(QueryKey("notifications"))
    }
  }

  private var wantsPushRegistration: Bool {
    !closed && !signingOut && session?.mustChangePassword == false
  }
}

extension SessionModel {
  /// A query against this session's server; fails with `noServer` when none is configured.
  public func query<T: Sendable>(
    _ key: QueryKey,
    enabled: Bool = true,
    refetchInterval: @escaping (T?) -> Duration? = { _ in nil },
    _ fetch: @escaping @Sendable (APIClient) async throws -> T
  ) -> Query<T> {
    let api = api
    return Query(queries, key: key, enabled: enabled && api != nil, refetchInterval: refetchInterval) {
      guard let api else { throw LocalizedFailure(.noServer) }
      return try await fetch(api)
    }
  }

  /// The current status, polled over HTTP as a fallback to the live socket (5 s), and every 30 s
  /// while the socket delivers to notice a revoked session.
  public func statusQuery() -> Query<Status> {
    query(QueryKey("status"), refetchInterval: { [weak live] _ in live?.isLive == true ? .seconds(30) : .seconds(5) }) { api in
      try await api.call { try await $0.getStatus().ok.body.json }
    }
  }

  public func requireAPI() throws -> APIClient {
    guard let api else { throw LocalizedFailure(.noServer) }
    return api
  }
}
