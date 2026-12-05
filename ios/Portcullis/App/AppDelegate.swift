import PortcullisCore
import UIKit
import UserNotifications

/// APNs registration and notification taps. The Pi sends to APNs directly with the native device
/// token; no third-party push service is involved.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  /// Set from the root view's `onAppear`; a tap that arrived earlier (cold launch from a
  /// notification) waits in `pendingTarget` until then.
  @MainActor weak var app: AppModel? {
    didSet { deliverPendingTarget() }
  }

  @MainActor private var pendingTarget: NotificationTarget?

  @MainActor private func deliverPendingTarget() {
    guard let app, let target = pendingTarget else { return }
    pendingTarget = nil
    app.pendingNotification = target
  }

  func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return true
  }

  func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    PushTokens.shared.received(deviceToken)
  }

  func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    PushTokens.shared.failed(error)
  }

  // Present alerts while the app is open too; the banner leads to the same place.
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    [.banner, .list, .sound]
  }

  /// Opens the event (prey alert) or Home (storage alert) of a tapped notification, once signed in.
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let target = NotificationTarget(userInfo: response.notification.request.content.userInfo)
    guard let target else { return }
    await MainActor.run {
      self.pendingTarget = target
      self.deliverPendingTarget()
    }
  }
}

/// Bridges the delegate callbacks to async callers: one pending registration and a stream of
/// later tokens (rotation).
final class PushTokens: @unchecked Sendable {
  static let shared = PushTokens()
  private let lock = NSLock()
  private var waiting: [CheckedContinuation<Data, Error>] = []
  private var listeners: [UUID: AsyncStream<Data>.Continuation] = [:]
  private var last: Data?

  func next() async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      lock.withLock { waiting.append(continuation) }
      Task { @MainActor in UIApplication.shared.registerForRemoteNotifications() }
    }
  }

  func updates() -> AsyncStream<Data> {
    let id = UUID()
    return AsyncStream { continuation in
      lock.withLock { listeners[id] = continuation }
      continuation.onTermination = { [weak self] _ in self?.lock.withLock { self?.listeners[id] = nil } }
    }
  }

  func received(_ token: Data) {
    let (continuations, streams, changed) = lock.withLock {
      defer {
        waiting = []
        last = token
      }
      return (waiting, Array(listeners.values), last != nil && last != token)
    }
    continuations.forEach { $0.resume(returning: token) }
    if changed { streams.forEach { $0.yield(token) } }
  }

  func failed(_ error: Error) {
    let continuations = lock.withLock {
      defer { waiting = [] }
      return waiting
    }
    continuations.forEach { $0.resume(throwing: error) }
  }
}

extension PushClient {
  static var live: PushClient {
    #if targetEnvironment(simulator)
      let physical = false
    #else
      let physical = true
    #endif
    let environment = Bundle.main.object(forInfoDictionaryKey: "PortcullisAPNsEnvironment") as? String
    return PushClient(
      permission: {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: return .granted
        case .denied: return .denied
        default: return .undetermined
        }
      },
      requestPermission: { try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) },
      deviceToken: { try await PushTokens.shared.next() },
      tokenUpdates: { PushTokens.shared.updates() },
      isPhysicalDevice: physical,
      environment: environment,
      bundleId: Bundle.main.bundleIdentifier
    )
  }
}
