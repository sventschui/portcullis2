import Clocks
import ConcurrencyExtras
import Dependencies
import Foundation
import Testing

@testable import PortcullisCore

private let installation = "5f0f6a52-7f0e-4a39-9a55-3c1f6d1f2b10"
private let origin = "https://flap.example.com"
private let put = "PUT /devices/\(installation)/apns-token"
private let delete = "DELETE /devices/\(installation)"
private let logOut = "POST /auth/logout"

/// Lets the session's tasks get as far as they can on the serial executor.
private func settle() async {
  await Task.megaYield(count: 100)
}

/// A server that answers 204 unless told otherwise, and can leave a route unanswered until released.
@MainActor
private final class Server {
  private(set) var requests: [String] = []
  private(set) var tokens: [String] = []
  /// Statuses to answer with, per route, before falling back to 204.
  var failures: [String: [Int]] = [:]
  var held: Set<String> = []
  private var open: [String: [CheckedContinuation<Void, Never>]] = [:]

  /// The changes asked for, without the session probes.
  var changes: [String] { requests.filter { $0 != "GET /auth/info" } }

  func handle(_ route: String, body: Data?) async -> (Int, String) {
    requests.append(route)
    if let body, let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let token = object["token"] as? String {
      tokens.append(token)
    }
    if held.contains(route) {
      await withCheckedContinuation { open[route, default: []].append($0) }
    }
    if route == "GET /auth/info" {
      let session = #"{"user": {"id": "u1", "username": "sven"}, "mustChangePassword": false}"#
      return (200, #"{"bootstrapAvailable": false, "deviceId": null, "opaqueReady": true, "session": \#(session)}"#)
    }
    if var statuses = failures[route], !statuses.isEmpty {
      let status = statuses.removeFirst()
      failures[route] = statuses
      return (status, "{}")
    }
    return (204, "")
  }

  func release(_ route: String) async {
    held.remove(route)
    open.removeValue(forKey: route)?.forEach { $0.resume() }
    await settle()
  }
}

private struct ServerExchange: HTTPExchange {
  let server: Server

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let url = request.url!
    let route = "\(request.httpMethod ?? "GET") \(url.path().replacingOccurrences(of: "/api/v1", with: ""))"
    let (status, body) = await server.handle(route, body: request.httpBody)
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
    return (Data(body.utf8), response)
  }
}

/// The phone's side of push. Like the app delegate bridge, a pending token request ignores cancellation.
@MainActor
private final class Phone {
  var permission = PushPermission.granted
  var holdsToken = false
  private(set) var prompts = 0
  private(set) var tokenRequests = 0
  private var waiting: [CheckedContinuation<Data, Never>] = []
  let rotations: AsyncStream<Data>
  let rotate: AsyncStream<Data>.Continuation

  init() {
    (rotations, rotate) = AsyncStream.makeStream()
  }

  private func deviceToken() async -> Data {
    tokenRequests += 1
    guard holdsToken else { return Data([0xAB]) }
    return await withCheckedContinuation { waiting.append($0) }
  }

  func deliverToken() async {
    holdsToken = false
    waiting.forEach { $0.resume(returning: Data([0xAB])) }
    waiting = []
    await settle()
  }

  var client: PushClient {
    let rotations = rotations
    return PushClient(
      permission: { await self.permission },
      requestPermission: { await self.prompt() },
      deviceToken: { await self.deviceToken() },
      tokenUpdates: { rotations },
      isPhysicalDevice: true,
      environment: "sandbox",
      bundleId: "com.example"
    )
  }

  private func prompt() -> Bool {
    prompts += 1
    return true
  }
}

@MainActor
private struct Harness {
  let server = Server()
  let phone = Phone()
  let storage: SecureStorage

  init(enabled: Bool = true) {
    var values = [NotificationRegistration.installationKey: installation]
    if enabled { values[NotificationRegistration.enabledKey] = "true" }
    storage = .inMemory(values)
  }

  var enabled: Bool { storage.get(NotificationRegistration.enabledKey) == "true" }

