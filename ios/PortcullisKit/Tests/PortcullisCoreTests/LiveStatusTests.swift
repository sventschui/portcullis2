import Clocks
import ConcurrencyExtras
import Dependencies
import Foundation
import PortcullisDevice
import Testing

@testable import PortcullisCore

@MainActor
private final class FakeSockets {
  struct Entry {
    let sink: AsyncStream<WebSocketEvent>.Continuation
    let closed: LockedValue<Bool>
  }

  var opened: [Entry] = []
  var latest: Entry { opened[opened.count - 1] }
  var openCount: Int { opened.filter { !$0.closed.value }.count }

  var opener: LiveSocketOpener {
    { [unowned self] _ in
      let (stream, sink) = AsyncStream<WebSocketEvent>.makeStream()
      let closed = LockedValue(false)
      opened.append(Entry(sink: sink, closed: closed))
      return LiveSocket(events: stream, close: { closed.value = true })
    }
  }

  func send(_ event: WebSocketEvent) async {
    latest.sink.yield(event)
    await Task.megaYield()
  }
}

private func statusJSON(_ overrides: [String: Any] = [:]) -> String {
  String(decoding: try! JSONSerialization.data(withJSONObject: Fixtures.status(overrides)), as: UTF8.self)
}

@MainActor
// swiftlint:disable:next large_tuple
private func setup() -> (FakeSockets, QueryClient, LiveStatusController, TestClock<Duration>) {
  let sockets = FakeSockets()
  let clock = TestClock()
  let (queries, controller) = withDependencies {
    $0.continuousClock = clock
    $0.date = .constant(Date(timeIntervalSince1970: 1))
  } operation: {
    let queries = QueryClient()
    return (queries, LiveStatusController(api: FakeExchange().client(), queries: queries, open: sockets.opener))
  }
  controller.activate()
  return (sockets, queries, controller, clock)
}

@MainActor
@Suite("Live status controller", .serialized)
struct LiveStatusTests {
  @Test func opensOneSocketForAnyNumberOfHoldersAndClosesWithTheLast() {
    let (sockets, _, controller, _) = setup()
    #expect(sockets.opened.isEmpty)
    let first = controller.acquire()
    let second = controller.acquire()
    #expect(sockets.opened.count == 1)
    first()
    #expect(sockets.openCount == 1)
    second()
    #expect(sockets.openCount == 0)
  }

  @Test func publishesSnapshotsToTheStatusQueryAndReportsLive() async {
    await withMainSerialExecutor {
      let (sockets, queries, controller, _) = setup()
      _ = controller.acquire()
      #expect(!controller.isLive)
      await sockets.send(.open)
      await sockets.send(.message(statusJSON()))
      #expect(controller.isLive)
      #expect(queries.data(QueryKey("status"), as: Status.self)?.controlRevision == 42)
    }
  }

