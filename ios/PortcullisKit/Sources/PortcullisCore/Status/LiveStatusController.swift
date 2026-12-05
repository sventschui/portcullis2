import Dependencies
import Foundation
import Observation
import PortcullisDevice

/// An open `/live` socket. `events` finishes after `.close`.
public struct LiveSocket: Sendable {
  public let events: AsyncStream<WebSocketEvent>
  public let close: @Sendable () -> Void

  public init(events: AsyncStream<WebSocketEvent>, close: @escaping @Sendable () -> Void) {
    self.events = events
    self.close = close
  }

  /// A socket that failed to open: it reports an error and closes.
  public static var failed: LiveSocket {
    LiveSocket(events: AsyncStream { $0.yield(.error); $0.yield(.close); $0.finish() }, close: {})
  }
}

public typealias LiveSocketOpener = @MainActor @Sendable (APIClient) -> LiveSocket

/// One `/live` socket for the whole app (one per server session), shared by every screen that
/// shows status. Once activated, it connects while at least one screen holds it and the app is in
/// the foreground, writes each snapshot into the `status` query, and publishes whether the socket
/// is delivering (`isLive`). HTTP polling in `StatusQuery` is the fallback.
@MainActor
@Observable
public final class LiveStatusController {
  public private(set) var isLive = false

  /// The server re-sends the status at least every 10 s (OpenAPI /live); silence for this long
  /// means the connection is dead.
  public static let staleAfter: Duration = .seconds(30)
  static let maxBackoff: Duration = .seconds(30)

  @ObservationIgnored private let api: APIClient
  @ObservationIgnored private let queries: QueryClient
  @ObservationIgnored private let open: LiveSocketOpener
  @ObservationIgnored @Dependency(\.continuousClock) private var clock
  @ObservationIgnored private var holders = 0
  @ObservationIgnored private var active = false
  @ObservationIgnored private var foreground = true
  @ObservationIgnored private var running = false
  @ObservationIgnored private var socket: LiveSocket?
  @ObservationIgnored private var reader: Task<Void, Never>?
  @ObservationIgnored private var retryTimer: Task<Void, Never>?
  @ObservationIgnored private var staleTimer: Task<Void, Never>?
  @ObservationIgnored private var attempt = 0
  /// The last snapshot's `activeEventId`; `.none` until the first snapshot.
  @ObservationIgnored private var lastEventId: String??

  public init(api: APIClient, queries: QueryClient, open: @escaping LiveSocketOpener) {
    self.api = api
    self.queries = queries
    self.open = open
  }

  /// Keeps the socket wanted while the calling task runs (`.task { await live.hold() }`).
  public func hold() async {
    let release = acquire()
    await withTaskCancellationHandler {
      while !Task.isCancelled { try? await Task.sleep(for: .seconds(86_400)) }
    } onCancel: {
      Task { @MainActor in release() }
    }
  }

  /// Registers a screen that shows status; call the returned closure when it goes away.
  public func acquire() -> @MainActor () -> Void {
    holders += 1
    sync()
    var released = false
    return { [weak self] in
      guard let self, !released else { return }
      released = true
      self.holders -= 1
      self.sync()
    }
  }

  /// Starts following the app's foreground state; the session owner calls this.
  public func activate() {
    active = true
    sync()
  }

  /// Closes the socket and stops; the session owner calls this when the session goes away.
  public func dispose() {
    active = false
    sync()
  }

  public func setForeground(_ value: Bool) {
    foreground = value
    sync()
  }

  private func sync() {
    let wanted = active && holders > 0 && foreground
    if wanted && !running {
      running = true
      attempt = 0
      connect()
    } else if !wanted && running {
      running = false
      retryTimer?.cancel()
      staleTimer?.cancel()
      reader?.cancel()
      socket?.close()
      socket = nil
      setLive(false)
    }
  }