  /// A signed-in session whose registration loop has not been started yet.
  func session() async -> SessionModel {
    let session = withDependencies {
      $0.secureStorage = storage
      $0.push = phone.client
      $0.systemExchange = ServerExchange(server: server)
      $0.date = .constant(Date(timeIntervalSince1970: 1))
      $0.continuousClock = TestClock()
    } operation: {
      SessionModel(record: DeviceRecord(deviceId: nil, origin: origin))
    }
    await settle()
    return session
  }

  func keepRegistered(_ session: SessionModel) async -> Task<Void, Never> {
    let task = Task { await session.keepPushRegistered() }
    await settle()
    return task
  }

  func returnToForeground(_ session: SessionModel) async {
    session.setForeground(false)
    session.setForeground(true)
    await settle()
  }
}

@MainActor
@Suite("Push registration", .serialized)
struct PushRegistrationTests {
  @Test func registersAfterSignInAndOnEveryReturnFromTheBackground() async {
    await withMainSerialExecutor {
      let harness = Harness()
      let session = await harness.session()
      let loop = await harness.keepRegistered(session)
      #expect(harness.server.changes == [put])

      // `inactive` blips never report the background, so the foreground never changes.
      session.setForeground(true)
      session.setForeground(true)
      await settle()
      #expect(harness.server.changes == [put])

      session.setForeground(false)
      await settle()
      #expect(harness.server.changes == [put])
      session.setForeground(true)
      await settle()
      #expect(harness.server.changes == [put, put])
      #expect(harness.phone.prompts == 0)
      loop.cancel()
    }
  }

  @Test func catchesUpOnPermissionGrantedInSettings() async {
    await withMainSerialExecutor {
      let harness = Harness()
      harness.phone.permission = .denied
      let session = await harness.session()
      let reads = LockedValue(0)
      let state = withDependencies {
        $0.continuousClock = TestClock()
        $0.date = .constant(Date(timeIntervalSince1970: 1))
      } operation: {
        Query<Int>(session.queries, key: QueryKey("notifications")) {
          reads.value += 1
          return reads.value
        }
      }
      let screen = Task { await state.run() }
      let loop = await harness.keepRegistered(session)
      #expect(harness.server.changes.isEmpty)
      #expect(harness.phone.tokenRequests == 0)
      let before = reads.value

      harness.phone.permission = .granted
      await harness.returnToForeground(session)
      #expect(harness.server.changes == [put])
      #expect(harness.phone.prompts == 0)
      // The Settings screen reads the state again although its value still counts as fresh.
      #expect(reads.value > before)
      loop.cancel()
      screen.cancel()
    }
  }

  @Test(arguments: [PushPermission.granted, .undetermined])
  func neitherPromptsNorRegistersWhileAlertsAreOff(permission: PushPermission) async {
    await withMainSerialExecutor {
      let harness = Harness(enabled: false)
      harness.phone.permission = permission
      let session = await harness.session()
      let loop = await harness.keepRegistered(session)
      await harness.returnToForeground(session)
      #expect(harness.server.changes.isEmpty)
      #expect(harness.phone.tokenRequests == 0)
      #expect(harness.phone.prompts == 0)
      loop.cancel()
    }
  }

  @Test func triesAFailedRegistrationAgainOnTheNextReturn() async {
    await withMainSerialExecutor {
      let harness = Harness()
      harness.server.failures[put] = [503]
      let session = await harness.session()
      let loop = await harness.keepRegistered(session)
      #expect(harness.server.changes == [put])
      await harness.returnToForeground(session)
      #expect(harness.server.changes == [put, put])
      #expect(harness.enabled)
      loop.cancel()
    }
  }

  @Test func triesAPendingRemovalAgainOnTheNextReturn() async {
    await withMainSerialExecutor {
      let harness = Harness(enabled: false)
      harness.storage.set(NotificationRegistration.pendingUnregisterKey, origin)
      harness.server.failures[delete] = [503]
      let session = await harness.session()
      let loop = await harness.keepRegistered(session)
      #expect(harness.storage.get(NotificationRegistration.pendingUnregisterKey) == origin)
      await harness.returnToForeground(session)
      #expect(harness.server.changes == [delete, delete])
      #expect(harness.storage.get(NotificationRegistration.pendingUnregisterKey) == nil)
      loop.cancel()
    }
  }

