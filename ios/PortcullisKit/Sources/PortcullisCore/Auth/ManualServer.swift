import Foundation

/// A manually entered server address ("Change server"): which origins it stands for and which of
/// them answers.
public enum ManualServer {
  /// Tried after the daemon's port when none was entered, e.g. for a reverse proxy.
  static let httpsPort = 443
  /// How long a port may stay silent while another one is still to be tried.
  static let fallbackTimeout: TimeInterval = 5
  static let timeout: TimeInterval = 15

  /// The origins to try, in order: only the entered port, or without one the daemon's port, then 443.
  public static func candidates(_ input: String) throws -> [URL] {
    guard let authority = Address.manualAuthority(input) else { throw LocalizedFailure(.invalidServerAddress) }
    let endpoints: [Endpoint]
    if let entered = Address.parseEndpoint(authority) {
      endpoints = [entered]
    } else if let daemon = Address.parseEndpoint(authority, defaultPort: Address.defaultPort) {
      endpoints = [daemon, Endpoint(host: daemon.host, port: httpsPort)]
    } else {
      throw LocalizedFailure(.invalidServerAddress)
    }
    return try endpoints.map { try ServerOrigin.parse($0.origin) }
  }

  /// A saved origin as editable text. The port is always spelled out (an origin omits 443), so
  /// connecting to the unchanged text tries that port only.
  public static func editableAddress(_ origin: URL) -> String {
    var components = URLComponents(url: origin, resolvingAgainstBaseURL: false)
    if components?.port == nil { components?.port = httpsPort }
    return components?.string ?? origin.absoluteString
  }

  /// The first origin whose `/auth/info` answers; that route is deliberately safe before login.
  /// When none does, throws the first failure, unless only a later origin got an answer from a
  /// server. Throws `CancellationError`, trying nothing further, once the calling task is cancelled.
  static func firstAnswering(_ origins: [URL], exchange: HTTPExchange) async throws -> URL {
    var failure: Error?
    for (index, origin) in origins.enumerated() {
      try Task.checkCancellation()
      let api = APIClient(
        origin: origin, deviceId: nil, exchange: exchange,
        timeout: index < origins.count - 1 ? fallbackTimeout : timeout
      )
      do {
        _ = try await api.call { try await $0.getAuthInfo().ok.body.json }
        return origin
      } catch {
        // A cancelled request fails like an unreachable server; report the cancellation instead.
        try Task.checkCancellation()
        if failure.map({ !isAnswer($0) && isAnswer(error) }) ?? true { failure = error }
      }
    }
    throw failure ?? LocalizedFailure(.invalidServerAddress)
  }

  /// Whether a server responded (with an error status or an unexpected body), as opposed to the
  /// connection failing or timing out.
  private static func isAnswer(_ error: Error) -> Bool {
    !(error is URLError)
  }
}
