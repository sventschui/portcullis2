import Foundation

/// Invite links: `https://portcullis.sventschui.ch/invite#v=1&d=<deviceId>&h=<host>:<port>
/// &a=<lanIP>:<port>&fp=<sha256 of the CA's SubjectPublicKeyInfo, base64url>&t=<token>`.
///
/// Everything sits in the fragment, which browsers never send to a server. The fingerprint is
/// what the new phone pins: whoever answers at `h` or `a` must present a certificate chain ending
/// in a CA with exactly this fingerprint, so a forged link can at most point the phone at a host
/// that then fails verification.
public struct InviteLink: Equatable, Sendable {
  public static let host = "portcullis.sventschui.ch"
  public static let path = "/invite"
  public static let version = "1"

  public let deviceId: String
  /// Addresses to try in order: the `.local` hostname first, then the LAN IP fallback.
  public let endpoints: [Endpoint]
  /// SHA-256 of the CA's SubjectPublicKeyInfo, lowercase hex.
  public let fingerprint: String
  /// 32 random bytes, base64url without padding.
  public let token: String

  public enum Problem: String, Error, Equatable, Sendable {
    case notHttps, wrongHost, wrongPath, unexpectedQuery, missingFragment, malformedFragment
    case duplicateField, unsupportedVersion, badDevice, badHost, badAddress, badFingerprint, badToken
  }

  static let uuidPattern = "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
  // swiftlint:disable:next force_try
  static let urlPattern = try! NSRegularExpression(
    pattern: #"^(https?)://([^/?#]*)([^?#]*)(\?[^#]*)?(?:#(.*))?$"#,
    options: [.caseInsensitive, .dotMatchesLineSeparators]
  )

  static func parts(_ input: String) -> [String?]? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let match = urlPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
    return (1...5).map { index in Range(match.range(at: index), in: text).map { String(text[$0]) } }
  }

  /// Strictly validates a link; anything unexpected is a problem, never a guess.
  public static func parse(_ input: String) -> Result<InviteLink, Problem> {
    guard let parts = parts(input) else { return .failure(.notHttps) }
    let (scheme, authority, path, query, fragment) = (parts[0], parts[1], parts[2], parts[3], parts[4])
    guard scheme?.lowercased() == "https" else { return .failure(.notHttps) }
    guard authority?.lowercased() == host else { return .failure(.wrongHost) }
    guard path == Self.path || path == "\(Self.path)/" else { return .failure(.wrongPath) }
    guard query == nil || query == "?" else { return .failure(.unexpectedQuery) }
    guard let fragment, !fragment.isEmpty else { return .failure(.missingFragment) }
    var fields: [String: String] = [:]
    for pair in fragment.components(separatedBy: "&") {
      guard let separator = pair.firstIndex(of: "="), separator != pair.startIndex, !pair.contains("%") else {
        return .failure(.malformedFragment)
      }
      let key = String(pair[..<separator])
      guard fields[key] == nil else { return .failure(.duplicateField) }
      fields[key] = String(pair[pair.index(after: separator)...])
    }
    guard fields["v"] == version else { return .failure(.unsupportedVersion) }
    guard let deviceId = fields["d"]?.lowercased(), Address.matches(deviceId, uuidPattern) else {
      return .failure(.badDevice)
    }
    guard let hostEndpoint = fields["h"].flatMap({ Address.parseEndpoint($0) }) else { return .failure(.badHost) }
    var endpoints = [hostEndpoint]
    if let address = fields["a"] {
      guard let endpoint = Address.parseEndpoint(address, ipOnly: true) else { return .failure(.badAddress) }
      endpoints.append(endpoint)
    }
    guard let fingerprint = fields["fp"], fingerprint.count == Encoding.base64urlLength(32),
      let fingerprintBytes = Encoding.base64urlDecode(fingerprint), fingerprintBytes.count == 32
    else { return .failure(.badFingerprint) }
    guard let token = fields["t"], token.count == Encoding.base64urlLength(32),
      Encoding.base64urlDecode(token)?.count == 32
    else { return .failure(.badToken) }
    return .success(InviteLink(deviceId: deviceId, endpoints: endpoints, fingerprint: Encoding.hex(fingerprintBytes), token: token))
  }

  /// Builds the link shared through the share sheet. Throws if the result would not parse.
  public static func build(
    deviceId: String,
    host: String,
    port: Int,
    address: Endpoint?,
    fingerprint: String,
    token: String
  ) throws -> String {
    guard let bytes = Encoding.hexDecode(fingerprint), bytes.count == 32 else {
      throw LocalizedFailure(.generic)
    }
    var parts = [
      "v=\(version)",
      "d=\(deviceId.lowercased())",
      "h=\(Endpoint(host: host, port: port).hostForURL):\(port)",
    ]
    if let address { parts.append("a=\(address.hostForURL):\(address.port)") }
    parts.append("fp=\(Encoding.base64urlEncode(bytes))")
    parts.append("t=\(token)")
    let link = "https://\(Self.host)\(Self.path)#\(parts.joined(separator: "&"))"
    guard case .success = parse(link) else { throw LocalizedFailure(.generic) }
    return link
  }

  /// True for a URL that opens the invite screen, whether or not its contents are valid.
  public static func looksLikeInvite(_ url: String) -> Bool {
    guard let parts = parts(url) else { return false }
    return parts[1]?.lowercased() == host && (parts[2] == path || parts[2] == "\(path)/")
  }
}
