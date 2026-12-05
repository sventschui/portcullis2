import Foundation
import Testing

@testable import PortcullisCore

private let fingerprintBytes = (0..<32).map { UInt8(($0 * 7 + 1) & 0xff) }
private let fingerprintHex = Encoding.hex(fingerprintBytes)
private let fingerprint = Encoding.base64urlEncode(fingerprintBytes)
private let token = Encoding.base64urlEncode((0..<32).map { UInt8(255 - $0) })
private let deviceId = "2f58a1c4-1d2e-4f00-9a7b-0c1d2e3f4a5b"
private let base = "https://portcullis.sventschui.ch/invite"
private let valid = "\(base)#v=1&d=\(deviceId)&h=portcullis-ab12.local:8443&a=192.168.1.20:8443&fp=\(fingerprint)&t=\(token)"

private func without(_ field: String) -> String {
  valid.components(separatedBy: "#")[1].components(separatedBy: "&").filter { !$0.hasPrefix("\(field)=") }.joined(separator: "&")
}

private func problem(_ link: String) -> InviteLink.Problem? {
  if case .failure(let problem) = InviteLink.parse(link) { return problem }
  return nil
}

@Suite("Invite links")
struct InviteLinkTests {
  @Test func acceptsACompleteLinkAndKeepsTheHostnameBeforeTheIPFallback() throws {
    let link = try InviteLink.parse(valid).get()
    #expect(
      link
        == InviteLink(
          deviceId: deviceId,
          endpoints: [Endpoint(host: "portcullis-ab12.local", port: 8443), Endpoint(host: "192.168.1.20", port: 8443)],
          fingerprint: fingerprintHex,
          token: token
        ))
  }

  @Test func treatsTheIPFallbackAsOptionalAndAcceptsIPv6Literals() throws {
    #expect(try InviteLink.parse("\(base)#\(without("a"))").get().endpoints == [Endpoint(host: "portcullis-ab12.local", port: 8443)])
    let v6 = try InviteLink.parse(valid.replacingOccurrences(of: "a=192.168.1.20:8443", with: "a=[fe80::1]:8443")).get()
    #expect(v6.endpoints[1] == Endpoint(host: "fe80::1", port: 8443))
  }

  @Test func isCaseInsensitiveForTheHostNameAndDeviceID() throws {
    let link = valid.replacingOccurrences(of: "portcullis.sventschui.ch", with: "Portcullis.Sventschui.CH")
      .replacingOccurrences(of: deviceId, with: deviceId.uppercased())
    #expect(try InviteLink.parse(link).get().deviceId == deviceId)
  }

  @Test(arguments: [
    (valid.replacingOccurrences(of: "https://", with: "http://"), InviteLink.Problem.notHttps),
    ("portcullis://invite#v=1", .notHttps),
    (valid.replacingOccurrences(of: "portcullis.sventschui.ch", with: "evil.example"), .wrongHost),
    (valid.replacingOccurrences(of: "portcullis.sventschui.ch", with: "portcullis.sventschui.ch.evil.example"), .wrongHost),
    (valid.replacingOccurrences(of: "https://", with: "https://user@"), .wrongHost),
    (valid.replacingOccurrences(of: ".ch/", with: ".ch:8443/"), .wrongHost),
    (valid.replacingOccurrences(of: "/invite#", with: "/connect#"), .wrongPath),
    (valid.replacingOccurrences(of: "/invite#", with: "/invite?x=1#"), .unexpectedQuery),
    (base, .missingFragment),
    ("\(base)#", .missingFragment),
    ("\(base)#v=1&oops", .malformedFragment),
    (valid.replacingOccurrences(of: "d=\(deviceId)", with: "d=%32f58a1c4"), .malformedFragment),
    ("\(valid)&fp=\(fingerprint)", .duplicateField),
    (valid.replacingOccurrences(of: "v=1", with: "v=2"), .unsupportedVersion),
    ("\(base)#\(without("v"))", .unsupportedVersion),
    ("\(base)#\(without("d"))", .badDevice),
    (valid.replacingOccurrences(of: deviceId, with: "not-a-uuid"), .badDevice),
    ("\(base)#\(without("h"))", .badHost),
    (valid.replacingOccurrences(of: "h=portcullis-ab12.local:8443", with: "h=portcullis-ab12.local"), .badHost),
    (valid.replacingOccurrences(of: "h=portcullis-ab12.local:8443", with: "h=a.local:8443/x"), .badHost),
    (valid.replacingOccurrences(of: "h=portcullis-ab12.local:8443", with: "h=a.local:70000"), .badHost),
    (valid.replacingOccurrences(of: "a=192.168.1.20:8443", with: "a=other.local:8443"), .badAddress),
    (valid.replacingOccurrences(of: "192.168.1.20", with: "192.168.1.300"), .badAddress),
    ("\(base)#\(without("fp"))", .badFingerprint),
    (valid.replacingOccurrences(of: fingerprint, with: String(fingerprint.dropFirst())), .badFingerprint),
    (valid.replacingOccurrences(of: fingerprint, with: "\(fingerprint)A"), .badFingerprint),
    (valid.replacingOccurrences(of: fingerprint, with: "\(fingerprint.prefix(42))="), .badFingerprint),
    (valid.replacingOccurrences(of: fingerprint, with: "\(fingerprint.prefix(42))+"), .badFingerprint),
    (valid.replacingOccurrences(of: fingerprint, with: fingerprintHex), .badFingerprint),
    ("\(base)#\(without("t"))", .badToken),
    (valid.replacingOccurrences(of: "t=\(token)", with: "t=abc"), .badToken),
  ])
  func rejects(link: String, expected: InviteLink.Problem) {
    #expect(problem(link) == expected)
  }

  @Test func rejectsANonCanonicalFinalBase64urlCharacter() {
    let tampered = "\(token.prefix(42))\(token.hasSuffix("A") ? "B" : "A")"
    // Only values whose spare bits are zero are canonical; one of these two must not be.
    let accepted = [token, tampered].filter { problem(valid.replacingOccurrences(of: token, with: $0)) == nil }
    #expect(accepted.count == 1)
  }

  @Test func roundTripsThroughTheParser() throws {
    let link = try InviteLink.build(
      deviceId: deviceId, host: "portcullis-ab12.local", port: 8443,
      address: Endpoint(host: "192.168.1.20", port: 8443), fingerprint: fingerprintHex, token: token
    )
    #expect(link == valid)
    #expect(try InviteLink.parse(link).get().fingerprint == fingerprintHex)
  }

  @Test func omitsTheLANFallbackWhenItIsUnknownAndBracketsIPv6() throws {
    let link = try InviteLink.build(deviceId: deviceId, host: "fe80::1", port: 9443, address: nil, fingerprint: fingerprintHex, token: token)
    #expect(link.contains("h=[fe80::1]:9443"))
    #expect(!link.contains("&a="))
  }

  @Test func refusesAFingerprintThatIsNotASHA256Digest() {
    #expect(throws: (any Error).self) {
      try InviteLink.build(deviceId: deviceId, host: "a.local", port: 8443, address: nil, fingerprint: "abcd", token: token)
    }
  }

  @Test func keepsEverythingInTheFragment() {
    #expect(valid.components(separatedBy: "#")[0] == base)
    #expect(InviteLink.looksLikeInvite(valid))
    #expect(!InviteLink.looksLikeInvite("https://portcullis.sventschui.ch/other"))
    #expect(!InviteLink.looksLikeInvite("https://example.com/invite#x"))
  }
}

