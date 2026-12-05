import Dependencies
import Foundation
import PortcullisAPI

public enum PushPermission: String, Equatable, Sendable {
  case granted, denied, undetermined
}

/// The system side of push: permission, the native APNs token and its rotations. The live value
/// is provided by the app (it needs UIKit and the app delegate); Core only declares the interface.
public struct PushClient: Sendable {
  public var permission: @Sendable () async -> PushPermission
  /// Shows the system prompt (only after the user tapped Enable); returns whether it was granted.
  public var requestPermission: @Sendable () async throws -> Bool
  /// Registers with APNs and returns the device token bytes.
  public var deviceToken: @Sendable () async throws -> Data
  /// Tokens iOS hands out later (rotation).
  public var tokenUpdates: @Sendable () -> AsyncStream<Data>
  public var isPhysicalDevice: Bool
  /// `sandbox` or `production`, matching the signed build's `aps-environment`.
  public var environment: String?
  public var bundleId: String?

  public init(
    permission: @escaping @Sendable () async -> PushPermission,
    requestPermission: @escaping @Sendable () async throws -> Bool,
    deviceToken: @escaping @Sendable () async throws -> Data,
    tokenUpdates: @escaping @Sendable () -> AsyncStream<Data>,
    isPhysicalDevice: Bool,
    environment: String?,
    bundleId: String?
  ) {
    self.permission = permission
    self.requestPermission = requestPermission
    self.deviceToken = deviceToken
    self.tokenUpdates = tokenUpdates
    self.isPhysicalDevice = isPhysicalDevice
    self.environment = environment
    self.bundleId = bundleId
  }
}

extension PushClient: TestDependencyKey {
  public static var testValue: PushClient {
    PushClient(
      permission: unimplemented("PushClient.permission", placeholder: .undetermined),
      requestPermission: unimplemented("PushClient.requestPermission", placeholder: false),
      deviceToken: unimplemented("PushClient.deviceToken"),
      tokenUpdates: unimplemented("PushClient.tokenUpdates", placeholder: AsyncStream { $0.finish() }),
      isPhysicalDevice: false,
      environment: nil,
      bundleId: nil
    )
  }

  public static var previewValue: PushClient {
    PushClient(
      permission: { .undetermined },
      requestPermission: { false },
      deviceToken: { throw LocalizedFailure(.pushRequiresDevice) },
      tokenUpdates: { AsyncStream { _ in } },
      isPhysicalDevice: false,
      environment: nil,
      bundleId: nil
    )
  }
}

extension DependencyValues {
  public var push: PushClient {
    get { self[PushClient.self] }
    set { self[PushClient.self] = newValue }
  }
}

public struct NotificationState: Equatable, Sendable {
  public let enabled: Bool
  public let permission: PushPermission
}

/// Keeps this installation's APNs registration on the server in step with the user's choice.
/// The Pi sends to APNs directly; no third-party push service is involved.
public struct NotificationRegistration: Sendable {
  static let installationKey = "apns-installation-id"
  /// Set while the user wants alerts on this phone; drives automatic re-registration.
  static let enabledKey = "apns-enabled"
  /// Origin whose server may still hold this phone's registration after a failed sign-out cleanup.
  static let pendingUnregisterKey = "apns-unregister-pending"

  @Dependency(\.push) var push
  @Dependency(\.secureStorage) var storage
  @Dependency(\.uuid) var uuid

  /// Shared by copies: changes made through one instance reach the server one at a time.
  private let gate = RegistrationGate()

  public init() {}

  func installationId() -> String {
    if let id = storage.get(Self.installationKey) { return id }
    let id = uuid().uuidString.lowercased()
    storage.set(Self.installationKey, id)
    return id
  }

  public func state() async -> NotificationState {
    NotificationState(enabled: storage.get(Self.enabledKey) == "true", permission: await push.permission())
  }

  /// The registration body: the native token as lowercase hex, never a third-party push token.
  public static func registration(token: Data, environment: String, bundleId: String) -> Components.Schemas.ApnsRegistration? {
    guard !token.isEmpty, let environment = Components.Schemas.ApnsRegistration.EnvironmentPayload(rawValue: environment) else {
      return nil
    }
    return .init(token: token.map { String(format: "%02x", $0) }.joined(), environment: environment, bundleId: bundleId)
  }

  /// Registers the native APNs token with the server. `prompt` asks for permission (only after the
  /// user tapped Enable); automatic re-registration never prompts.
  public func register(_ api: APIClient, prompt: Bool = true, token: Data? = nil) async throws {
    let request = try await registrationRequest(prompt: prompt, token: token)
    try await exclusively {
      try await send(request, to: api)
      storage.set(Self.enabledKey, "true")
    }
  }

