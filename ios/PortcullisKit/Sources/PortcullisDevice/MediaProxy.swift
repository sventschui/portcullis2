import Foundation
import Network

/// AVPlayer cannot use a custom trust anchor, so video goes through a loopback
/// proxy: `http://127.0.0.1:<random port>/<per-launch secret>/<device id>/api/v1/...`. It
/// forwards GET/HEAD only, only to API paths of a pinned device, and only through that device's
/// trusted session (which attaches the device's session cookie).
///
/// `@unchecked Sendable`: `listener`, `port` and `ready` are the only mutable state and are only
/// touched on the private serial `queue` (the listener and its connections run on it too).
/// `sessions` and `secret` are immutable after `init`.
final class MediaProxy: @unchecked Sendable {
  private let sessions: TrustedSessions
  private let secret: String
  private let queue = DispatchQueue(label: "portcullis.media-proxy")
  private var listener: NWListener?
  private var port: UInt16?
  private var ready: [CheckedContinuation<UInt16, Error>] = []

  init(sessions: TrustedSessions) {
    self.sessions = sessions
    var bytes = [UInt8](repeating: 0, count: 32)
    _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    secret = hex(bytes)
  }

  func url(deviceId: String, path: String) async throws -> String {
    guard path.hasPrefix("/api/v1/"), !path.contains(".."),
      deviceId.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil
    else { throw TrustedHTTPError.forbiddenURL }
    _ = try sessions.session(for: deviceId)
    let port = try await start()
    return "http://127.0.0.1:\(port)/\(secret)/\(deviceId)\(path)"
  }

  private func start() async throws -> UInt16 {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { [weak self] in
        guard let self else {
          continuation.resume(throwing: CancellationError())
          return
        }
        if let port = self.port {
          continuation.resume(returning: port)
          return
        }
        self.ready.append(continuation)
        guard self.listener == nil else { return }
        do {
          let parameters = NWParameters.tcp
          // Binding to the loopback interface is what keeps this local. `acceptLocalOnly` must stay
          // off: it rejects loopback peers on iOS, so every media request was reset.
          parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
          let listener = try NWListener(using: parameters)
          listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
          listener.stateUpdateHandler = { [weak self] state in self?.listenerChanged(state) }
          self.listener = listener
          listener.start(queue: self.queue)
        } catch {
          self.fail(error)
        }
      }
    }
  }

  private func listenerChanged(_ state: NWListener.State) {
    switch state {
    case .ready:
      guard let port = listener?.port?.rawValue else { return }
      self.port = port
      let waiting = ready
      ready = []
      waiting.forEach { $0.resume(returning: port) }
    case .failed(let error):
      fail(error)
    default:
      break
    }
  }

  private func fail(_ error: Error) {
    listener?.cancel()
    listener = nil
    port = nil
    let waiting = ready
    ready = []
    waiting.forEach { $0.resume(throwing: error) }
  }

  private func accept(_ connection: NWConnection) {
    connection.start(queue: queue)
    read(connection, buffer: Data())
  }

  private func read(_ connection: NWConnection, buffer: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, complete, error in
      guard let self else { return }
      var buffer = buffer
      if let data { buffer.append(data) }
      if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
        let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
        Task { await self.respond(connection, head: head) }
      } else if error != nil || complete || buffer.count > 16 * 1024 {
        connection.cancel()
      } else {
        self.read(connection, buffer: buffer)
      }
    }
  }

  private func respond(_ connection: NWConnection, head: String) async {
    let lines = head.components(separatedBy: "\r\n")
    let parts = lines.first?.split(separator: " ").map(String.init) ?? []
    guard parts.count == 3, parts[0] == "GET" || parts[0] == "HEAD" else {
      return send(connection, status: 405, headers: [:], body: Data())
    }
    let segments = parts[1].split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
    // "", secret, "<device>/api/v1/..."
    guard segments.count == 3, segments[0].isEmpty, constantTimeEqual(String(segments[1]), secret),
      let slash = segments[2].firstIndex(of: "/")
    else { return send(connection, status: 404, headers: [:], body: Data()) }
    let deviceId = String(segments[2][..<slash])
    let path = String(segments[2][slash...])
    guard path.hasPrefix("/api/v1/"), !path.contains(".."),
      let session = try? sessions.session(for: deviceId),
      let url = URL(string: "https://\(session.record.hostname):\(session.record.port)\(path)")
    else { return send(connection, status: 404, headers: [:], body: Data()) }
    var request = URLRequest(url: url)
    request.httpMethod = parts[0]
    for line in lines.dropFirst() {
      let pair = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
      if pair.count == 2, pair[0].lowercased() == "range" { request.setValue(pair[1], forHTTPHeaderField: "Range") }
    }
    do {
      let (data, response) = try await session.data(for: request)
      var headers: [String: String] = ["Cache-Control": "no-store"]
      for name in ["Content-Type", "Content-Range", "Accept-Ranges"] {
        if let value = response.value(forHTTPHeaderField: name) { headers[name] = value }
      }
      if parts[0] == "HEAD" {
        // A HEAD answer has no body; its length is the upstream's Content-Length.
        let length = response.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init)
          ?? (response.expectedContentLength >= 0 ? Int(response.expectedContentLength) : 0)
        send(connection, status: response.statusCode, headers: headers, body: Data(), length: length)
      } else {
        send(connection, status: response.statusCode, headers: headers, body: data)
      }
    } catch {
      send(connection, status: 502, headers: [:], body: Data())
    }
  }

  private func send(_ connection: NWConnection, status: Int, headers: [String: String], body: Data, length: Int? = nil) {
    var head = "HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status).capitalized)\r\n"
    for (name, value) in headers { head += "\(name): \(value)\r\n" }
    head += "Content-Length: \(length ?? body.count)\r\nConnection: close\r\n\r\n"
    connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
  }

  private func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
    let a = Array(lhs.utf8)
    let b = Array(rhs.utf8)
    guard a.count == b.count else { return false }
    return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
  }
}