@Suite("Encoding")
struct EncodingTests {
  @Test func roundTripsBytesThroughBase64urlAndHex() {
    for length in [0, 1, 2, 3, 31, 32, 33] {
      let bytes = (0..<length).map { UInt8(($0 * 37 + 11) & 0xff) }
      #expect(Encoding.base64urlDecode(Encoding.base64urlEncode(bytes)) == bytes)
      #expect(Encoding.hexDecode(Encoding.hex(bytes)) == bytes)
    }
    #expect(Encoding.base64urlEncode([0xfb, 0xff]) == "-_8")
  }

  @Test func rejectsMalformedInput() {
    #expect(Encoding.base64urlDecode("AB=") == nil)
    #expect(Encoding.base64urlDecode("A+B/") == nil)
    #expect(Encoding.base64urlDecode("A") == nil)
    #expect(Encoding.hexDecode("abc") == nil)
    #expect(Encoding.hexDecode("zz") == nil)
  }

  @Test func normalizesAFingerprintFromHexOrBase64url() {
    #expect(Encoding.normalizeFingerprint(fingerprintHex.uppercased()) == fingerprintHex)
    #expect(Encoding.normalizeFingerprint(fingerprint) == fingerprintHex)
    #expect(Encoding.normalizeFingerprint("abcd") == nil)
  }

  @Test func uuidV7HasTheVersionAndVariantBits() {
    let key = IdempotencyKeys.uuidV7(millis: 0x0190_1234_5678, random: Array(repeating: 0xff, count: 10))
    #expect(key == "01901234-5678-7fff-bfff-ffffffffffff")
  }
}

@Suite("Addresses")
struct AddressTests {
  @Test func parsesHostPortAndBracketedIPv6() {
    #expect(Address.parseEndpoint("Portcullis-AB12.local:8443") == Endpoint(host: "portcullis-ab12.local", port: 8443))
    #expect(Address.parseEndpoint("[fe80::1]:8443") == Endpoint(host: "fe80::1", port: 8443))
    #expect(Address.parseEndpoint("192.168.1.2") == nil)
    #expect(Address.parseEndpoint("192.168.1.2", defaultPort: 8443) == Endpoint(host: "192.168.1.2", port: 8443))
    #expect(Address.parseEndpoint("a.local:0") == nil)
    #expect(Address.parseEndpoint("a.local:65536") == nil)
    #expect(Address.parseEndpoint("a.local:80a") == nil)
    #expect(Address.parseEndpoint("[fe80::1") == nil)
    #expect(Address.parseEndpoint("-bad.local:8443") == nil)
    #expect(Address.parseEndpoint("12345:8443") == nil)
    #expect(Address.isIPv6("::1"))
    #expect(!Address.isIPv6("1::2::3"))
  }

  @Test func parsesManualEntryWithADefaultPortAndRejectsEverythingElse() {
    #expect(Address.parseManual(" portcullis.local ") == Endpoint(host: "portcullis.local", port: 8443))
    #expect(Address.parseManual("https://192.168.1.20:9443/") == Endpoint(host: "192.168.1.20", port: 9443))
    #expect(Address.parseManual("http://portcullis.local") == nil)
    #expect(Address.parseManual("https://user@portcullis.local") == nil)
    #expect(Address.parseManual("portcullis.local/path") == nil)
    #expect(Address.parseManual("") == nil)
  }

  @Test func formatsOrigins() {
    #expect(Endpoint(host: "fe80::1", port: 8443).origin == "https://[fe80::1]:8443")
    #expect(Endpoint(host: "a.local", port: 8443).origin == "https://a.local:8443")
  }
}
