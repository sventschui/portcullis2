import PortcullisAPI
import Dependencies
import Foundation
import Testing

@testable import PortcullisCore

@MainActor
private final class Steps {
  var log: [String] = []
  var unregisterError: Error?
  var logoutError: Error?

  func run(mustChangePassword: Bool = false) async throws {
    try await SignOut.perform(
      mustChangePassword: mustChangePassword,
      unregister: {
        self.log.append("unregister")
        if let error = self.unregisterError { throw error }
      },
      markUnregisterPending: { self.log.append("markPending") },
      logout: {
        self.log.append("logout")
        if let error = self.logoutError { throw error }
      },
      endLocalSession: { self.log.append("endLocal") }
    )
  }
}

@MainActor
@Suite("Sign out")
struct SignOutTests {
  @Test func removesTheRegistrationLogsOutAndEndsTheLocalSession() async throws {
    let steps = Steps()
    try await steps.run()
    #expect(steps.log == ["unregister", "logout", "endLocal"])
  }

  @Test func treatsA401FromLogoutAsAlreadySignedOut() async throws {
    let steps = Steps()
    steps.logoutError = ApiError(status: 401)
    try await steps.run()
    #expect(steps.log.last == "endLocal")
  }

  @Test func isNotBlockedByAFailingDeviceRemovalAndRemembersToRetryIt() async throws {
    let steps = Steps()
    steps.unregisterError = URLError(.notConnectedToInternet)
    try await steps.run()
    #expect(steps.log == ["unregister", "markPending", "logout", "endLocal"])
  }

  @Test func skipsDeviceRemovalForARestrictedSession() async throws {
    let steps = Steps()
    try await steps.run(mustChangePassword: true)
    #expect(steps.log == ["logout", "endLocal"])
  }

  @Test func keepsTheSessionOnANetworkFailureSoItCanBeRetriedOrEndedLocally() async {
    let steps = Steps()
    steps.logoutError = URLError(.notConnectedToInternet)
    await #expect(throws: URLError.self) { try await steps.run() }
    #expect(!steps.log.contains("endLocal"))
  }

  @Test func keepsTheSessionOnAServerError() async {
    let steps = Steps()
    steps.logoutError = ApiError(status: 503)
    await #expect(throws: ApiError(status: 503)) { try await steps.run() }
    #expect(!steps.log.contains("endLocal"))
  }
}

@Suite("API client")
struct APIClientTests {
  @Test func notifiesForARevokedSessionOnAnyNonAuthCall() async {
    let exchange = FakeExchange()
    exchange.answer("GET /status", 401, [:])
    exchange.answer("DELETE /devices/x", 401, [:])
    let api = exchange.client()
    let count = LockedValue(0)
    api.onUnauthorized { count.value += 1 }
    await #expect(throws: ApiError.self) { _ = try await api.call { try await $0.getStatus().ok } }
    await #expect(throws: ApiError.self) {
      _ = try await api.call { try await $0.unregisterDevice(path: .init(installationId: "x"), headers: .init(xPortcullisClient: clientHeader)).noContent }
    }
    #expect(count.value == 2)
  }

  @Test func leavesLoginAndSessionProbesToTheirCallers() async {
    let exchange = FakeExchange()
    exchange.answer("GET /auth/info", 401, [:])
    let api = exchange.client()
    let count = LockedValue(0)
    api.onUnauthorized { count.value += 1 }
    await #expect(throws: ApiError(status: 401)) { _ = try await api.call { try await $0.getAuthInfo().ok } }
    #expect(count.value == 0)
  }

  @Test func sendsTheClientHeaderAndDecodesNullableFields() async throws {
    let exchange = FakeExchange()
    exchange.answer("GET /auth/info", 200, ["bootstrapAvailable": false, "deviceId": NSNull(), "opaqueReady": false, "session": NSNull()])
    let info = try await exchange.client().call { try await $0.getAuthInfo().ok.body.json }
    #expect(info.currentSession == nil)
    #expect(info.deviceId == nil)
    #expect(exchange.recorded.first?.headers["X-Portcullis-Client"] == "ios")
  }

  @Test func reportsAContractViolationAsAnUnexpectedResponse() async {
    let exchange = FakeExchange()
    exchange.answer("GET /auth/info", 200, ["nonsense": true])
    await #expect(throws: UnexpectedResponse.self) { _ = try await exchange.client().call { try await $0.getAuthInfo().ok.body.json } }
  }

  @Test func acceptsOnlyPlainHTTPSOrigins() throws {
    #expect(try ServerOrigin.parse(" https://Portcullis.local:8443/ ").absoluteString == "https://portcullis.local:8443")
    #expect(try ServerOrigin.parse("https://portcullis.local:443").absoluteString == "https://portcullis.local")
    for bad in ["http://portcullis.local", "https://user@portcullis.local", "https://portcullis.local/x", "https://a.local?q=1", "https://a.local#f"] {
      #expect(throws: LocalizedFailure(.invalidServerAddress)) { try ServerOrigin.parse(bad) }
    }
  }

  @Test func rejectsPathsThatCouldLeaveTheAPI() throws {
    let api = FakeExchange().client()
    #expect(try api.url("/status").absoluteString == "https://flap.example.com/api/v1/status")
    #expect(throws: (any Error).self) { try api.url("//evil") }
    #expect(throws: (any Error).self) { try api.url("/../x") }
  }
}