  @Test func runsOneRegistrationAtATimeAndFollowsUpOnce() async {
    await withMainSerialExecutor {
      let harness = Harness()
      harness.phone.holdsToken = true
      let session = await harness.session()
      let loop = await harness.keepRegistered(session)
      for _ in 1...3 { await harness.returnToForeground(session) }
      #expect(harness.phone.tokenRequests == 1)
      #expect(harness.server.changes.isEmpty)
      await harness.phone.deliverToken()
      #expect(harness.phone.tokenRequests == 2)
      #expect(harness.server.changes == [put, put])
      loop.cancel()
    }
  }

  @Test func registersARotatedToken() async {
    await withMainSerialExecutor {
      let harness = Harness()
      let session = await harness.session()
      let loop = await harness.keepRegistered(session)
      harness.phone.rotate.yield(Data([0xCD, 0x01]))
      await settle()
      #expect(harness.server.tokens == ["ab", "cd01"])
      #expect(harness.phone.tokenRequests == 1)
      loop.cancel()
    }
  }

  @Test func staysOffWhenTurnedOffWhileTheTokenIsPending() async {
    await withMainSerialExecutor {
      let harness = Harness()
      harness.phone.holdsToken = true
      let session = await harness.session()
      let loop = await harness.keepRegistered(session)
      // A token that never arrives must not block the switch.
      let toggle = Task { try await session.setPushAlerts(false) }
      await settle()
      #expect(harness.server.changes == [delete])
      await harness.phone.deliverToken()
      _ = await toggle.result
      #expect(harness.server.changes == [delete])
      #expect(!harness.enabled)
      loop.cancel()
    }
  }

  @Test func sendsARemovalOnlyAfterTheRegistrationAlreadyOnItsWay() async {
    await withMainSerialExecutor {
      let harness = Harness()
      harness.server.held = [put]
      let session = await harness.session()
      let loop = await harness.keepRegistered(session)
      let toggle = Task { try await session.setPushAlerts(false) }
      await settle()
      #expect(harness.server.changes == [put])
      await harness.server.release(put)
      _ = await toggle.result
      #expect(harness.server.changes == [put, delete])
      #expect(!harness.enabled)
      loop.cancel()
    }
  }

  @Test func doesNotUndoASignOutOnAReturnToTheForeground() async {
    await withMainSerialExecutor {
      let harness = Harness()
      let session = await harness.session()
      let loop = await harness.keepRegistered(session)
      harness.server.held = [logOut]
      let signOut = Task { try await session.logout() }
      await settle()
      await harness.returnToForeground(session)
      #expect(harness.server.changes == [put, delete, logOut])
      await harness.server.release(logOut)
      _ = await signOut.result
      #expect(session.session == nil)
      await harness.returnToForeground(session)
      #expect(harness.server.changes == [put, delete, logOut])
      loop.cancel()
    }
  }

  @Test func registersAgainAfterASignOutThatFailed() async {
    await withMainSerialExecutor {
      let harness = Harness()
      harness.server.failures[logOut] = [503]
      let session = await harness.session()
      let loop = await harness.keepRegistered(session)
      await #expect(throws: ApiError.self) { try await session.logout() }
      await harness.returnToForeground(session)
      #expect(harness.server.changes == [put, delete, logOut, put])
      loop.cancel()
    }
  }

  @Test func sendsNothingOnceCancelled() async {
    await withMainSerialExecutor {
      let harness = Harness()
      harness.phone.holdsToken = true
      let session = await harness.session()
      let loop = await harness.keepRegistered(session)
      loop.cancel()
      await harness.phone.deliverToken()
      await loop.value
      await harness.returnToForeground(session)
      #expect(harness.server.changes.isEmpty)
      #expect(harness.phone.tokenRequests == 1)
    }
  }

  @Test func sendsNothingToAServerThatWasReplaced() async {
    await withMainSerialExecutor {
      let harness = Harness()
      harness.phone.holdsToken = true
      let session = await harness.session()
      let loop = await harness.keepRegistered(session)
      await harness.returnToForeground(session)
      session.close()
      await harness.phone.deliverToken()
      // Ends by itself, without waiting for the screen to cancel it.
      await loop.value
      #expect(harness.server.changes.isEmpty)
      #expect(harness.phone.tokenRequests == 1)
    }
  }
}
