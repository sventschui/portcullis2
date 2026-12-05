import Foundation

/// JSON over connections the invite and connect flows make before a device is the app's
/// destination: the pinned session of a just-pinned device, or an observed (not yet trusted) one.
enum TrustHTTP {
  static func request(_ url: String, method: String, body: Encodable?) throws -> URLRequest {
    guard let target = URL(string: url) else { throw UnexpectedResponse() }
    var request = URLRequest(url: target, timeoutInterval: 15)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(clientHeader, forHTTPHeaderField: "X-Portcullis-Client")
    if let body { request.httpBody = try JSONEncoder().encode(body) }
    return request
  }

  static func decode<T: Decodable>(_ status: Int, _ body: Data, as type: T.Type) throws -> T {
    guard (200..<300).contains(status) else {
      // Only the stable `code` and `retryable` fields of the body are ever read.
      throw ApiError.from(status: status, body: body)
    }
    do {
      // A 204 has no body; `Ignored` accepts it like an empty object.
      return try JSONDecoder().decode(T.self, from: body.isEmpty ? Data("{}".utf8) : body)
    } catch {
      throw UnexpectedResponse()
    }
  }

  /// JSON over the pinned connection to a known device. Throws `ApiError` for non-2xx answers.
  static func pinned<T: Decodable>(
    _ device: DeviceClient,
    deviceId: String,
    origin: String,
    path: String,
    body: Encodable? = nil,
    method: String = "POST",
    as type: T.Type
  ) async throws -> T {
    let (data, response) = try await device.fetch(deviceId, try request("\(origin)/api/v1\(path)", method: method, body: body))
    return try decode(response.statusCode, data, as: type)
  }

  /// JSON over an observed (not yet trusted) connection; returns the fingerprint it presented.
  static func observed<T: Decodable>(
    _ device: DeviceClient,
    origin: String,
    path: String,
    body: Encodable? = nil,
    method: String = "POST",
    as type: T.Type
  ) async throws -> (data: T, fingerprint: String) {
    let response = try await device.observeFetch(try request("\(origin)/api/v1\(path)", method: method, body: body))
    return (try decode(response.status, response.body, as: type), response.caFingerprint.lowercased())
  }
}

/// A body-less 2xx answer.
struct Ignored: Decodable {
  init(from decoder: Decoder) throws {}
}