  private func connect() {
    guard running else { return }
    let opened = open(api)
    socket = opened
    reader = Task { [weak self] in
      for await event in opened.events {
        guard let self, !Task.isCancelled else { return }
        switch event {
        case .open:
          self.watchFreshness()
        case .message(let text):
          self.receive(text)
        case .error:
          self.setLive(false)
        case .close:
          self.setLive(false)
          self.staleTimer?.cancel()
          self.scheduleReconnect()
          return
        }
      }
    }
  }

  private func receive(_ text: String) {
    guard
      let status = try? JSONDecoder().decode(Status.self, from: DisplayValues.sanitize(Data(text.utf8), path: "/live"))
    else {
      setLive(false)
      return
    }
    queries.setData(QueryKey("status"), status)
    setLive(true)
    attempt = 0
    watchFreshness()
    let eventId = status.activeEventId
    if lastEventId == nil || lastEventId! != eventId {
      // A visit started or ended; the very first snapshot without a visit changes nothing.
      if lastEventId != nil || eventId != nil { queries.invalidate(QueryKey("events")) }
      lastEventId = .some(eventId)
    }
  }

  private func watchFreshness() {
    staleTimer?.cancel()
    staleTimer = Task { [weak self, clock] in
      guard (try? await clock.sleep(for: Self.staleAfter)) != nil, let self, !Task.isCancelled else { return }
      self.setLive(false)
      self.reader?.cancel()
      self.socket?.close()
      self.scheduleReconnect()
    }
  }

  private func scheduleReconnect() {
    retryTimer?.cancel()
    guard running else { return }
    let delay = min(Self.maxBackoff, .seconds(1) * (1 << min(attempt, 5)))
    attempt += 1
    retryTimer = Task { [weak self, clock] in
      guard (try? await clock.sleep(for: delay)) != nil, let self, !Task.isCancelled else { return }
      self.connect()
    }
  }

  private func setLive(_ value: Bool) {
    guard value != isLive else { return }
    isLive = value
    // The socket dropped while still wanted: wake the status query so it fetches now and falls
    // back to the short polling interval instead of finishing a 30 s nap. A deliberate stop
    // (background, no holders, disposal) clears `running` first and needs no fetch.
    if !value, running { queries.invalidate(QueryKey("status")) }
  }
}

extension LiveSocket {
  /// The production opener: the device's pinned-trust WebSocket for paired devices, otherwise a
  /// URLSession WebSocket that shares Foundation's cookie store.
  public static func opener(device: DeviceClient) -> LiveSocketOpener {
    { api in
      guard let url = try? api.url("/live"), var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        return .failed
      }
      components.scheme = "wss"
      guard let wss = components.url else { return .failed }
      if let deviceId = api.deviceId {
        guard let socket = try? device.openWebSocket(deviceId, wss) else { return .failed }
        return LiveSocket(events: socket.events, close: { socket.close() })
      }
      return systemSocket(wss)
    }
  }

  static func systemSocket(_ url: URL) -> LiveSocket {
    var request = URLRequest(url: url)
    request.setValue(clientHeader, forHTTPHeaderField: "X-Portcullis-Client")
    let task = URLSession.shared.webSocketTask(with: request)
    let events = AsyncStream<WebSocketEvent> { continuation in
      task.resume()
      continuation.yield(.open)
      @Sendable func receive() {
        task.receive { result in
          switch result {
          case .success(.string(let text)):
            continuation.yield(.message(text))
            receive()
          case .success(.data(let data)):
            continuation.yield(.message(String(decoding: data, as: UTF8.self)))
            receive()
          case .success:
            receive()
          case .failure:
            continuation.yield(.error)
            continuation.yield(.close)
            continuation.finish()
          }
        }
      }
      receive()
      continuation.onTermination = { _ in task.cancel(with: .normalClosure, reason: nil) }
    }
    return LiveSocket(events: events, close: { task.cancel(with: .normalClosure, reason: nil) })
  }
}
