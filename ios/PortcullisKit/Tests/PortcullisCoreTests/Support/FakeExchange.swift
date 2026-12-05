import Foundation

@testable import PortcullisCore

/// An HTTP double for `APIClient`: answers by `METHOD /path` (without `/api/v1`) and records requests.
final class FakeExchange: HTTPExchange, @unchecked Sendable {
  struct Recorded {
    let route: String
    let headers: [String: String]
    let body: [String: Any]?
  }

  private let lock = NSLock()
  private var _recorded: [Recorded] = []
  /// Queued answers per route; the last one repeats.
  var answers: [String: [(Int, Any?)]] = [:]

  var recorded: [Recorded] { lock.withLock { _recorded } }
  var routes: [String] { recorded.map(\.route) }

  func answer(_ route: String, _ status: Int, _ body: Any? = nil) {
    lock.withLock { answers[route, default: []].append((status, body)) }
  }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let path = request.url!.path().replacingOccurrences(of: "/api/v1", with: "")
    let route = "\(request.httpMethod ?? "GET") \(path)"
    let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) as? [String: Any] }
    let next: (Int, Any?)? = lock.withLock {
      _recorded.append(Recorded(route: route, headers: request.allHTTPHeaderFields ?? [:], body: body))
      guard var queue = answers[route], !queue.isEmpty else { return nil }
      let first = queue.count > 1 ? queue.removeFirst() : queue[0]
      answers[route] = queue
      return first
    }
    guard let (status, payload) = next else { throw URLError(.cannotConnectToHost) }
    let data = try payload.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data()
    return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
  }

  func client(deviceId: String? = nil) -> APIClient {
    APIClient(origin: URL(string: "https://flap.example.com")!, deviceId: deviceId, exchange: self)
  }
}

enum Fixtures {
  static let bootId = "b587ee23-98ce-4d82-a0be-e7dbe94f1c94"

  static func status(_ overrides: [String: Any] = [:]) -> [String: Any] {
    var status: [String: Any] = [
      "daemonStatus": "ready",
      "controlBootId": bootId,
      "controlRevision": 42,
      "automationMode": "automatic",
      "manualOverride": NSNull(),
      "overrideExpiresAt": NSNull(),
      "emergencyStopLatched": false,
      "persistence": "healthy",
      "recordingStatus": "idle",
      "preyBlock": NSNull(),
      "physicalState": "locked",
      "actuatorMode": "gpio",
      "activeEventId": NSNull(),
      "camera": "online",
      "hailo": "online",
      "inference": [
        "backend": "hailo", "modelVersion": "m1", "fresh": true, "framesPerSecond": 10, "droppedFrames": 0,
      ],
      "timing": ["physicalTimingValidated": true, "automaticLockMissed": false, "missedDeadlineCount": 0],
      "storage": ["freeBytes": 1, "mediaBytes": 0, "pressure": "normal"],
      "version": "0.1.0",
    ]
    for (key, value) in overrides { status[key] = value }
    return status
  }

  static func decodeStatus(_ overrides: [String: Any] = [:]) throws -> Status {
    try JSONDecoder().decode(Status.self, from: JSONSerialization.data(withJSONObject: status(overrides)))
  }

  static func command(_ overrides: [String: Any] = [:]) -> [String: Any] {
    var command: [String: Any] = [
      "id": "c1", "operation": "lock", "status": "PENDING", "requestedAt": 1, "controlBootId": bootId, "controlRevision": 43,
    ]
    for (key, value) in overrides { command[key] = value }
    return command
  }

  static func decodeCommand(_ overrides: [String: Any] = [:]) throws -> Command {
    try JSONDecoder().decode(Command.self, from: JSONSerialization.data(withJSONObject: command(overrides)))
  }

  static func event(_ id: String, startedAt: Millis, overrides: [String: Any] = [:]) -> [String: Any] {
    var event: [String: Any] = [
      "id": id, "cursor": "c-\(id)", "startedAt": startedAt, "endedAt": startedAt + 24_000, "direction": "approaching",
      "preyDetected": false, "recordingStatus": "complete",
    ]
    for (key, value) in overrides { event[key] = value }
    return event
  }

  static func decodeEvent(_ id: String, startedAt: Millis, overrides: [String: Any] = [:]) throws -> EventSummary {
    try JSONDecoder().decode(EventSummary.self, from: JSONSerialization.data(withJSONObject: event(id, startedAt: startedAt, overrides: overrides)))
  }
}
