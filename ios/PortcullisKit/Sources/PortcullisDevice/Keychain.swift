import CryptoKit
import Foundation
import Security

enum KeychainError: Error {
  case unexpectedStatus(OSStatus)
}

/// Generic-password items, `AfterFirstUnlockThisDeviceOnly`, never synced or backed up.
struct Keychain {
  let service: String

  func get(_ account: String) throws -> Data? {
    var query = base(account)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: AnyObject?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    return result as? Data
  }

  func set(_ data: Data, for account: String) throws {
    let update = SecItemUpdate(base(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if update == errSecSuccess { return }
    guard update == errSecItemNotFound else { throw KeychainError.unexpectedStatus(update) }
    var item = base(account)
    item[kSecValueData as String] = data
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    item[kSecAttrSynchronizable as String] = false
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
  }

  func delete(_ account: String) throws {
    let status = SecItemDelete(base(account) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw KeychainError.unexpectedStatus(status)
    }
  }

  func all() throws -> [(account: String, data: Data)] {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecReturnData as String: true,
      kSecReturnAttributes as String: true,
      kSecMatchLimit as String: kSecMatchLimitAll,
    ]
    var result: AnyObject?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return [] }
    guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    return (result as? [[String: Any]] ?? []).compactMap { item in
      guard let account = item[kSecAttrAccount as String] as? String,
        let data = item[kSecValueData as String] as? Data
      else { return nil }
      return (account, data)
    }
  }

  private func base(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }
}

/// The phone's per-Pi setup identity: a random client UUID (the prelude) and an X25519 static
/// key (Noise). Keyed by the device ID the Pi advertises; created on first use.
struct ClientIdentity {
  let clientId: UUID
  let privateKey: Curve25519.KeyAgreement.PrivateKey

  private struct Stored: Codable {
    let clientId: String
    let privateKey: Data
  }

  static let keychain = Keychain(service: "com.sventschui.portcullis.client-keys")

  static func loadOrCreate(deviceId: String, keychain: Keychain = keychain) throws -> ClientIdentity {
    if let data = try keychain.get(deviceId),
      let stored = try? JSONDecoder().decode(Stored.self, from: data),
      let clientId = UUID(uuidString: stored.clientId),
      let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: stored.privateKey)
    {
      return ClientIdentity(clientId: clientId, privateKey: key)
    }
    let identity = ClientIdentity(clientId: UUID(), privateKey: Curve25519.KeyAgreement.PrivateKey())
    let stored = Stored(clientId: identity.clientId.uuidString, privateKey: identity.privateKey.rawRepresentation)
    try keychain.set(try JSONEncoder().encode(stored), for: deviceId)
    return identity
  }

  static func delete(deviceId: String, keychain: Keychain = keychain) throws {
    try keychain.delete(deviceId)
  }
}
