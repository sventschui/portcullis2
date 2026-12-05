import Dependencies
import Foundation
import Observation

/// One cached server value as a screen sees it. Start it with `.task { await query.run() }`:
/// while running it fetches when stale, polls at `refetchInterval` in the foreground, refetches
/// on invalidation and when the app returns to the foreground. Leaving the screen cancels it.
/// `cancel()` gives up on a request; none of the above then fetches again until `refetch()`.
@MainActor
@Observable
public final class Query<Value: Sendable>: QueryObserver {
  public private(set) var data: Value?
  /// The last failure; kept next to stale `data` like TanStack Query does.
  public private(set) var error: Error?
  public private(set) var isFetching = false
  /// The user gave up with `cancel()` and has not asked again.
  public private(set) var isStopped = false

  /// Nothing loaded yet and no failure either.
  public var isPending: Bool { data == nil && error == nil }
  public var isError: Bool { error != nil }

  public private(set) var key: QueryKey
  @ObservationIgnored private var fetcher: @Sendable () async throws -> Value
  @ObservationIgnored public var refetchInterval: (Value?) -> Duration?
  @ObservationIgnored public var enabled: Bool

  @ObservationIgnored private let client: QueryClient
  @ObservationIgnored @Dependency(\.continuousClock) private var clock
  @ObservationIgnored private var sleeper: Task<Void, Never>?
  @ObservationIgnored private var wakeReason: WakeReason?
  @ObservationIgnored private var running = false
  /// Bumped by `cancel()`; a fetch started before it no longer owns `isFetching`.
  @ObservationIgnored private var cancellations = 0

  enum WakeReason { case invalidated, foreground, keyChanged }

  public init(
    _ client: QueryClient,
    key: QueryKey,
    enabled: Bool = true,
    refetchInterval: @escaping (Value?) -> Duration? = { _ in nil },
    fetch: @escaping @Sendable () async throws -> Value
  ) {
    self.client = client
    self.key = key
    self.enabled = enabled
    self.refetchInterval = refetchInterval
    self.fetcher = fetch
    data = client.data(key)
  }

  /// Switches to another key (e.g. a new filter), showing its cached value if any.
  public func setKey(_ key: QueryKey, fetch: @escaping @Sendable () async throws -> Value) {
    guard key != self.key else { return }
    self.key = key
    fetcher = fetch
    data = client.data(key)
    error = nil
    isStopped = false
    wake(.keyChanged)
  }

  public func run() async {
    guard !running else { return }
    running = true
    client.attach(self)
    defer {
      client.detach(self)
      running = false
    }
    data = client.data(key) ?? data
    // The first fetch below already uses the current key; a wake-up from before `run` is moot.
    wakeReason = nil
    if enabled, !isStopped, client.isStale(key) || data == nil { await fetch() }
    while !Task.isCancelled {
      // A wake-up that arrived while fetching (invalidation, key change) is handled right away;
      // it cancelled the previous, already finished nap and would otherwise wait for this one.
      if wakeReason == nil {
        let interval = refetchInterval(data)
        let nap = Task { [clock] in _ = try? await clock.sleep(for: interval ?? .seconds(86_400)) }
        sleeper = nap
        await withTaskCancellationHandler { await nap.value } onCancel: { nap.cancel() }
        if Task.isCancelled { break }
      }
      let reason = wakeReason
      wakeReason = nil
      guard enabled, !isStopped else { continue }
      switch reason {
      case .invalidated, .keyChanged:
        await fetch()
      case .foreground:
        if client.isStale(key) { await fetch() }
      case nil:
        // The interval elapsed; background polling stays off like TanStack's default.
        if client.isForeground { await fetch() }
      }
    }
  }

  /// Fetches now, sharing an in-flight request for the same key. Ends a `cancel()`.
  public func refetch() async {
    isStopped = false
    await fetch()
  }

  /// Stops the request in flight for this key, its automatic retry included, and holds the query:
  /// running it, polling, invalidation and returning to the foreground do not fetch until
  /// `refetch()` (or another key). `data` and `error` stay as they were.
  public func cancel() {
    isStopped = true
    cancellations += 1
    isFetching = false
    client.cancel(key)
  }

  private func fetch() async {
    let key = key
    let fetcher = fetcher
    let started = cancellations
    isFetching = true
    // A cancelled request may end late, when a newer one is already fetching.
    defer { if started == cancellations { isFetching = false } }
    do {
      let value: Value = try await client.fetch(key) {
        do {
          return try await fetcher()
        } catch where shouldRetry(error) {
          try await Task.sleep(for: .seconds(1))
          return try await fetcher()
        }
      }
      guard key == self.key else { return }
      data = value
      error = nil
    } catch is CancellationError {
    } catch {
      guard key == self.key else { return }
      self.error = error
    }
  }

  private func wake(_ reason: WakeReason) {
    wakeReason = reason
    sleeper?.cancel()
  }

  func cacheChanged() {
    if let value: Value = client.data(key) {
      data = value
      error = nil
    }
  }

  func invalidated() { wake(.invalidated) }
  func foregrounded() { wake(.foreground) }

  func cleared() {
    data = nil
    error = nil
  }
}