  @Test func treatsAnInvalidSnapshotAsNotLive() async {
    await withMainSerialExecutor {
      let (sockets, _, controller, _) = setup()
      _ = controller.acquire()
      await sockets.send(.message(statusJSON()))
      #expect(controller.isLive)
      await sockets.send(.message(#"{"nonsense":true}"#))
      #expect(!controller.isLive)
    }
  }

  @Test func reconnectsWithExponentialBackoffAndResetsAfterDataArrives() async {
    await withMainSerialExecutor {
      let (sockets, _, controller, clock) = setup()
      _ = controller.acquire()
      await sockets.send(.close)
      await clock.advance(by: .milliseconds(999))
      #expect(sockets.opened.count == 1)
      await clock.advance(by: .milliseconds(1))
      #expect(sockets.opened.count == 2)
      await sockets.send(.close)
      await clock.advance(by: .milliseconds(1999))
      #expect(sockets.opened.count == 2)
      await clock.advance(by: .milliseconds(1))
      #expect(sockets.opened.count == 3)
      await sockets.send(.message(statusJSON()))
      await sockets.send(.close)
      await clock.advance(by: .seconds(1))
      #expect(sockets.opened.count == 4)
    }
  }

  @Test func dropsAConnectionThatGoesSilentAndReconnects() async {
    await withMainSerialExecutor {
      let (sockets, _, controller, clock) = setup()
      _ = controller.acquire()
      await sockets.send(.open)
      await sockets.send(.message(statusJSON()))
      await clock.advance(by: LiveStatusController.staleAfter)
      #expect(!controller.isLive)
      #expect(sockets.opened[0].closed.value)
      await clock.advance(by: .seconds(1))
      #expect(sockets.opened.count == 2)
    }
  }

  @Test func closesInTheBackgroundAndReconnectsOnReturn() async {
    await withMainSerialExecutor {
      let (sockets, _, controller, clock) = setup()
      _ = controller.acquire()
      controller.setForeground(false)
      #expect(sockets.openCount == 0)
      #expect(!controller.isLive)
      await clock.advance(by: .seconds(60))
      #expect(sockets.opened.count == 1)
      controller.setForeground(true)
      #expect(sockets.opened.count == 2)
      #expect(sockets.openCount == 1)
    }
  }

  @Test func stopsEverythingOnDisposeAndCanBeActivatedAgain() async {
    await withMainSerialExecutor {
      let (sockets, _, controller, clock) = setup()
      _ = controller.acquire()
      controller.dispose()
      #expect(sockets.openCount == 0)
      sockets.opened[0].sink.yield(.close)
      await Task.megaYield()
      await clock.advance(by: .seconds(60))
      #expect(sockets.opened.count == 1)
      controller.activate()
      #expect(sockets.openCount == 1)
    }
  }

  @Test func refreshesTheEventListsWhenAVisitStartsOrEnds() async {
    await withMainSerialExecutor {
      let (sockets, queries, controller, _) = setup()
      queries.setData(QueryKey("events", "latest"), 1)
      _ = controller.acquire()
      await sockets.send(.message(statusJSON()))
      #expect(!queries.isStale(QueryKey("events", "latest")))
      await sockets.send(.message(statusJSON(["activeEventId": "e1"])))
      #expect(queries.isStale(QueryKey("events", "latest")))
      queries.setData(QueryKey("events", "latest"), 2)
      await sockets.send(.message(statusJSON()))
      #expect(queries.isStale(QueryKey("events", "latest")))
    }
  }
}

@MainActor
@Suite("Query cache", .serialized)
struct QueryTests {
  @Test func sharesDataByKeyAndRefetchesOnInvalidation() async {
    await withMainSerialExecutor {
      let clock = TestClock()
      let calls = LockedValue(0)
      let (queries, query) = withDependencies {
        $0.continuousClock = clock
        $0.date = .constant(Date(timeIntervalSince1970: 1))
      } operation: {
        let queries = QueryClient()
        let query = Query<Int>(queries, key: QueryKey("status")) {
          calls.value += 1
          return calls.value
        }
        return (queries, query)
      }
      let running = Task { await query.run() }
      await Task.megaYield()
      #expect(query.data == 1)
      queries.invalidate(QueryKey("status"))
      await Task.megaYield()
      #expect(query.data == 2)
      queries.setData(QueryKey("status"), 10)
      #expect(query.data == 10)
      queries.clear()
      #expect(query.data == nil)
      running.cancel()
      await running.value
    }
  }

  @Test func pollsAtTheIntervalAndKeepsTheLastErrorNextToStaleData() async {
    await withMainSerialExecutor {
      let clock = TestClock()
      let calls = LockedValue(0)
      let query = withDependencies {
        $0.continuousClock = clock
        $0.date = .constant(Date(timeIntervalSince1970: 1))
      } operation: {
        Query<Int>(QueryClient(), key: QueryKey("status"), refetchInterval: { _ in .seconds(5) }) {
          calls.value += 1
          if calls.value == 2 { throw ApiError(status: 404) }
          return calls.value
        }
      }
      let running = Task { await query.run() }
      await Task.megaYield()
      #expect(query.data == 1)
      await clock.advance(by: .seconds(5))
      #expect(query.data == 1)
      #expect((query.error as? ApiError)?.status == 404)
      await clock.advance(by: .seconds(5))
      #expect(query.data == 3)
      #expect(query.error == nil)
      running.cancel()
      await running.value
    }
  }

  @Test func refetchesForAnInvalidationThatArrivesWhileFetching() async {
    await withMainSerialExecutor {
      let clock = TestClock()
      let calls = LockedValue(0)
      let (queries, query) = withDependencies {
        $0.continuousClock = clock
        $0.date = .constant(Date(timeIntervalSince1970: 1))
      } operation: {
        let queries = QueryClient()
        let query = Query<Int>(queries, key: QueryKey("status")) {
          calls.value += 1
          let call = calls.value
          if call == 1 { try await clock.sleep(for: .seconds(1)) }
          return call
        }
        return (queries, query)
      }
      let running = Task { await query.run() }
      await Task.megaYield()
      queries.invalidate(QueryKey("status"))
      await clock.advance(by: .seconds(1))
      await Task.megaYield()
      #expect(query.data == 2)
      running.cancel()
      await running.value
    }
  }

  @Test func dropsAResultThatArrivesAfterTheCacheWasCleared() async {
    await withMainSerialExecutor {
      let clock = TestClock()
      let (queries, query) = withDependencies {
        $0.continuousClock = clock
        $0.date = .constant(Date(timeIntervalSince1970: 1))
      } operation: {
        let queries = QueryClient()
        // Ignores cancellation, like a request that already has its answer.
        let query = Query<Int>(queries, key: QueryKey("events")) {
          try? await clock.sleep(for: .seconds(1))
          return 1
        }
        return (queries, query)
      }
      let running = Task { await query.run() }
      await Task.megaYield()
      queries.clear()
      await clock.advance(by: .seconds(1))
      await Task.megaYield()
      #expect(query.data == nil)
      #expect(queries.data(QueryKey("events"), as: Int.self) == nil)
      running.cancel()
      await running.value
    }
  }

  @Test func loadsTheNewKeyWhenTheKeyChangesDuringTheFirstLoad() async {
    await withMainSerialExecutor {
      let clock = TestClock()
      let query = withDependencies {
        $0.continuousClock = clock
        $0.date = .constant(Date(timeIntervalSince1970: 1))
      } operation: {
        InfiniteQuery<String>(QueryClient(), key: QueryKey("events", "all"), nextCursor: { _ in nil }) { _ in
          try await clock.sleep(for: .seconds(1))
          return "all"
        }
      }
      let running = Task { await query.run() }
      await Task.megaYield()
      query.setKey(QueryKey("events", "prey")) { _ in "prey" }
      await clock.advance(by: .seconds(1))
      await Task.megaYield()
      #expect(query.pages == ["prey"])
      #expect(query.isSuccess)
      running.cancel()
      await running.value
    }
  }
}
