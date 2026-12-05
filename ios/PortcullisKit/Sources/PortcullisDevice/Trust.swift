import CryptoKit
import Foundation
import Security

enum TrustError: Error, Equatable {
  /// A pinned BLE key or CA changed. Never re-pinned silently.
  case identityChanged
  case invalidEndpoint
  case unknownDevice
}

/// What the phone pins per device: device ID → CA DER, CA SPKI SHA-256, BLE public key, hostname.
struct TrustRecord: Codable, Equatable {
  let deviceId: String
  let caDer: Data
  let caSpkiSha256: String
  /// Nil for devices pinned by an invite link or by connecting with an account (no BLE pairing).
  let blePublicKey: Data?
  var hostname: String
  var port: Int

  /// Builds a candidate from `endpoint.get`, checking it against the key that just completed the
  /// Noise handshake and the CA digest the Pi reported.
  static func fromEndpoint(
    deviceId: String,
    hostname: String,
    port: Int,
    caDerBase64: String,
    caSha256Hex: String,
    blePublicKeyBase64: String,
    handshakeKey: Data
  ) throws -> TrustRecord {
    guard let caDer = Data(base64Encoded: caDerBase64),
      let bleKey = Data(base64Encoded: blePublicKeyBase64),
      bleKey.count == 32,
      SecCertificateCreateWithData(nil, caDer as CFData) != nil,
      hex(SHA256.hash(data: caDer)) == caSha256Hex.lowercased(),
      (1...65535).contains(port),
      !hostname.isEmpty
    else { throw TrustError.invalidEndpoint }
    // The endpoint must name the very key this encrypted session was established with.
    guard bleKey == handshakeKey else { throw TrustError.identityChanged }
    return TrustRecord(
      deviceId: deviceId,
      caDer: caDer,
      caSpkiSha256: try spkiSha256(caDer),
      blePublicKey: bleKey,
      hostname: hostname,
      port: port
    )
  }

  /// A record from a CA that was verified some other way than BLE: the fingerprint in an invite
  /// link, or OPAQUE (the server proved it knows the CA fingerprint we observed).
  static func fromObservedCA(deviceId: String, hostname: String, port: Int, caDer: Data) throws -> TrustRecord {
    guard (1...65535).contains(port), !hostname.isEmpty, !deviceId.isEmpty else {
      throw TrustError.invalidEndpoint
    }
    return TrustRecord(
      deviceId: deviceId.lowercased(),
      caDer: caDer,
      caSpkiSha256: try spkiSha256(caDer),
      blePublicKey: nil,
      hostname: hostname,
      port: port
    )
  }

  /// Merges a candidate into the pinned record. Hostname and port may move; the CA may not, and
  /// neither may a BLE key once both sides have one. A record without a BLE key can gain one.
  static func merge(existing: TrustRecord?, candidate: TrustRecord) throws -> TrustRecord {
    guard let existing else { return candidate }
    guard existing.deviceId == candidate.deviceId,
      existing.caDer == candidate.caDer,
      existing.caSpkiSha256 == candidate.caSpkiSha256
    else { throw TrustError.identityChanged }
    if let known = existing.blePublicKey, let offered = candidate.blePublicKey, known != offered {
      throw TrustError.identityChanged
    }
    let key = existing.blePublicKey ?? candidate.blePublicKey
    var merged = TrustRecord(
      deviceId: existing.deviceId,
      caDer: existing.caDer,
      caSpkiSha256: existing.caSpkiSha256,
      blePublicKey: key,
      hostname: candidate.hostname,
      port: candidate.port
    )
    merged.hostname = candidate.hostname
    return merged
  }

  /// A handshake key must match the pinned key once one exists.
  static func checkHandshakeKey(existing: TrustRecord?, key: Data) throws {
    if let known = existing?.blePublicKey, known != key { throw TrustError.identityChanged }
  }

  var anchor: SecCertificate? {
    SecCertificateCreateWithData(nil, caDer as CFData)
  }

  static func spkiSha256(_ der: Data) throws -> String {
    guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
      let key = SecCertificateCopyKey(certificate),
      let raw = SecKeyCopyExternalRepresentation(key, nil) as Data?
    else { throw TrustError.invalidEndpoint }
    // The server's CA is ECDSA P-256 (`server/src/portcullis/tls.py`); wrap the raw point in its
    // SubjectPublicKeyInfo header so the digest matches `openssl pkey -pubin -outform der`.
    let p256Header: [UInt8] = [
      0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08, 0x2a,
      0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
    ]
    let attributes = SecKeyCopyAttributes(key) as? [String: Any]
    let isP256 =
      attributes?[kSecAttrKeyType as String] as? String == kSecAttrKeyTypeECSECPrimeRandom as String
      && raw.count == 65
    return hex(SHA256.hash(data: isP256 ? Data(p256Header) + raw : raw))
  }
}

func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
  bytes.map { String(format: "%02x", $0) }.joined()
}

/// Keychain-backed pinned device identities.
struct TrustStore {
  static let shared = TrustStore(keychain: Keychain(service: "com.sventschui.portcullis.trust"))
  let keychain: Keychain

  func record(_ deviceId: String) throws -> TrustRecord? {
    guard let data = try keychain.get(deviceId) else { return nil }
    return try JSONDecoder().decode(TrustRecord.self, from: data)
  }

  func pin(_ candidate: TrustRecord) throws -> TrustRecord {
    let merged = try TrustRecord.merge(existing: try record(candidate.deviceId), candidate: candidate)
    try keychain.set(try JSONEncoder().encode(merged), for: merged.deviceId)
    return merged
  }

  func forget(_ deviceId: String) throws {
    try keychain.delete(deviceId)
  }

  func all() throws -> [TrustRecord] {
    try keychain.all().compactMap { try? JSONDecoder().decode(TrustRecord.self, from: $0.data) }
  }
}

/// Server trust evaluation anchored to exactly one device CA.
enum TrustEvaluator {
  static func evaluate(_ trust: SecTrust, host: String, anchor: SecCertificate, at date: Date? = nil) -> Bool {
    let policy = SecPolicyCreateSSL(true, host as CFString)
    guard SecTrustSetPolicies(trust, policy) == errSecSuccess,
      SecTrustSetAnchorCertificates(trust, [anchor] as CFArray) == errSecSuccess,
      SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
      SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess
    else { return false }
    if let date, SecTrustSetVerifyDate(trust, date as CFDate) != errSecSuccess { return false }
    var error: CFError?
    return SecTrustEvaluateWithError(trust, &error)
  }
}
