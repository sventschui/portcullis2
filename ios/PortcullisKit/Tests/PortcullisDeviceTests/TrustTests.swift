import CryptoKit
import Security
import XCTest

@testable import PortcullisDevice

/// Trust-evaluation matrix for the pinned-CA URLSession delegate and the pinning rules.
final class TrustTests: XCTestCase {
  private var fixture: [String: Any] = [:]
  private var host = ""
  private var verifyDate = Date()

  override func setUpWithError() throws {
    fixture = try Fixtures.local("trust-matrix.json")
    host = try XCTUnwrap(fixture["host"] as? String)
    verifyDate = try XCTUnwrap(ISO8601DateFormatter().date(from: try XCTUnwrap(fixture["verify_date"] as? String)))
  }

  private func certificate(_ name: String) throws -> SecCertificate {
    let der = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(fixture[name] as? String)))
    return try XCTUnwrap(SecCertificateCreateWithData(nil, der as CFData))
  }

  private func evaluate(leaf: String, host: String? = nil, anchor: String = "ca_der_b64", at date: Date? = nil)
    throws -> Bool
  {
    var trust: SecTrust?
    let status = SecTrustCreateWithCertificates(
      [try certificate(leaf)] as CFArray,
      SecPolicyCreateBasicX509(),
      &trust
    )
    XCTAssertEqual(status, errSecSuccess)
    return TrustEvaluator.evaluate(
      try XCTUnwrap(trust),
      host: host ?? self.host,
      anchor: try certificate(anchor),
      at: date ?? verifyDate
    )
  }

  func testValidLeafFromPinnedCA() throws {
    XCTAssertTrue(try evaluate(leaf: "valid_leaf_der_b64"))
  }

  func testWrongHostIsRejected() throws {
    XCTAssertFalse(try evaluate(leaf: "valid_leaf_der_b64", host: "portcullis-0000000000.local"))
  }

  func testWrongSanIsRejected() throws {
    XCTAssertFalse(try evaluate(leaf: "wrong_san_leaf_der_b64"))
  }

  func testExpiredLeafIsRejected() throws {
    XCTAssertFalse(try evaluate(leaf: "expired_leaf_der_b64"))
  }

  func testLeafBeforeValidityIsRejected() throws {
    XCTAssertFalse(try evaluate(leaf: "valid_leaf_der_b64", at: Date(timeIntervalSince1970: 1_700_000_000)))
  }

  func testLeafFromForeignCAIsRejected() throws {
    XCTAssertFalse(try evaluate(leaf: "foreign_leaf_der_b64"))
  }

  func testValidLeafIsRejectedUnderAnotherAnchor() throws {
    XCTAssertFalse(try evaluate(leaf: "valid_leaf_der_b64", anchor: "foreign_ca_der_b64"))
  }

  func testCaCertificateIsNotAServerCertificate() throws {
    XCTAssertFalse(try evaluate(leaf: "ca_der_b64"))
  }

  // MARK: Pinning rules

  private func candidate(key: Data, handshake: Data? = nil, ca: String = "ca_der_b64") throws -> TrustRecord {
    let caDer = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(fixture[ca] as? String)))
    return try TrustRecord.fromEndpoint(
      deviceId: "2f58a1c4-1d2e-4f00-9a7b-0c1d2e3f4a5b",
      hostname: host,
      port: 8443,
      caDerBase64: caDer.base64EncodedString(),
      caSha256Hex: Data(SHA256Digest(caDer)).hexString,
      blePublicKeyBase64: key.base64EncodedString(),
      handshakeKey: handshake ?? key
    )
  }

  func testEndpointDigestsMatchServerProfile() throws {
    let record = try candidate(key: Data(repeating: 1, count: 32))
    XCTAssertEqual(record.caSpkiSha256, fixture["ca_spki_sha256"] as? String)
    XCTAssertEqual(Data(SHA256Digest(record.caDer)).hexString, fixture["ca_sha256"] as? String)
  }

  func testEndpointMustNameTheHandshakeKey() throws {
    XCTAssertThrowsError(try candidate(key: Data(repeating: 1, count: 32), handshake: Data(repeating: 2, count: 32))) {
      XCTAssertEqual($0 as? TrustError, .identityChanged)
    }
  }

  func testEndpointWithWrongCaDigestIsInvalid() throws {
    XCTAssertThrowsError(
      try TrustRecord.fromEndpoint(
        deviceId: "d",
        hostname: host,
        port: 8443,
        caDerBase64: try XCTUnwrap(fixture["ca_der_b64"] as? String),
        caSha256Hex: String(repeating: "0", count: 64),
        blePublicKeyBase64: Data(repeating: 1, count: 32).base64EncodedString(),
        handshakeKey: Data(repeating: 1, count: 32)
      )
    ) { XCTAssertEqual($0 as? TrustError, .invalidEndpoint) }
  }

  func testChangedKeyOrCaIsNeverRepinned() throws {
    let pinned = try candidate(key: Data(repeating: 1, count: 32))
    XCTAssertThrowsError(try TrustRecord.merge(existing: pinned, candidate: try candidate(key: Data(repeating: 2, count: 32)))) {
      XCTAssertEqual($0 as? TrustError, .identityChanged)
    }
    XCTAssertThrowsError(
      try TrustRecord.merge(existing: pinned, candidate: try candidate(key: Data(repeating: 1, count: 32), ca: "foreign_ca_der_b64"))
    ) { XCTAssertEqual($0 as? TrustError, .identityChanged) }
    XCTAssertThrowsError(try TrustRecord.checkHandshakeKey(existing: pinned, key: Data(repeating: 3, count: 32))) {
      XCTAssertEqual($0 as? TrustError, .identityChanged)
    }
    XCTAssertNoThrow(try TrustRecord.checkHandshakeKey(existing: pinned, key: Data(repeating: 1, count: 32)))
    XCTAssertNoThrow(try TrustRecord.checkHandshakeKey(existing: nil, key: Data(repeating: 3, count: 32)))
  }

  func testHostnameMayMove() throws {
    let pinned = try candidate(key: Data(repeating: 1, count: 32))
    var moved = pinned
    moved.hostname = "portcullis-2f58a1c41d-2.local"
    XCTAssertEqual(try TrustRecord.merge(existing: pinned, candidate: moved).hostname, moved.hostname)
  }

  func testSharedInfoFixtures() throws {
    let fixtures = try Fixtures.shared("info.json")
    let valid = try XCTUnwrap(fixtures["valid"] as? [[String: Any]])
    XCTAssertFalse(valid.isEmpty)
    for fixture in valid {
      let info = try DeviceInfo.parse(Data(try XCTUnwrap(fixture["utf8"] as? String).utf8))
      XCTAssertFalse(info.owned)
    }
    let open = try DeviceInfo.parse(Data(try XCTUnwrap(valid[0]["utf8"] as? String).utf8))
    XCTAssertEqual(open.deviceId.uuidString.lowercased(), "0199d0a4-5b6c-7d8e-9f00-112233445566")
    XCTAssertEqual(open.windowId?.uuidString.lowercased(), "0199d0a4-6000-7000-8000-aabbccddeeff")
    XCTAssertEqual(open.admissionRemainingSeconds, 287)
    XCTAssertNil(try DeviceInfo.parse(Data(try XCTUnwrap(valid[1]["utf8"] as? String).utf8)).windowId)
    for invalid in try XCTUnwrap(fixtures["invalid"] as? [String]) {
      XCTAssertThrowsError(try DeviceInfo.parse(Data(invalid.utf8)), invalid)
    }
    // A later major version or a malformed window is rejected even with a valid device ID.
    XCTAssertThrowsError(
      try DeviceInfo.parse(
        Data(
          #"{"protocol_major":2,"device_id":"0199d0a4-5b6c-7d8e-9f00-112233445566","window_id":null,"owned":false,"admission_remaining_seconds":0}"#
            .utf8)))
    XCTAssertThrowsError(
      try DeviceInfo.parse(
        Data(
          #"{"protocol_major":1,"device_id":"0199d0a4-5b6c-7d8e-9f00-112233445566","window_id":"x","owned":false,"admission_remaining_seconds":0}"#
            .utf8)))
    XCTAssertThrowsError(try DeviceInfo.parse(Data("not json".utf8)))
  }
}

private func SHA256Digest(_ data: Data) -> [UInt8] {
  Array(SHA256.hash(data: data))
}
