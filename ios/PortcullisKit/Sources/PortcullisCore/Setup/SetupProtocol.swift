import Foundation

// Client side of the frozen BLE setup contract (`api/ble-setup-v1.md`,
// `api/ble-setup-v1.schema.json`). Tests check these types against the shared fixtures.

public enum SetupOperation: String, CaseIterable, Sendable {
  case sessionOpen = "session.open"
  case setupStatus = "setup.status"
  case clockSet = "clock.set"
  case wifiScan = "wifi.scan"
  case wifiConfigure = "wifi.configure"
  case operationGet = "operation.get"
  case wifiRollback = "wifi.rollback"
  case endpointGet = "endpoint.get"
  case claimTicket = "claim.ticket"
  case sessionCancel = "session.cancel"
}

public enum OperationState: String, Codable, Equatable, Sendable {
  case pending = "PENDING"
  case linkConnected = "LINK_CONNECTED"
  case addressReady = "ADDRESS_READY"
  case apiReady = "API_READY"
  case committed = "COMMITTED"
  case failed = "FAILED"
  case rolledBack = "ROLLED_BACK"
}

public struct WifiNetwork: Codable, Equatable, Hashable, Sendable {
  public let ssid: String
  public let signal: Double
  public let security: String

  public init(ssid: String, signal: Double, security: String) {
    self.ssid = ssid
    self.signal = signal
    self.security = security
  }
}

public struct SessionOpenResult: Decodable, Equatable, Sendable {
  public let device_id: String
  public let hostname: String
  public let owned: Bool
  public let revision: Int
  public let admission_remaining_seconds: Int
  public let lease_id: String
}

public struct WifiScanResult: Decodable, Equatable, Sendable {
  public let networks: [WifiNetwork]
}

public struct OperationResult: Decodable, Equatable, Sendable {
  public let operation_id: String
  public let state: OperationState
  public let error_code: String?
}

/// The network the Pi is already on.
public struct OnlineNetwork: Decodable, Equatable, Sendable {
  public enum Kind: String, Decodable, Sendable { case ethernet, wifi }
  public let kind: Kind
  public let ssid: String?

  public init(kind: Kind, ssid: String?) {
    self.kind = kind
    self.ssid = ssid
  }
}

public struct EndpointResult: Decodable, Equatable, Sendable {
  public let hostname: String
  public let port: Int
  public let addresses: [String]
  public let ca_der_b64: String
  public let ca_sha256: String
  public let ble_public_key_b64: String
  /// Left out by older firmware (`hasConnection == false`); null while the Pi is offline.
  public let connection: OnlineNetwork?
  public let hasConnection: Bool

  enum CodingKeys: String, CodingKey {
    case hostname, port, addresses, ca_der_b64, ca_sha256, ble_public_key_b64, connection
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    hostname = try container.decode(String.self, forKey: .hostname)
    port = try container.decode(Int.self, forKey: .port)
    addresses = try container.decode([String].self, forKey: .addresses)
    ca_der_b64 = try container.decode(String.self, forKey: .ca_der_b64)
    ca_sha256 = try container.decode(String.self, forKey: .ca_sha256)
    ble_public_key_b64 = try container.decode(String.self, forKey: .ble_public_key_b64)
    hasConnection = container.contains(.connection)
    connection = try container.decodeIfPresent(OnlineNetwork.self, forKey: .connection)
  }

  /// What `endpoint.get` says about the Pi's network; without `connection`, any address means a cable.
  public var onlineNetwork: OnlineNetwork? {
    if hasConnection { return connection }
    return addresses.isEmpty ? nil : OnlineNetwork(kind: .ethernet, ssid: nil)
  }

  func validated() throws -> EndpointResult {
    guard !hostname.isEmpty, (1...65535).contains(port), !ca_der_b64.isEmpty, !ble_public_key_b64.isEmpty,
      Address.matches(ca_sha256, "^[0-9a-f]{64}$")
    else { throw SetupError(code: "INVALID_RESPONSE") }
    return self
  }
}

public struct ClaimTicketResult: Decodable, Equatable, Sendable {
  public let ticket: String
  public let device_id: String
  public let hostname: String
}

public struct EmptyResult: Decodable, Equatable, Sendable {}

/// A setup failure with a stable contract code (or a native transport code).
public struct SetupError: Error, Equatable, Sendable {
  public let code: String
  public let retryable: Bool

  public init(code: String, retryable: Bool = false) {
    self.code = code
    self.retryable = retryable
  }
}

public enum SetupProtocol {
  static let identifierPattern = "^[A-Za-z0-9_.:-]{1,64}$"

