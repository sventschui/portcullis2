import Dependencies
import Foundation

/// A cache key such as `["events", "list", "prey"]`; invalidation matches by prefix.
public struct QueryKey: Hashable, Sendable, CustomStringConvertible {
  public let parts: [String]

  public init(_ parts: String...) { self.parts = parts }
  public init(parts: [String]) { self.parts = parts }

  public func hasPrefix(_ prefix: QueryKey) -> Bool {
    parts.count >= prefix.parts.count && Array(parts.prefix(prefix.parts.count)) == prefix.parts
  }

  public var description: String { parts.joined(separator: "/") }
}

@MainActor
protocol QueryObserver: AnyObject {
  var key: QueryKey { get }
  /// Another observer (or `setData`) changed the cached value of this key.
  func cacheChanged()
  /// The key was invalidated: refetch now if running.
  func invalidated()
  /// The app returned to the foreground: refetch if stale.
  func foregrounded()
  /// The cache was cleared (sign-out, revoked session).
  func cleared()
}

/// The server-state cache shared by every screen of one session: the small subset of TanStack
/// Query the app used (stale time, refetch on foreground, invalidation by key prefix, polling,
/// in-flight de-duplication, one retry for transient failures).
@MainActor
public final class QueryClient {
  struct Entry {
    var value: any Sendable
    var updatedAt: Date
    var invalidated = false
  }

  /// How long a fetched value counts as fresh (TanStack `staleTime`).
  public let staleTime: TimeInterval
  public private(set) var isForeground = true

  /// Bumped by `clear()`; a fetch that started before the clear must not write its result back.
  private(set) var generation = 0
  private var entries: [QueryKey: Entry] = [:]
  private var inFlight: [QueryKey: InFlight] = [:]
  private var observers: [ObjectIdentifier: WeakObserver] = [:]

  @Dependency(\.date) private var date

  public init(staleTime: TimeInterval = 10) {
    self.staleTime = staleTime
  }

  // MARK: Cache

  public func data<T>(_ key: QueryKey, as type: T.Type = T.self) -> T? {
    entries[key]?.value as? T
  }

  public func setData<T: Sendable>(_ key: QueryKey, _ value: T) {
    entries[key] = Entry(value: value, updatedAt: date.now)
    each(matching: key, exact: true) { $0.cacheChanged() }
  }

  func isStale(_ key: QueryKey) -> Bool {
    guard let entry = entries[key] else { return true }
    return entry.invalidated || date.now.timeIntervalSince(entry.updatedAt) >= staleTime
  }

  func updatedAt(_ key: QueryKey) -> Date? { entries[key]?.updatedAt }

  /// Marks every key under `prefix` stale and refetches the ones on screen.
  public func invalidate(_ prefix: QueryKey) {
    for key in entries.keys where key.hasPrefix(prefix) { entries[key]?.invalidated = true }
    each(matching: prefix, exact: false) { $0.invalidated() }
  }

  public func remove(_ prefix: QueryKey) {
    for key in entries.keys where key.hasPrefix(prefix) { entries[key] = nil }
  }

  /// Drops all user-specific data, e.g. when server access is revoked.
  public func clear() {
    generation += 1
    entries = [:]
    inFlight.values.forEach { $0.task.cancel() }
    inFlight = [:]
    observers.values.compactMap(\.observer).forEach { $0.cleared() }
  }

  // MARK: Lifecycle

  public func setForeground(_ value: Bool) {
    guard value != isForeground else { return }
    isForeground = value
    if value { observers.values.compactMap(\.observer).forEach { $0.foregrounded() } }
  }

  func attach(_ observer: QueryObserver) {
    observers[ObjectIdentifier(observer)] = WeakObserver(observer: observer)
  }

  func detach(_ observer: QueryObserver) {
    observers[ObjectIdentifier(observer)] = nil
  }

  private func each(matching key: QueryKey, exact: Bool, _ body: (QueryObserver) -> Void) {
    for observer in observers.values.compactMap(\.observer) where exact ? observer.key == key : observer.key.hasPrefix(key) {
      body(observer)
    }
  }

  /// Runs `fetcher` once per key at a time; concurrent callers share the result.
  /// A result that arrives after `clear()` (e.g. the request ignored cancellation) is dropped with
  /// a `CancellationError`, so a revoked user's data never returns to the cache or the screen.
  func fetch<T: Sendable>(_ key: QueryKey, _ fetcher: @escaping @Sendable () async throws -> T) async throws -> T {
    let started = generation
    if let running = inFlight[key], let value = try await running.value() as? T {
      guard generation == started else { throw CancellationError() }
      return value
    }
    let request = InFlight(Task<any Sendable, Error> { try await fetcher() })
    inFlight[key] = request
    defer { if inFlight[key] === request { inFlight[key] = nil } }
    guard let value = try await request.value() as? T else { throw UnexpectedResponse() }
    guard generation == started else { throw CancellationError() }
    setData(key, value)
    return value
  }

  /// Gives up on the request in flight for `key`, for everyone sharing it: the fetcher is
  /// cancelled (a pending retry included), and whatever it still returns or throws counts as a
  /// cancellation, so it reaches neither the cache nor a screen.
  func cancel(_ key: QueryKey) {
    inFlight.removeValue(forKey: key)?.cancel()
  }
}

/// One request in flight, shared by everyone who asks for its key meanwhile.
@MainActor
private final class InFlight {
  let task: Task<any Sendable, Error>
  private var cancelled = false

  init(_ task: Task<any Sendable, Error>) { self.task = task }

  func cancel() {
    cancelled = true
    task.cancel()
  }

  /// The outcome of the task; a `CancellationError` after `cancel()`, however the task ended.
  func value() async throws -> any Sendable {
    let result = await task.result
    if cancelled { throw CancellationError() }
    return try result.get()
  }
}

private struct WeakObserver {
  weak var observer: QueryObserver?
}

/// Whether a failure is worth one automatic retry: not a definite 4xx answer, not a cancellation.
func shouldRetry(_ error: Error) -> Bool {
  if error is CancellationError { return false }
  if let error = error as? ApiError { return error.status >= 500 }
  if error is UnexpectedResponse || error is LocalizedFailure { return false }
  return true
}
