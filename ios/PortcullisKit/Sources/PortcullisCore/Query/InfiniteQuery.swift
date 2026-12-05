import Dependencies
import Foundation
import Observation

/// Cursor-paginated server data (visits, detection frames). Pages are cached under `key`; a
/// refetch reloads as many pages as were loaded, because cursors are bound to the filters.
@MainActor
@Observable
public final class InfiniteQuery<Page: Sendable>: QueryObserver {
  public private(set) var pages: [Page] = []
  public private(set) var error: Error?
  public private(set) var nextPageError: Error?
  public private(set) var isFetching = false
  public private(set) var isFetchingNextPage = false
  public private(set) var key: QueryKey

  public var isPending: Bool { pages.isEmpty && error == nil && !loaded }
  public var isSuccess: Bool { loaded }
  public var hasNextPage: Bool { pages.last.flatMap(nextCursor) != nil }

  @ObservationIgnored private var loaded = false
  @ObservationIgnored private var fetchPage: @Sendable (String?) async throws -> Page
  @ObservationIgnored private let nextCursor: (Page) -> String?
  @ObservationIgnored public var refetchInterval: Duration?
  @ObservationIgnored private let client: QueryClient
  @ObservationIgnored @Dependency(\.continuousClock) private var clock
  @ObservationIgnored private var sleeper: Task<Void, Never>?
  @ObservationIgnored private var forceFetch = false
  @ObservationIgnored private var running = false
  /// Bumped whenever `pages` is replaced wholesale (refetch, key change, clear), so a next page
  /// loaded from an older cursor is not appended to pages it does not belong to.
  @ObservationIgnored private var epoch = 0

  public init(
    _ client: QueryClient,
    key: QueryKey,
    refetchInterval: Duration? = nil,
    nextCursor: @escaping (Page) -> String?,
    fetchPage: @escaping @Sendable (String?) async throws -> Page
  ) {
    self.client = client
    self.key = key
    self.refetchInterval = refetchInterval
    self.nextCursor = nextCursor
    self.fetchPage = fetchPage
    adoptCache()
  }

  public func setKey(_ key: QueryKey, fetchPage: @escaping @Sendable (String?) async throws -> Page) {
    guard key != self.key else { return }
    self.key = key
    self.fetchPage = fetchPage
    epoch += 1
    pages = []
    loaded = false
    error = nil
    nextPageError = nil
    adoptCache()
    forceFetch = true
    sleeper?.cancel()
  }

  private func adoptCache() {
    if let cached: [Page] = client.data(key) {
      pages = cached
      loaded = true
    }
  }

  public func run() async {
    guard !running else { return }
    running = true
    client.attach(self)
    defer {
      client.detach(self)
      running = false
    }
    // The first refetch below already uses the current key; a request from before `run` is moot.
    forceFetch = false
    if client.isStale(key) || !loaded { await refetch() }
    while !Task.isCancelled {
      // A key change or invalidation that arrived while fetching is handled right away instead of
      // waiting for a full nap (24 h without a refetch interval).
      if !forceFetch {
        let nap = Task { [clock, refetchInterval] in _ = try? await clock.sleep(for: refetchInterval ?? .seconds(86_400)) }
        sleeper = nap
        await withTaskCancellationHandler { await nap.value } onCancel: { nap.cancel() }
        if Task.isCancelled { break }
      }
      let forced = forceFetch
      forceFetch = false
      if forced || (client.isForeground && client.isStale(key)) || refetchInterval != nil && client.isForeground {
        await refetch()
      }
    }
  }

  /// Reloads the first page and as many more as were loaded before.
  public func refetch() async {
    let key = key
    let generation = client.generation
    let wanted = max(1, pages.count)
    isFetching = true
    defer { isFetching = false }
    do {
      var fresh: [Page] = []
      var cursor: String?
      repeat {
        let page = try await load(cursor)
        fresh.append(page)
        cursor = nextCursor(page)
      } while fresh.count < wanted && cursor != nil
      // A key change or a cleared cache (revoked session) while loading discards the result.
      guard key == self.key, generation == client.generation else { return }
      epoch += 1
      pages = fresh
      loaded = true
      error = nil
      client.setData(key, fresh)
    } catch is CancellationError {
    } catch {
      guard key == self.key, generation == client.generation else { return }
      self.error = error
    }
  }

  /// Loads the page after the last one. Skipped while a refetch replaces the pages.
  public func fetchNextPage() async {
    guard let cursor = pages.last.flatMap(nextCursor), !isFetchingNextPage, !isFetching else { return }
    let key = key
    let started = epoch
    isFetchingNextPage = true
    nextPageError = nil
    defer { isFetchingNextPage = false }
    do {
      let page = try await load(cursor)
      guard key == self.key, epoch == started else { return }
      pages.append(page)
      client.setData(key, pages)
    } catch is CancellationError {
    } catch {
      guard key == self.key, epoch == started else { return }
      nextPageError = error
    }
  }

  private func load(_ cursor: String?) async throws -> Page {
    do {
      return try await fetchPage(cursor)
    } catch where shouldRetry(error) {
      try await Task.sleep(for: .seconds(1))
      return try await fetchPage(cursor)
    }
  }

  func cacheChanged() {
    if let cached: [Page] = client.data(key) { pages = cached }
  }

  func invalidated() {
    forceFetch = true
    sleeper?.cancel()
  }

  func foregrounded() { sleeper?.cancel() }

  func cleared() {
    epoch += 1
    pages = []
    loaded = false
    error = nil
  }
}

/// A user action against the server: pending state and the last failure.
@MainActor
@Observable
public final class Mutation<Input: Sendable, Output: Sendable> {
  public private(set) var isPending = false
  public private(set) var error: Error?
  public private(set) var variables: Input?

  @ObservationIgnored private let perform: (Input) async throws -> Output

  public init(_ perform: @escaping (Input) async throws -> Output) {
    self.perform = perform
  }

  /// Runs the action; returns nil (and keeps the error) when it fails.
  @discardableResult
  public func run(_ input: Input) async -> Output? {
    isPending = true
    error = nil
    variables = input
    defer { isPending = false }
    do {
      return try await perform(input)
    } catch {
      self.error = error
      return nil
    }
  }

  public func reset() {
    error = nil
    variables = nil
  }
}

extension Mutation where Input == Void {
  @discardableResult
  public func run() async -> Output? { await run(()) }
}
