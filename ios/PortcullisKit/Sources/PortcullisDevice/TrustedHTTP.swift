import Foundation

enum TrustedHTTPError: Error {
  case forbiddenURL
  case invalidResponse
}

/// Host-only cookies for one device. Persistent cookies live in the Keychain next to the trust
/// record; nothing is shared with Foundation's global cookie store.
final class CookieJar {
  fileprivate struct Stored: Codable {
    let name: String
    let value: String
    let path: String
    let expires: Date?
  }

  private let keychain = Keychain(service: "com.sventschui.portcullis.cookies")
  private let deviceId: String
  private let persistent: Bool
  private let lock = NSLock()
  private var cookies: [String: Stored] = [:]

  /// A transient jar (`persistent: false`) lives in memory only: the observe session of a Portcullis
  /// that is not trusted yet. `transfer(to:)` hands its cookies over once the CA is pinned.
  init(deviceId: String, persistent: Bool = true) {
    self.deviceId = deviceId
    self.persistent = persistent
    if persistent, let data = try? keychain.get(deviceId), let stored = try? JSONDecoder().decode([Stored].self, from: data) {
      cookies = Dictionary(stored.map { ($0.name, $0) }, uniquingKeysWith: { _, last in last })
    }
  }

  func header(for url: URL) -> String? {
    lock.lock()
    defer { lock.unlock() }
    let now = Date()
    let path = url.path.isEmpty ? "/" : url.path
    let values = cookies.values
      .filter { ($0.expires ?? .distantFuture) > now && path.hasPrefix($0.path) }
      .sorted { $0.name < $1.name }
      .map { "\($0.name)=\($0.value)" }
    return values.isEmpty ? nil : values.joined(separator: "; ")
  }

  func store(from response: HTTPURLResponse, url: URL) {
    let fields = response.allHeaderFields.reduce(into: [String: String]()) { result, entry in
      if let key = entry.key as? String, let value = entry.value as? String { result[key] = value }
    }
    let received = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
    guard !received.isEmpty else { return }
    lock.lock()
    let now = Date()
    for cookie in received {
      if let expires = cookie.expiresDate, expires <= now {
        cookies.removeValue(forKey: cookie.name)
      } else {
        cookies[cookie.name] = Stored(name: cookie.name, value: cookie.value, path: cookie.path, expires: cookie.expiresDate)
      }
    }
    let persistentCookies = cookies.values.filter { $0.expires != nil }
    lock.unlock()
    if persistent {
      try? keychain.set((try? JSONEncoder().encode(Array(persistentCookies))) ?? Data(), for: deviceId)
    }
  }

  /// Moves every cookie into `jar` (and its Keychain item, when `jar` is persistent).
  func transfer(to jar: CookieJar) {
    lock.lock()
    let all = Array(cookies.values)
    cookies = [:]
    lock.unlock()
    jar.adopt(all)
  }

  fileprivate func adopt(_ stored: [Stored]) {
    lock.lock()
    for cookie in stored { cookies[cookie.name] = cookie }
    let persistentCookies = cookies.values.filter { $0.expires != nil }
    lock.unlock()
    if persistent {
      try? keychain.set((try? JSONEncoder().encode(Array(persistentCookies))) ?? Data(), for: deviceId)
    }
  }

  func clear() {
    lock.lock()
    cookies = [:]
    lock.unlock()
    try? keychain.delete(deviceId)
  }

  static func delete(deviceId: String) {
    try? Keychain(service: "com.sventschui.portcullis.cookies").delete(deviceId)
  }
}

/// One URLSession per paired device. TLS is accepted only when the chain ends in that device's
/// pinned CA and the leaf names the requested host; cross-origin redirects are refused.
final class TrustedSession: NSObject, URLSessionDataDelegate, URLSessionWebSocketDelegate {
  let record: TrustRecord
  let cookies: CookieJar
  private let anchor: SecCertificate
  private var session: URLSession!
  var onWebSocketEvent: ((String, [String: Any]) -> Void)?
  private var sockets: [String: URLSessionWebSocketTask] = [:]
  private let socketLock = NSLock()

  init(record: TrustRecord) throws {
    guard let anchor = record.anchor else { throw TrustError.invalidEndpoint }
    self.record = record
    self.anchor = anchor
    self.cookies = CookieJar(deviceId: record.deviceId)
    super.init()
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.httpCookieAcceptPolicy = .never
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = 30
    configuration.waitsForConnectivity = false
    session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
  }

  func invalidate() {
    session.invalidateAndCancel()
  }

  /// Only HTTPS to the pinned port; the host is the pinned name or an address literal, and the
  /// leaf must carry it as a SAN either way.
  func validate(_ url: URL) throws {
    guard url.scheme == "https", let host = url.host, url.user == nil, url.password == nil,
      (url.port ?? 443) == record.port,
      host.caseInsensitiveCompare(record.hostname) == .orderedSame || isAddressLiteral(host)
    else { throw TrustedHTTPError.forbiddenURL }
  }

