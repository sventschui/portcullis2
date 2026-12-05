import Clocks
import ConcurrencyExtras
import Dependencies
import Foundation
import PortcullisDevice
import Testing

@testable import PortcullisCore

private let key = QueryKey("auth-info")

/// Requests the test answers by hand. Like a transport that cannot be interrupted they stay open
/// after a cancellation, so they can answer late; `cancelled` records which ones were told to stop.
@MainActor
private final class Requests {
  private(set) var count = 0
  private(set) var cancelled: Set<Int> = []
  private var open: [Int: CheckedContinuation<Int, Error>] = [:]

  nonisolated var fetch: @Sendable () async throws -> Int {
    { try await self.send() }
  }

  private func send() async throws -> Int {
    count += 1
    let number = count
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { open[number] = $0 }
    } onCancel: {
      Task { @MainActor in self.cancelled.insert(number) }
    }
  }

  func answer(_ number: Int, _ result: Result<Int, Error>) async {
    open.removeValue(forKey: number)?.resume(with: result)
    await Task.megaYield()
  }
}

@MainActor
private func makeQuery(
  refetchInterval: Duration? = nil,
  fetch: @escaping @Sendable () async throws -> Int
) -> (QueryClient, Query<Int>, TestClock<Duration>) {
  let clock = TestClock()
  let (client, query) = withDependencies {
    $0.continuousClock = clock
    $0.date = .constant(Date(timeIntervalSince1970: 1))
  } operation: {
    let client = QueryClient()
    return (client, Query(client, key: key, refetchInterval: { _ in refetchInterval }, fetch: fetch))
  }
  return (client, query, clock)
}

/// Starts `operation` and lets it get as far as it can.
@MainActor
private func start(_ operation: @escaping @MainActor () async -> Void) async -> Task<Void, Never> {
  let task = Task { await operation() }
  await Task.megaYield()
  return task
}

@MainActor
@Suite("Cancelling a query", .serialized)
struct QueryCancelTests {
  @Test func stopsTheRequestInFlight() async {
    await withMainSerialExecutor {
      let stopped = LockedValue(false)
      let (_, query, _) = makeQuery {
        do {
          try await Task.sleep(for: .seconds(3600))
        } catch {
          stopped.value = true
          throw error
        }
        return 1
      }
      let fetch = await start { await query.refetch() }
      #expect(query.isFetching)
      query.cancel()
      #expect(query.isStopped)
      #expect(!query.isFetching)
      await fetch.value
      #expect(stopped.value)
      #expect(query.data == nil)
      #expect(query.error == nil)
    }
  }

  @Test func dropsAnAnswerThatArrivesAfterCancelling() async {
    await withMainSerialExecutor {
      let requests = Requests()
      let (client, query, _) = makeQuery(fetch: requests.fetch)
      let fetch = await start { await query.refetch() }
      query.cancel()
      await Task.megaYield()
      #expect(requests.cancelled == [1])
      await requests.answer(1, .success(1))
      await fetch.value
      #expect(query.isStopped)
      #expect(query.data == nil)
      #expect(client.data(key, as: Int.self) == nil)
    }
  }

  // A cancelled pinned request reports a TLS failure rather than a cancellation.
  @Test func ignoresAFailureThatArrivesAfterCancelling() async {
    await withMainSerialExecutor {
      let requests = Requests()
      let (_, query, _) = makeQuery(fetch: requests.fetch)
      let fetch = await start { await query.refetch() }
      query.cancel()
      await requests.answer(1, .failure(DeviceFailure(code: "TLS_UNTRUSTED")))
      await fetch.value
      #expect(query.error == nil)
      #expect(requests.count == 1)
    }
  }

  @Test func stopsThePendingAutomaticRetry() async {
    await withMainSerialExecutor {
      let requests = Requests()
      let (_, query, _) = makeQuery(fetch: requests.fetch)
      let fetch = await start { await query.refetch() }
      // A transient failure: the one retry is now waiting.
      await requests.answer(1, .failure(ApiError(status: 503)))
      #expect(query.isFetching)
      query.cancel()
      await fetch.value
      #expect(requests.count == 1)
      #expect(query.error == nil)
    }
  }

