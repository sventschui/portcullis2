import Dependencies
import Foundation
import Security

/// Small string values kept in the Keychain (`AfterFirstUnlockThisDeviceOnly`, never synced):
/// the chosen device, preferences and push-registration flags. Never passwords.
public struct SecureStorage: Sendable {
  public var get: @Sendable (_ key: String) -> String?
  public var set: @Sendable (_ key: String, _ value: String?) -> Void

  public init(get: @escaping @Sendable (String) -> String?, set: @escaping @Sendable (String, String?) -> Void) {
    self.get = get
    self.set = set
  }

  /// An in-memory store for tests and previews.
  public static func inMemory(_ initial: [String: String] = [:]) -> SecureStorage {
    let values = LockedValue(initial)
    return SecureStorage(get: { values.value[$0] }, set: { values.value[$0] = $1 })
  }
}

extension SecureStorage: DependencyKey {
  static let service = "com.sventschui.portcullis.app"

  static func read(service: String, account: Any) -> String? {
    var result: AnyObject?
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
      kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
    return String(data: data, encoding: .utf8)
  }

  public static var liveValue: SecureStorage {
    let storage = SecureStorage(
      get: { key in read(service: service, account: key) },
      set: { key, value in
        let base: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key,
        ]
        guard let value else {
          SecItemDelete(base as CFDictionary)
          return
        }
        let data = Data(value.utf8)
        if SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
          var item = base
          item[kSecValueData as String] = data
          item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
          SecItemAdd(item as CFDictionary, nil)
        }
      }
    )
    // The Expo app kept the same values in expo-secure-store ("app:no-auth", formerly "app",
    // accounts as UTF-8 data). With the same bundle identifier the first read after the upgrade
    // moves a value over, so the chosen device, preferences and push flags survive the port.
    // The legacy items are deleted once moved and on every write, so a value the app later
    // removes (e.g. "apns-enabled") cannot come back from the old store.
    return SecureStorage(
      get: { key in
        if let value = storage.get(key) { return value }
        let account = Data(key.utf8)
        guard let legacy = read(service: "app:no-auth", account: account) ?? read(service: "app", account: account) else {
          return nil
        }
        storage.set(key, legacy)
        deleteLegacy(key)
        return legacy
      },
      set: { key, value in
        storage.set(key, value)
        deleteLegacy(key)
      }
    )
  }

  static let legacyServices = ["app:no-auth", "app"]

  static func deleteLegacy(_ key: String) {
    for service in legacyServices {
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
        kSecAttrAccount as String: Data(key.utf8),
      ]
      SecItemDelete(query as CFDictionary)
    }
  }

  public static var testValue: SecureStorage { .inMemory() }
  public static var previewValue: SecureStorage { .inMemory() }
}

extension DependencyValues {
  public var secureStorage: SecureStorage {
    get { self[SecureStorage.self] }
    set { self[SecureStorage.self] = newValue }
  }
}
