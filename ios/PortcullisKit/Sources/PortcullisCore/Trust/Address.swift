import Foundation

/// Host and port shared by invite links, Bonjour results and manual entry.
public struct Endpoint: Equatable, Hashable, Sendable {
  public let host: String
  public let port: Int

  public init(host: String, port: Int) {
    self.host = host
    self.port = port
  }

  /// Host as it appears in a URL (IPv6 literals in brackets).
  public var hostForURL: String { Address.isIPv6(host) ? "[\(host)]" : host }

  public var origin: String { "https://\(hostForURL):\(port)" }
}

public enum Address {
  public static let defaultPort = 8443

  static let hostnamePattern =
    #"^(?=.{1,253}$)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*$"#
  static let ipv4Pattern =
    #"^(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?:\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3}$"#

  public static func isIPv4(_ value: String) -> Bool { matches(value, ipv4Pattern) }

  /// Loose IPv6 literal check (colon-hex groups, at most one `::`); the OS parses it for real.
  public static func isIPv6(_ value: String) -> Bool {
    guard matches(value, "^[0-9a-fA-F:.]+$"), value.contains(":"),
      value.components(separatedBy: "::").count <= 2
    else { return false }
    let groups = value.components(separatedBy: ":")
    return groups.count >= 3 && groups.count <= 8 && groups.allSatisfy { $0.count <= 4 || isIPv4($0) }
  }

  public static func isHostname(_ value: String) -> Bool {
    matches(value, hostnamePattern) && !matches(value, #"^\d+$"#)
  }

  static func port(_ text: String) -> Int? {
    guard matches(text, #"^\d{1,5}$"#), let port = Int(text), (1...65535).contains(port) else { return nil }
    return port
  }

  /// Parses `host:port` or `[v6]:port`. The port is required unless `defaultPort` is given.
  /// Hostnames are lower-cased; no scheme, credentials, path or whitespace is accepted.
  public static func parseEndpoint(_ value: String, defaultPort: Int? = nil, ipOnly: Bool = false) -> Endpoint? {
    var host: String
    var portText: String?
    if value.hasPrefix("[") {
      guard let end = value.firstIndex(of: "]") else { return nil }
      host = String(value[value.index(after: value.startIndex)..<end])
      let rest = String(value[value.index(after: end)...])
      guard rest.isEmpty || rest.hasPrefix(":") else { return nil }
      portText = rest.isEmpty ? nil : String(rest.dropFirst())
      guard isIPv6(host) else { return nil }
    } else {
      if let colon = value.lastIndex(of: ":") {
        host = String(value[..<colon])
        portText = String(value[value.index(after: colon)...])
      } else {
        host = value
      }
      host = host.lowercased()
      guard isIPv4(host) || (!ipOnly && isHostname(host)) else { return nil }
    }
    let port = portText.map { Self.port($0) } ?? defaultPort
    guard let port else { return nil }
    return Endpoint(host: host, port: port)
  }

  /// Manual entry on the connect screen: `portcullis-ab12.local`, `192.168.1.20:8443` or a pasted
  /// `https://…` origin. Anything with credentials, a path, a query or another scheme is refused.
  public static func parseManual(_ input: String) -> Endpoint? {
    manualAuthority(input).flatMap { parseEndpoint($0, defaultPort: Address.defaultPort) }
  }

  /// The `host[:port]` part of a manual entry, not yet validated as an endpoint.
  static func manualAuthority(_ input: String) -> String? {
    var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    if text.lowercased().hasPrefix("https://") { text.removeFirst("https://".count) }
    if text.hasSuffix("/") { text.removeLast() }
    guard !matches(text, #"[\s/?#@\\]"#) else { return nil }
    return text
  }

  static func matches(_ value: String, _ pattern: String) -> Bool {
    value.range(of: pattern, options: .regularExpression) != nil
  }
}
