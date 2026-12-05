import Foundation
import OpenAPIRuntime
import PortcullisAPI
import PortcullisDevice

/// The generated client for one server, carried over that server's `HTTPExchange`. Paired devices
/// use their pinned session (`deviceId` set); a manually entered address uses the system trust.
public final class APIClient: Sendable {
  public let origin: URL
  /// Set when requests go through the device layer's pinned trust for this device.
  public let deviceId: String?
  public let exchange: HTTPExchange
  private let client: Client
  private let unauthorizedHandler = LockedValue<(@Sendable () -> Void)?>(nil)

  public init(origin: URL, deviceId: String?, exchange: HTTPExchange, setupTicket: String? = nil, timeout: TimeInterval = 15) {
    self.origin = origin
    self.deviceId = deviceId
    self.exchange = exchange
    let handler = unauthorizedHandler
    client = Client(
      serverURL: origin.appending(path: "api/v1"),
      transport: ExchangeTransport(exchange: exchange, timeout: timeout),
      middlewares: [PortcullisMiddleware(setupTicket: setupTicket, onUnauthorized: { handler.value?() })]
    )
  }

  /// Host for display ("Sign in to portcullis.local").
  public var host: String { origin.host() ?? origin.absoluteString }

  /// Registers the handler for any 401 outside `/auth/*` (a revoked or expired session), so every
  /// screen ends the local session the same way. Login and session probes handle their own 401.
  public func onUnauthorized(_ handler: (@Sendable () -> Void)?) {
    unauthorizedHandler.value = handler
  }

  /// Runs generated operations and surfaces the underlying error (`ApiError`, `DeviceFailure`,
  /// `URLError`, `UnexpectedResponse`) instead of the runtime's wrapper.
  public func call<T: Sendable>(_ operation: @Sendable (Client) async throws -> T) async throws -> T {
    do {
      return try await operation(client)
    } catch {
      throw Self.unwrap(error)
    }
  }

  static func unwrap(_ error: Error) -> Error {
    if let error = error as? ClientError {
      return unwrap(error.underlyingError)
    }
    if error is DecodingError { return UnexpectedResponse() }
    // `throwUnexpectedResponseStatus` reports a documented but unexpected 2xx as a runtime error.
    if String(describing: type(of: error)).contains("UnexpectedResponse") { return UnexpectedResponse() }
    return error
  }

  /// JSON outside the generated client: bodies the generated types cannot express (an explicit
  /// `null` such as an indefinite override) and the setup flow's raw probes. Errors as `call`.
  public func json<T: Decodable & Sendable>(
    _ method: String,
    _ path: String,
    body: [String: Any?]? = nil,
    as type: T.Type
  ) async throws -> T {
    let data = try await send(method, path, body: body)
    do {
      return try JSONDecoder().decode(T.self, from: data)
    } catch {
      throw UnexpectedResponse()
    }
  }

  @discardableResult
  public func send(_ method: String, _ path: String, body: [String: Any?]? = nil) async throws -> Data {
    var request = URLRequest(url: try url(path), timeoutInterval: 15)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(clientHeader, forHTTPHeaderField: "X-Portcullis-Client")
    if let body {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: body.mapValues { $0 ?? NSNull() })
    }
    let (data, response) = try await exchange.send(request)
    guard (200..<300).contains(response.statusCode) else {
      if response.statusCode == 401, !path.hasPrefix("/auth/") { unauthorizedHandler.value?() }
      throw ApiError.from(status: response.statusCode, body: data, retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
    }
    return data
  }

  /// `https://host:port/api/v1<path>`; rejects anything that could leave the API.
  public func url(_ path: String) throws -> URL {
    guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains(".."),
      let url = URL(string: origin.absoluteString + "/api/v1" + path)
    else { throw UnexpectedResponse() }
    return url
  }
}

/// Origins the app accepts: HTTPS without credentials, path, query or fragment.
public enum ServerOrigin {
  public static func parse(_ value: String) throws -> URL {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let components = URLComponents(string: trimmed), components.scheme?.lowercased() == "https",
      let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
      components.path.isEmpty || components.path == "/", components.query == nil, components.fragment == nil
    else { throw LocalizedFailure(.invalidServerAddress) }
    var origin = URLComponents()
    origin.scheme = "https"
    origin.host = host.lowercased()
    origin.port = components.port == 443 ? nil : components.port
    guard let url = origin.url else { throw LocalizedFailure(.invalidServerAddress) }
    return url
  }
}

/// A mutable value shared across tasks.
public final class LockedValue<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value

  public init(_ value: Value) { stored = value }

  public var value: Value {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}
