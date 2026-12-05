import Foundation
import PortcullisAPI

// HTTPS calls of the setup flow. They only ever run through the pinned trust of the device that
// was just paired over BLE, so credentials never reach an unverified host.
public enum SetupAPI {
  public static func origin(hostname: String, port: Int) -> String {
    port == 443 ? "https://\(Endpoint(host: hostname, port: port).hostForURL)" : Endpoint(host: hostname, port: port).origin
  }

  public static func client(deviceId: String, origin: String, device: DeviceClient, ticket: String? = nil, timeout: TimeInterval = 15)
    throws -> APIClient
  {
    APIClient(
      origin: try ServerOrigin.parse(origin),
      deviceId: deviceId,
      exchange: PinnedExchange(deviceId: deviceId, device: device),
      setupTicket: ticket,
      timeout: timeout
    )
  }

  /// Unauthenticated liveness probe; proves TLS against the pinned CA before any credential.
  public static func checkHealth(_ api: APIClient) async throws {
    let health = try await api.call { try await $0.getHealth().ok.body.json }
    guard health.status == .ok else { throw UnexpectedResponse() }
  }

  /// Commits the Wi-Fi candidate the lease joined, once the phone reached the Pi over it.
  public static func confirmNetwork(_ api: APIClient) async throws {
    _ = try await api.call { try await $0.confirmSetupNetwork(headers: .init(xPortcullisClient: clientHeader)).ok }
  }

  /// Creates the first owner. The response sets the session cookie in the device's jar.
  @discardableResult
  public static func claimOwner(_ api: APIClient, username: String, password: String) async throws -> Session {
    try await api.call {
      try await $0.claimOwner(
        headers: .init(xPortcullisClient: clientHeader),
        body: .json(.init(username: username, password: password))
      ).created.body.json
    }
  }

  /// Records the app handoff; retrying is harmless.
  public static func completeSetup(_ api: APIClient) async throws {
    _ = try await api.call { try await $0.completeSetup(headers: .init(xPortcullisClient: clientHeader)).ok }
  }
}