  /// The request envelope (`request` in the schema). `payload` must already be valid for `operation`.
  public static func envelope(
    operation: SetupOperation,
    requestId: String,
    operationId: String? = nil,
    payload: [String: Any] = [:]
  ) throws -> String {
    var object: [String: Any] = ["v": 1, "request_id": requestId, "operation": operation.rawValue, "payload": payload]
    if let operationId { object["operation_id"] = operationId }
    return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
  }

  /// Validates a raw response for the request it answers and returns its payload. Protocol
  /// failures surface as `SetupError`, so callers only branch on codes.
  public static func parse<T: Decodable>(
    _ raw: String,
    operation: SetupOperation,
    requestId: String? = nil,
    as type: T.Type
  ) throws -> T {
    let allowed: Set<String> = ["v", "request_id", "operation_id", "operation", "ok", "payload", "error"]
    guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
      Set(object.keys).isSubset(of: allowed),
      object["v"] == nil || (object["v"] as? Int) == 1,
      let responseRequestId = object["request_id"] as? String,
      let responseOperation = object["operation"] as? String,
      let ok = object["ok"] as? Bool
    else { throw SetupError(code: "INVALID_RESPONSE") }
    if !ok {
      let error = object["error"] as? [String: Any]
      guard let error, Set(error.keys).isSubset(of: ["code", "retryable"]) else {
        throw SetupError(code: "INVALID_RESPONSE")
      }
      throw SetupError(code: error["code"] as? String ?? "INVALID_RESPONSE", retryable: error["retryable"] as? Bool ?? false)
    }
    guard responseOperation == operation.rawValue, requestId == nil || responseRequestId == requestId else {
      throw SetupError(code: "INVALID_RESPONSE")
    }
    let payload = object["payload"] as? [String: Any] ?? [:]
    do {
      return try JSONDecoder().decode(T.self, from: try JSONSerialization.data(withJSONObject: payload))
    } catch {
      throw SetupError(code: "INVALID_RESPONSE")
    }
  }

  /// Wi-Fi networks to show: strongest per SSID, hidden (empty) names dropped.
  public static func visibleNetworks(_ networks: [WifiNetwork]) -> [WifiNetwork] {
    var best: [String: WifiNetwork] = [:]
    var order: [String] = []
    for network in networks where !network.ssid.trimmingCharacters(in: .whitespaces).isEmpty {
      if let current = best[network.ssid] {
        if network.signal > current.signal { best[network.ssid] = network }
      } else {
        best[network.ssid] = network
        order.append(network.ssid)
      }
    }
    // Stable for equal signals, like the insertion-ordered Map it replaces.
    return order.compactMap { best[$0] }.enumerated()
      .sorted { $0.element.signal != $1.element.signal ? $0.element.signal > $1.element.signal : $0.offset < $1.offset }
      .map(\.element)
  }

  public static func isOpenNetwork(_ security: String) -> Bool {
    let value = security.trimmingCharacters(in: .whitespaces).lowercased()
    return value.isEmpty || value == "open"
  }

  /// WEP and enterprise networks cannot be configured (`UNSUPPORTED_SECURITY`).
  public static func isSupportedNetwork(_ security: String) -> Bool {
    !["wep", "enterprise"].contains(security.trimmingCharacters(in: .whitespaces).lowercased())
  }

  /// Key under `setup.wifi.securityLabel`, or nil to show the raw value.
  public static func securityKey(_ security: String) -> String? {
    let key = security.trimmingCharacters(in: .whitespaces).lowercased()
    return ["open", "wep", "wpa2", "wpa3", "enterprise"].contains(key) ? key : nil
  }

  /// Key under `setup.wifi.signal`. `signal` is 0–100 percent.
  public static func signalKey(_ network: WifiNetwork) -> String {
    if !isSupportedNetwork(network.security) { return "unsupported" }
    return network.signal >= 67 ? "strong" : network.signal >= 34 ? "medium" : "weak"
  }

  /// Key under `setup.network.failure` for a failed join; only WRONG_PASSWORD blames the password.
  public static func networkFailureKey(_ code: String?) -> String {
    switch code {
    case "WRONG_PASSWORD": return "wrongPassword"
    case "NETWORK_NOT_FOUND": return "notFound"
    case "ASSOCIATION_FAILED", "ASSOCIATION_TIMEOUT": return "association"
    case "ADDRESS_FAILED", "ADDRESS_TIMEOUT": return "address"
    case "UNSUPPORTED_SECURITY": return "unsupported"
    case "WIFI_UNAVAILABLE": return "noWifi"
    case "NETWORK_HELPER_UNAVAILABLE", "NETWORK_TIMEOUT", "NETWORK_ERROR", "TIMEOUT": return "internal"
    case "NETWORK_UNREACHABLE", "NOT_DISCOVERED": return "unreachable"
    default: return "generic"
    }
  }
}