  func data(for original: URLRequest) async throws -> (Data, HTTPURLResponse) {
    guard let url = original.url else { throw TrustedHTTPError.forbiddenURL }
    try validate(url)
    var request = original
    request.httpShouldHandleCookies = false
    request.setValue(cookies.header(for: url), forHTTPHeaderField: "Cookie")
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw TrustedHTTPError.invalidResponse }
    cookies.store(from: http, url: http.url ?? url)
    return (data, http)
  }

  func openWebSocket(url: URL, id: String) throws {
    try validate(url.scheme == "wss" ? httpsEquivalent(url) : url)
    var request = URLRequest(url: url)
    request.setValue(cookies.header(for: url), forHTTPHeaderField: "Cookie")
    request.setValue("ios", forHTTPHeaderField: "X-Portcullis-Client")
    let task = session.webSocketTask(with: request)
    task.taskDescription = id
    socketLock.lock()
    sockets[id] = task
    socketLock.unlock()
    task.resume()
    receive(task, id: id)
  }

  /// A WebSocket task on this pinned session for a caller that reads it directly (binary
  /// messages, close reason), e.g. the live video stream. It is not tracked as an event socket.
  func makeWebSocketTask(url: URL) throws -> URLSessionWebSocketTask {
    try validate(url.scheme == "wss" ? httpsEquivalent(url) : url)
    var request = URLRequest(url: url)
    request.setValue(cookies.header(for: url), forHTTPHeaderField: "Cookie")
    request.setValue("ios", forHTTPHeaderField: "X-Portcullis-Client")
    return session.webSocketTask(with: request)
  }

  func closeWebSocket(id: String) {
    socketLock.lock()
    let task = sockets.removeValue(forKey: id)
    socketLock.unlock()
    task?.cancel(with: .normalClosure, reason: nil)
  }

  func sendWebSocket(id: String, text: String) {
    socketLock.lock()
    let task = sockets[id]
    socketLock.unlock()
    task?.send(.string(text)) { _ in }
  }

  private func receive(_ task: URLSessionWebSocketTask, id: String) {
    task.receive { [weak self] result in
      guard let self else { return }
      switch result {
      case .success(.string(let text)):
        self.onWebSocketEvent?("message", ["id": id, "data": text])
        self.receive(task, id: id)
      case .success(.data(let data)):
        self.onWebSocketEvent?("message", ["id": id, "data": String(decoding: data, as: UTF8.self)])
        self.receive(task, id: id)
      case .success:
        self.receive(task, id: id)
      case .failure:
        self.finishSocket(id: id, type: "error")
      }
    }
  }

  private func finishSocket(id: String, type: String) {
    socketLock.lock()
    let existed = sockets.removeValue(forKey: id) != nil
    socketLock.unlock()
    if existed {
      onWebSocketEvent?(type, ["id": id])
      if type == "error" { onWebSocketEvent?("close", ["id": id]) }
    }
  }

  // MARK: URLSessionDelegate

  func urlSession(
    _ session: URLSession,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    handle(challenge, completionHandler: completionHandler)
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    handle(challenge, completionHandler: completionHandler)
  }

  private func handle(
    _ challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust,
      TrustEvaluator.evaluate(trust, host: challenge.protectionSpace.host, anchor: anchor)
    else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    let from = task.originalRequest?.url
    let to = request.url
    let sameOrigin =
      from?.scheme == to?.scheme && from?.host == to?.host && from?.port == to?.port
    completionHandler(sameOrigin ? request : nil)
  }

  func urlSession(
    _ session: URLSession,
    webSocketTask: URLSessionWebSocketTask,
    didOpenWithProtocol protocol: String?
  ) {
    if let id = webSocketTask.taskDescription { onWebSocketEvent?("open", ["id": id]) }
  }

  func urlSession(
    _ session: URLSession,
    webSocketTask: URLSessionWebSocketTask,
    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
    reason: Data?
  ) {
    if let id = webSocketTask.taskDescription { finishSocket(id: id, type: "close") }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    if task is URLSessionWebSocketTask, let id = task.taskDescription, error != nil {
      finishSocket(id: id, type: "error")
    }
  }
}

func httpsEquivalent(_ url: URL) -> URL {
  var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
  components?.scheme = "https"
  return components?.url ?? url
}

func isAddressLiteral(_ host: String) -> Bool {
  var ipv4 = in_addr()
  var ipv6 = in6_addr()
  let trimmed = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
  return inet_pton(AF_INET, trimmed, &ipv4) == 1 || inet_pton(AF_INET6, trimmed, &ipv6) == 1
}

/// Lazily created trusted sessions, one per pinned device.
final class TrustedSessions {
  private var sessions: [String: TrustedSession] = [:]
  private let lock = NSLock()
  var onWebSocketEvent: ((String, [String: Any]) -> Void)?

  func session(for deviceId: String) throws -> TrustedSession {
    lock.lock()
    defer { lock.unlock() }
    if let existing = sessions[deviceId] { return existing }
    guard let record = try TrustStore.shared.record(deviceId) else { throw TrustError.unknownDevice }
    let session = try TrustedSession(record: record)
    session.onWebSocketEvent = { [weak self] type, body in self?.onWebSocketEvent?(type, body) }
    sessions[deviceId] = session
    return session
  }

  /// Drops a cached session so the next use picks up a changed record.
  func reset(_ deviceId: String) {
    lock.lock()
    let session = sessions.removeValue(forKey: deviceId)
    lock.unlock()
    session?.invalidate()
  }
}
