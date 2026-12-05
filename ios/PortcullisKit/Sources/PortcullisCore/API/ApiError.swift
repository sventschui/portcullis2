import Foundation
import PortcullisDevice

/// A non-2xx API response. `ErrorDescription` turns it into user-facing text.
public struct ApiError: Error, Equatable, Sendable {
  public let status: Int
  /// Stable top-level `code` from the response body, when the server sent one.
  public let code: String?
  public let retryable: Bool
  /// Seconds from a `Retry-After` header, when present.
  public let retryAfterSeconds: Int?

  public init(status: Int, code: String? = nil, retryable: Bool = false, retryAfterSeconds: Int? = nil) {
    self.status = status
    self.code = code
    self.retryable = retryable
    self.retryAfterSeconds = retryAfterSeconds
  }

  /// Reads only the stable top-level `code` and `retryable` fields of the body (OpenAPI `Error`);
  /// other body content is never surfaced.
  public static func from(status: Int, body: Data, retryAfter: String? = nil) -> ApiError {
    var code: String?
    var retryable = false
    if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
      code = stableCode(object["code"])
      retryable = object["retryable"] as? Bool == true
    }
    return ApiError(status: status, code: code, retryable: retryable, retryAfterSeconds: retryAfter.flatMap { Int($0) })
  }

  static func stableCode(_ value: Any?) -> String? {
    guard let text = value as? String,
      text.range(of: "^[A-Z][A-Z0-9_]{0,63}$", options: .regularExpression) != nil
    else { return nil }
    return text
  }
}

/// A 2xx response whose body did not match the contract.
public struct UnexpectedResponse: Error, Equatable, Sendable {
  public init() {}
}

/// The stable code of any failure the flows branch on: an API `code` (or `HTTP_<status>`), a
/// device code, or `nil`.
public func errorCode(_ error: Error) -> String? {
  switch error {
  case let error as ApiError: return error.code ?? "HTTP_\(error.status)"
  case let error as DeviceFailure: return error.code
  case let error as SetupError: return error.code
  default: return nil
  }
}
