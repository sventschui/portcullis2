import XCTest

@testable import PortcullisDevice

/// The OPAQUE client on top of the vendored libopaque. The Python <-> Swift round trip against the
/// server's records runs on macOS (`server/tests/interop/test_swift_interop.py`); these tests cover
/// the parts that must hold on the device itself.
final class OpaqueTests: XCTestCase {
  private let deviceId = "2f58a1c4-1d2e-4f00-9a7b-0c1d2e3f4a5b"
  private let fingerprint = Data((1...32).map { UInt8($0) })

  func testContextIsPrefixDeviceAndFingerprint() throws {
    let context = try Opaque.context(deviceId: deviceId, fingerprint: fingerprint)
    XCTAssertEqual(context, Data("portcullis/connect/v1".utf8) + Data(deviceId.utf8) + fingerprint)
    XCTAssertThrowsError(try Opaque.context(deviceId: deviceId, fingerprint: Data(count: 31)))
  }

  func testIdentityMatchesTheServersNormalization() {
    XCTAssertEqual(Opaque.identity("  Alice "), "alice")
    XCTAssertEqual(Opaque.identity("JÜRGEN"), Opaque.identity("jürgen"))
    XCTAssertEqual(Opaque.identity("\u{FF21}lice"), "alice")
  }

  func testStartProducesAFreshKE1WithTheDocumentedSize() throws {
    let first = try Opaque.start(password: "correct horse battery staple")
    let second = try Opaque.start(password: "correct horse battery staple")
    XCTAssertEqual(first.ke1.count, 96)
    XCTAssertNotEqual(first.ke1, second.ke1)
    XCTAssertThrowsError(try Opaque.start(password: ""))
  }

  func testAKE2ThatDoesNotVerifyFailsAndProducesNoKE3() throws {
    let start = try Opaque.start(password: "correct horse battery staple")
    XCTAssertThrowsError(
      try Opaque.finish(
        state: start.state, ke2: Data(repeating: 7, count: 320), username: "alice", deviceId: deviceId,
        fingerprint: fingerprint)
    ) { XCTAssertEqual($0 as? Opaque.Failure, .verificationFailed) }
    XCTAssertThrowsError(
      try Opaque.finish(
        state: start.state, ke2: Data(count: 10), username: "alice", deviceId: deviceId, fingerprint: fingerprint)
    ) { XCTAssertEqual($0 as? Opaque.Failure, .invalidInput) }
  }

  func testLoginHandlesWorkOnce() throws {
    let logins = OpaqueLogins()
    let handle = logins.store(Data([1, 2, 3]))
    XCTAssertEqual(logins.take(handle), Data([1, 2, 3]))
    XCTAssertNil(logins.take(handle))
    let kept = (0..<10).map { logins.store(Data([UInt8($0)])) }
    XCTAssertNil(logins.take(kept[0]))  // the oldest were dropped beyond the capacity
    XCTAssertNotNil(logins.take(kept[9]))
  }

  func testBase64urlHelpers() {
    let data = Data([0xfb, 0xff, 0x01])
    XCTAssertEqual(base64url(data), "-_8B")
    XCTAssertEqual(fromBase64url("-_8B"), data)
    XCTAssertNil(fromBase64url("a+b/"))
    XCTAssertNil(Data(hexOrNil: "abc"))
  }

  func testPinnedRecordsWithoutABleKeyKeepTheirCaAndMayGainAKey() throws {
    let fixture = try Fixtures.local("trust-matrix.json")
    let ca = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(fixture["ca_der_b64"] as? String)))
    let foreign = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(fixture["foreign_ca_der_b64"] as? String)))
    let observed = try TrustRecord.fromObservedCA(deviceId: deviceId.uppercased(), hostname: "a.local", port: 8443, caDer: ca)
    XCTAssertNil(observed.blePublicKey)
    XCTAssertEqual(observed.deviceId, deviceId)
    XCTAssertEqual(observed.caSpkiSha256, fixture["ca_spki_sha256"] as? String)

    let moved = try TrustRecord.fromObservedCA(deviceId: deviceId, hostname: "b.local", port: 9443, caDer: ca)
    let merged = try TrustRecord.merge(existing: observed, candidate: moved)
    XCTAssertEqual(merged.hostname, "b.local")
    XCTAssertEqual(merged.port, 9443)

    let other = try TrustRecord.fromObservedCA(deviceId: deviceId, hostname: "a.local", port: 8443, caDer: foreign)
    XCTAssertThrowsError(try TrustRecord.merge(existing: observed, candidate: other)) {
      XCTAssertEqual($0 as? TrustError, .identityChanged)
    }
    XCTAssertNoThrow(try TrustRecord.checkHandshakeKey(existing: observed, key: Data(repeating: 3, count: 32)))
  }
}