  /// Everything that has to happen on the phone before the server can be told.
  private func registrationRequest(prompt: Bool, token: Data?) async throws -> RegistrationRequest {
    guard push.isPhysicalDevice else { throw LocalizedFailure(.pushRequiresDevice) }
    guard let environment = push.environment, ["sandbox", "production"].contains(environment), let bundleId = push.bundleId else {
      throw LocalizedFailure(.pushNotConfigured)
    }
    let granted = prompt ? try await push.requestPermission() : await push.permission() == .granted
    guard granted else { throw LocalizedFailure(.pushDenied) }
    let id = installationId()
    let bytes: Data
    if let token { bytes = token } else { bytes = try await push.deviceToken() }
    guard let body = Self.registration(token: bytes, environment: environment, bundleId: bundleId) else {
      throw LocalizedFailure(.pushTokenMissing)
    }
    return RegistrationRequest(installationId: id, body: body)
  }

  private func send(_ request: RegistrationRequest, to api: APIClient) async throws {
    _ = try await api.call {
      try await $0.registerApnsToken(
        path: .init(installationId: request.installationId), headers: .init(xPortcullisClient: clientHeader), body: .json(request.body)
      ).noContent
    }
  }

  /// Removes this installation from the server. `forget` also stops automatic re-registration.
  public func unregister(_ api: APIClient, forget: Bool = false) async throws {
    try await exclusively {
      try await remove(from: api)
      if forget { storage.set(Self.enabledKey, nil) }
    }
  }

  private func remove(from api: APIClient) async throws {
    if let id = storage.get(Self.installationKey) {
      _ = try await api.call {
        try await $0.unregisterDevice(path: .init(installationId: id), headers: .init(xPortcullisClient: clientHeader)).noContent
      }
    }
  }

  /// Called when sign-out could not remove the registration (offline, expired session).
  public func markUnregisterPending(_ api: APIClient) {
    storage.set(Self.pendingUnregisterKey, api.origin.absoluteString)
  }

  /// On the next sign-in to the same server: finish the removal that sign-out could not. If alerts
  /// are enabled the phone registers again right after, which supersedes the old registration.
  public func retryPendingUnregister(_ api: APIClient, while isCurrent: @Sendable () async -> Bool = { true }) async throws {
    try await exclusively {
      guard await isCurrent(), !Task.isCancelled, storage.get(Self.pendingUnregisterKey) == api.origin.absoluteString else { return }
      if storage.get(Self.enabledKey) != "true" { try await remove(from: api) }
      storage.set(Self.pendingUnregisterKey, nil)
    }
  }

  /// After sign-in, on return to the foreground and on token rotation: re-register if alerts are
  /// enabled. Never prompts; failures are left for the next occasion. `isCurrent` says whether the
  /// session that asked still wants this and is checked again right before anything is sent.
  public func refresh(_ api: APIClient, token: Data? = nil, while isCurrent: @Sendable () async -> Bool = { true }) async {
    try? await retryPendingUnregister(api, while: isCurrent)
    guard await isCurrent(), !Task.isCancelled else { return }
    let current = await state()
    guard current.enabled, current.permission == .granted,
      let request = try? await registrationRequest(prompt: false, token: token)
    else { return }
    try? await exclusively {
      // Getting the token can take long, and the server enables whatever it is sent: the user may
      // have turned alerts off or signed out meanwhile.
      guard await isCurrent(), !Task.isCancelled, storage.get(Self.enabledKey) == "true" else { return }
      try await send(request, to: api)
    }
  }

  /// Runs one server change (and the check that precedes it) at a time, so a registration can
  /// never overtake the removal that should win over it.
  private func exclusively(_ change: () async throws -> Void) async throws {
    await gate.enter()
    do {
      try await change()
    } catch {
      await gate.leave()
      throw error
    }
    await gate.leave()
  }
}

private struct RegistrationRequest: Sendable {
  let installationId: String
  let body: Components.Schemas.ApnsRegistration
}

/// A first-come, first-served lock that may be held across suspensions.
private actor RegistrationGate {
  private var held = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func enter() async {
    if held {
      await withCheckedContinuation { waiting.append($0) }
    } else {
      held = true
    }
  }

  func leave() {
    if waiting.isEmpty {
      held = false
    } else {
      waiting.removeFirst().resume()
    }
  }
}

/// Where a tapped notification leads. Only server-issued event IDs and known types are accepted.
public enum NotificationTarget: Equatable, Sendable {
  case event(String)
  case storage

  public init?(userInfo: [AnyHashable: Any]) {
    if let id = userInfo["eventId"] as? String, Address.matches(id, "^[a-zA-Z0-9-]{1,128}$") {
      self = .event(id)
    } else if userInfo["type"] as? String == "storage_cleanup" {
      self = .storage
    } else {
      return nil
    }
  }
}
