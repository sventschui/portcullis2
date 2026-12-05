import Dependencies
import Foundation
import Testing

@testable import PortcullisCore

/// An HTTP double that answers by port and records which ports were asked, with which timeout.
private final class PortExchange: HTTPExchange {
  typealias Answer = @Sendable () async throws -> (status: Int, body: String)

  private let answers: [Int: Answer]
  private let log = LockedValue<[(port: Int, timeout: TimeInterval)]>([])

  init(_ answers: [Int: Answer]) { self.answers = answers }

  var ports: [Int] { log.value.map(\.port) }
  var timeouts: [TimeInterval] { log.value.map(\.timeout) }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let url = request.url!
    let port = url.port ?? 443
    log.value.append((port, request.timeoutInterval))
    guard let answer = answers[port] else { throw URLError(.cannotConnectToHost) }
    let (status, body) = try await answer()
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
    return (Data(body.utf8), response)
  }
}

private let authInfo = #"{"bootstrapAvailable": false, "deviceId": null, "opaqueReady": false, "session": null}"#
private let ok: PortExchange.Answer = { (200, authInfo) }
private let unavailable: PortExchange.Answer = { (503, "{}") }
private let notFound: PortExchange.Answer = { (404, "{}") }
private let silent: PortExchange.Answer = { throw URLError(.timedOut) }

/// A previously saved server on its own port, so its session restore never mixes with the attempts.
private let savedRecord = #"{"origin": "https://old.local:9000"}"#

/// An app model on in-memory storage whose manual-address requests go to `exchange`.
@MainActor
private func withApp(
  _ exchange: PortExchange,
  saved: String? = nil,
  _ body: (AppModel, SecureStorage) async throws -> Void
) async throws {
  let storage = SecureStorage.inMemory(saved.map { [AppModel.recordKey: $0] } ?? [:])
  try await withDependencies {
    $0.secureStorage = storage
    $0.systemExchange = exchange
  } operation: {
    try await body(AppModel(), storage)
  }
}

private func origins(_ input: String) throws -> [String] {
  try ManualServer.candidates(input).map(\.absoluteString)
}

@Suite("Manual server address")
struct ManualServerAddressTests {
  @Test func triesTheDaemonPortThenHTTPSWhenNoneWasEntered() throws {
    #expect(try origins(" Portcullis.local ") == ["https://portcullis.local:8443", "https://portcullis.local"])
    #expect(try origins("https://192.168.1.42/") == ["https://192.168.1.42:8443", "https://192.168.1.42"])
    #expect(try origins("[fd00::1]") == ["https://[fd00::1]:8443", "https://[fd00::1]"])
    #expect(try origins("HTTPS://[fd00::1]/") == ["https://[fd00::1]:8443", "https://[fd00::1]"])
  }

  @Test func triesOnlyAnEnteredPort() throws {
    #expect(try origins("portcullis.local:443") == ["https://portcullis.local"])
    #expect(try origins("https://portcullis.local:443/") == ["https://portcullis.local"])
    #expect(try origins("portcullis.local:8443") == ["https://portcullis.local:8443"])
    #expect(try origins("https://192.168.1.42:9443") == ["https://192.168.1.42:9443"])
    #expect(try origins("[fd00::1]:443") == ["https://[fd00::1]"])
    #expect(try origins("https://[fd00::1]:9443") == ["https://[fd00::1]:9443"])
  }

  @Test(arguments: [
    "", "  ", "https://", "http://portcullis.local", "ftp://portcullis.local", "user@portcullis.local",
    "https://user:secret@portcullis.local", "portcullis.local/path", "portcullis.local?q=1", "portcullis.local#f",
    "port cullis.local", "portcullis.local:", "portcullis.local:0", "portcullis.local:65536", "fd00::1", "[fd00::1", "12345",
  ])
  func refusesAnythingButAHostWithAnOptionalPort(input: String) {
    #expect(throws: LocalizedFailure(.invalidServerAddress)) { try ManualServer.candidates(input) }
  }

  @Test(arguments: ["https://portcullis.local", "https://portcullis.local:8443", "https://[fd00::1]", "https://[fd00::1]:8443"])
  func keepsASavedOriginsPortWhenItIsEditedAgain(origin: String) throws {
    let url = try ServerOrigin.parse(origin)
    #expect(try ManualServer.candidates(ManualServer.editableAddress(url)) == [url])
  }
}

@MainActor
@Suite("Changing the server")
struct ChangeServerTests {
  @Test func savesTheDaemonPortWhenItAnswers() async throws {
    let exchange = PortExchange([8443: ok, 443: ok])
    try await withApp(exchange) { app, storage in
      try await app.connect(address: "portcullis.local")
      #expect(app.record == DeviceRecord(deviceId: nil, origin: "https://portcullis.local:8443"))
      #expect(app.session.api?.origin.absoluteString == "https://portcullis.local:8443")
      #expect(storage.get(AppModel.recordKey)?.contains("8443") == true)
      #expect(!exchange.ports.contains(443))
    }
  }

