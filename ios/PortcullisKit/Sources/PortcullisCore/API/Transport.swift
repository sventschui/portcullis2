import Dependencies
import Foundation
import HTTPTypes
import OpenAPIRuntime
import PortcullisDevice

/// One HTTPS exchange. The app has three: the pinned session of a paired device, the system trust
/// store (manually entered address), and tests.
public protocol HTTPExchange: Sendable {
  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Every request through a device's pinned-CA session and its own cookie jar.
public struct PinnedExchange: HTTPExchange {
  public let deviceId: String
  let device: DeviceClient

  public init(deviceId: String, device: DeviceClient) {
    self.deviceId = deviceId
    self.device = device
  }

  public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    try await device.fetch(deviceId, request)
  }
}

/// A manually entered address without a device ID: the system trust store (a CA profile installed
/// on the phone) and Foundation's shared cookie storage. Redirects are refused.
public final class SystemExchange: NSObject, HTTPExchange, URLSessionTaskDelegate, @unchecked Sendable {
  private lazy var session: URLSession = {
    let configuration = URLSessionConfiguration.default
    configuration.httpCookieStorage = .shared
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.waitsForConnectivity = false
    return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
  }()

  public static let shared = SystemExchange()

  public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw UnexpectedResponse() }
    return (data, http)
  }

  public func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    nil
  }

  /// Drops the session cookie of `origin` from the shared store.
  public static func clearSessionCookie(origin: URL) {
    let storage = HTTPCookieStorage.shared
    for cookie in storage.cookies(for: origin) ?? [] where cookie.name == "portcullis_session" {
      storage.deleteCookie(cookie)
    }
  }
}

/// The exchange for manually entered addresses; tests replace it.
private enum SystemExchangeKey: DependencyKey {
  static var liveValue: any HTTPExchange { SystemExchange.shared }
}

extension DependencyValues {
  var systemExchange: any HTTPExchange {
    get { self[SystemExchangeKey.self] }
    set { self[SystemExchangeKey.self] = newValue }
  }
}

/// Adapts an `HTTPExchange` to swift-openapi-runtime.
struct ExchangeTransport: ClientTransport {
  let exchange: HTTPExchange
  var timeout: TimeInterval = 15

  func send(
    _ request: HTTPRequest,
    body: HTTPBody?,
    baseURL: URL,
    operationID: String
  ) async throws -> (HTTPResponse, HTTPBody?) {
    guard let path = request.path, let url = URL(string: baseURL.absoluteString + path) else {
      throw UnexpectedResponse()
    }
    var urlRequest = URLRequest(url: url, timeoutInterval: timeout)
    urlRequest.httpMethod = request.method.rawValue
    for field in request.headerFields {
      urlRequest.addValue(field.value, forHTTPHeaderField: field.name.rawName)
    }
    if let body {
      urlRequest.httpBody = try await Data(collecting: body, upTo: 64 * 1024)
    }
    let (data, response) = try await exchange.send(urlRequest)
    var fields = HTTPFields()
    for (key, value) in response.allHeaderFields {
      guard let key = key as? String, let name = HTTPField.Name(key), key.lowercased() != "set-cookie" else { continue }
      fields.append(HTTPField(name: name, value: "\(value)"))
    }
    let status = HTTPResponse.Status(code: response.statusCode)
    let body = (200..<300).contains(response.statusCode) ? DisplayValues.sanitize(data, path: path) : data
    return (HTTPResponse(status: status, headerFields: fields), body.isEmpty ? nil : HTTPBody(body))
  }
}

/// Adds the client header (and a setup ticket when given) and turns every non-2xx response into
/// an `ApiError`, so call sites only unwrap the success case of the generated output.
struct PortcullisMiddleware: ClientMiddleware {
  let setupTicket: String?
  let onUnauthorized: @Sendable () -> Void

  func intercept(
    _ request: HTTPRequest,
    body: HTTPBody?,
    baseURL: URL,
    operationID: String,
    next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
  ) async throws -> (HTTPResponse, HTTPBody?) {
    var request = request
    // Required on mutations by the contract (CSRF protection); harmless on reads.
    request.headerFields[HTTPField.Name("X-Portcullis-Client")!] = clientHeader
    if let setupTicket {
      request.headerFields[.authorization] = "Setup \(setupTicket)"
    }
    let (response, responseBody) = try await next(request, body, baseURL)
    guard (200..<300).contains(response.status.code) else {
      var data = Data()
      if let responseBody { data = try await Data(collecting: responseBody, upTo: 64 * 1024) }
      // Any 401 outside `/auth/*` is a revoked or expired session, wherever the call came from.
      if response.status.code == 401, !(request.path ?? "").hasPrefix("/auth/") {
        onUnauthorized()
      }
      throw ApiError.from(
        status: response.status.code,
        body: data,
        retryAfter: response.headerFields[.retryAfter]
      )
    }
    return (response, responseBody)
  }
}

/// The value of the required `X-Portcullis-Client` header.
public let clientHeader = "ios"