  @Test func doesNotRetryAFailureThatArrivesAfterCancelling() async {
    await withMainSerialExecutor {
      let requests = Requests()
      let (_, query, _) = makeQuery(fetch: requests.fetch)
      let fetch = await start { await query.refetch() }
      query.cancel()
      await requests.answer(1, .failure(ApiError(status: 503)))
      await fetch.value
      #expect(requests.count == 1)
    }
  }

  @Test func staysStoppedUntilAskedAgain() async {
    await withMainSerialExecutor {
      let requests = Requests()
      let (client, query, clock) = makeQuery(refetchInterval: .seconds(5), fetch: requests.fetch)
      let running = await start { await query.run() }
      #expect(requests.count == 1)
      query.cancel()
      await requests.answer(1, .success(1))
      client.setForeground(false)
      client.setForeground(true)
      await Task.megaYield()
      client.invalidate(key)
      await Task.megaYield()
      await clock.advance(by: .seconds(60))
      #expect(requests.count == 1)
      #expect(query.isStopped)

      let again = await start { await query.refetch() }
      #expect(!query.isStopped)
      #expect(query.isFetching)
      await requests.answer(2, .success(2))
      await again.value
      #expect(query.data == 2)
      // Polling is back.
      await clock.advance(by: .seconds(5))
      #expect(requests.count == 3)
      running.cancel()
      await requests.answer(3, .success(3))
      await running.value
    }
  }

  @Test func staysStoppedWhenRunAgain() async {
    await withMainSerialExecutor {
      let requests = Requests()
      let (_, query, _) = makeQuery(fetch: requests.fetch)
      let first = await start { await query.run() }
      query.cancel()
      first.cancel()
      await requests.answer(1, .success(1))
      await first.value
      let second = await start { await query.run() }
      #expect(requests.count == 1)
      #expect(query.isStopped)
      second.cancel()
      await second.value
    }
  }

  @Test func leavesANewerRequestAloneWhenTheCancelledOneEnds() async {
    await withMainSerialExecutor {
      let requests = Requests()
      let (client, query, _) = makeQuery(fetch: requests.fetch)
      let first = await start { await query.refetch() }
      query.cancel()
      let second = await start { await query.refetch() }
      #expect(requests.count == 2)
      await requests.answer(1, .success(1))
      await first.value
      #expect(query.isFetching)
      #expect(query.data == nil)
      #expect(client.data(key, as: Int.self) == nil)
      await requests.answer(2, .success(2))
      await second.value
      #expect(!query.isFetching)
      #expect(query.data == 2)
      #expect(requests.cancelled == [1])
    }
  }

  @Test func endsTheRequestForEveryoneSharingIt() async {
    await withMainSerialExecutor {
      let requests = Requests()
      let (client, query, _) = makeQuery(fetch: requests.fetch)
      let other = Query(client, key: key, fetch: requests.fetch)
      let first = await start { await query.refetch() }
      let joined = await start { await other.refetch() }
      #expect(requests.count == 1)
      query.cancel()
      await requests.answer(1, .failure(URLError(.cancelled)))
      await first.value
      await joined.value
      #expect(other.data == nil)
      #expect(other.error == nil)
      #expect(!other.isFetching)
      #expect(!other.isStopped)
    }
  }

  @Test func anotherKeyEndsTheStop() async {
    await withMainSerialExecutor {
      let requests = Requests()
      let (_, query, _) = makeQuery(fetch: requests.fetch)
      query.cancel()
      let running = await start { await query.run() }
      #expect(requests.count == 0)
      query.setKey(QueryKey("other"), fetch: requests.fetch)
      await Task.megaYield()
      #expect(!query.isStopped)
      #expect(requests.count == 1)
      running.cancel()
      await requests.answer(1, .success(1))
      await running.value
    }
  }
}