  @Test func fallsBackTo443AfterAShorterWaitOnTheDaemonPort() async throws {
    let exchange = PortExchange([8443: silent, 443: ok])
    try await withApp(exchange) { app, _ in
      try await app.connect(address: "192.168.1.42")
      #expect(app.record == DeviceRecord(deviceId: nil, origin: "https://192.168.1.42"))
      #expect(Array(exchange.ports.prefix(2)) == [8443, 443])
      #expect(Array(exchange.timeouts.prefix(2)) == [5, 15])
    }
  }

  @Test func triesOnlyAnEnteredPortWithTheFullTimeout() async throws {
    let exchange = PortExchange([8443: ok])
    try await withApp(exchange) { app, storage in
      await #expect(throws: URLError.self) { try await app.connect(address: "portcullis.local:443") }
      #expect(exchange.ports == [443])
      #expect(exchange.timeouts == [15])
      #expect(app.record == nil)
      #expect(storage.get(AppModel.recordKey) == nil)
    }
  }

  @Test func keepsTheCurrentServerWhenBothPortsFail() async throws {
    let exchange = PortExchange([:])
    try await withApp(exchange, saved: savedRecord) { app, storage in
      let session = app.session
      await #expect(throws: URLError.self) { try await app.connect(address: "portcullis.local") }
      #expect(app.session === session)
      #expect(app.record?.origin == "https://old.local:9000")
      #expect(storage.get(AppModel.recordKey) == savedRecord)
      #expect(exchange.ports.contains(443))
    }
  }

  @Test func reportsTheDaemonPortsFailureByDefault() async throws {
    try await withApp(PortExchange([8443: silent])) { app, _ in
      await #expect(throws: URLError(.timedOut)) { try await app.connect(address: "portcullis.local") }
    }
    try await withApp(PortExchange([8443: unavailable, 443: notFound])) { app, _ in
      await #expect(throws: ApiError(status: 503)) { try await app.connect(address: "portcullis.local") }
    }
    try await withApp(PortExchange([8443: unavailable])) { app, _ in
      await #expect(throws: ApiError(status: 503)) { try await app.connect(address: "portcullis.local") }
    }
  }

  @Test func reportsTheHTTPSAnswerWhenOnlyItReachedAServer() async throws {
    try await withApp(PortExchange([443: notFound])) { app, storage in
      await #expect(throws: ApiError(status: 404)) { try await app.connect(address: "portcullis.local") }
      #expect(storage.get(AppModel.recordKey) == nil)
    }
    try await withApp(PortExchange([8443: silent, 443: { (200, #"{"nonsense": true}"#) }])) { app, storage in
      await #expect(throws: UnexpectedResponse.self) { try await app.connect(address: "portcullis.local") }
      #expect(storage.get(AppModel.recordKey) == nil)
    }
  }

  @Test func sendsNothingForAnInvalidAddress() async throws {
    let exchange = PortExchange([8443: ok])
    try await withApp(exchange) { app, _ in
      await #expect(throws: LocalizedFailure(.invalidServerAddress)) { try await app.connect(address: "http://portcullis.local") }
      #expect(exchange.ports.isEmpty)
    }
  }

  @Test func cancellingStopsBeforeTheNextPort() async throws {
    let (started, start) = AsyncStream.makeStream(of: Void.self)
    // Like URLSession: a cancelled request fails with a `URLError`.
    let hanging: PortExchange.Answer = {
      start.yield()
      try? await Task.sleep(for: .seconds(60))
      throw URLError(.cancelled)
    }
    let exchange = PortExchange([8443: hanging, 443: ok])
    try await withApp(exchange) { app, storage in
      let attempt = Task { try await app.connect(address: "portcullis.local") }
      for await _ in started { break }
      attempt.cancel()
      await #expect(throws: CancellationError.self) { try await attempt.value }
      #expect(exchange.ports == [8443])
      #expect(app.record == nil)
      #expect(storage.get(AppModel.recordKey) == nil)
    }
  }

  @Test(arguments: [8443, 443])
  func ignoresAnAnswerThatArrivesAfterCancelling(port: Int) async throws {
    let (started, start) = AsyncStream.makeStream(of: Void.self)
    let (released, release) = AsyncStream.makeStream(of: Void.self)
    // Succeeds even though the caller has given up in the meantime.
    let late: PortExchange.Answer = {
      start.yield()
      await Task.detached { for await _ in released { break } }.value
      return (200, authInfo)
    }
    let exchange = PortExchange([port: late])
    try await withApp(exchange, saved: savedRecord) { app, storage in
      let session = app.session
      let attempt = Task { try await app.connect(address: "portcullis.local") }
      for await _ in started { break }
      attempt.cancel()
      release.yield()
      await #expect(throws: CancellationError.self) { try await attempt.value }
      #expect(exchange.ports.last == port)
      #expect(app.session === session)
      #expect(storage.get(AppModel.recordKey) == savedRecord)
    }
  }
}
