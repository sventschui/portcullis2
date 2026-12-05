import Foundation
import PortcullisAPI

/// Display-only enum fields tolerate values this build does not know: they become `unknown` (or
/// are dropped when optional) instead of failing the whole payload. Values that drive control
/// logic (automation mode, physical state, …) stay strict.
enum DisplayValues {
  struct Rule {
    let path: [String]
    let allowed: Set<String>
    /// Replacement for an unknown value; nil removes the (optional) field.
    let fallback: String?
  }

  static func values<E: CaseIterable & RawRepresentable>(_ type: E.Type) -> Set<String> where E.RawValue == String {
    Set(type.allCases.map(\.rawValue))
  }

  static let status: [Rule] = [
    Rule(path: ["hailo"], allowed: values(Status.HailoPayload.self), fallback: "unknown"),
    Rule(path: ["recordingStatus"], allowed: values(Status.RecordingStatusPayload.self), fallback: "unknown"),
    Rule(path: ["inference", "backend"], allowed: values(Components.Schemas.InferenceStatus.BackendPayload.self), fallback: nil),
    Rule(path: ["storage", "pressure"], allowed: values(Components.Schemas.StorageStatus.PressurePayload.self), fallback: "unknown"),
    Rule(
      path: ["storage", "databasePressure"],
      allowed: values(Components.Schemas.StorageStatus.DatabasePressurePayload.self),
      fallback: "unknown"
    ),
  ]

  static let event: [Rule] = [
    Rule(path: ["recordingStatus"], allowed: values(EventSummary.RecordingStatusPayload.self), fallback: "unknown"),
    Rule(path: ["direction"], allowed: values(Components.Schemas.Direction.self), fallback: "unknown"),
  ]

  /// Rewrites a response body of `path` (an API path, query included) when it carries such fields.
  static func sanitize(_ data: Data, path: String) -> Data {
    let route = path.split(separator: "?").first.map(String.init) ?? path
    let parts = route.split(separator: "/").map(String.init)
    guard parts.first == "status" || parts.first == "live" || parts.first == "events",
      var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { return data }
    switch parts.first {
    case "status", "live":
      apply(status, to: &object)
    default:
      if parts.count == 1 {
        object["items"] = (object["items"] as? [[String: Any]])?.map { item in
          var item = item
          apply(event, to: &item)
          return item
        }
      } else if parts.count == 2, parts[1] != "stats" {
        apply(event, to: &object)
      }
    }
    return (try? JSONSerialization.data(withJSONObject: object)) ?? data
  }

  static func apply(_ rules: [Rule], to object: inout [String: Any]) {
    for rule in rules { apply(rule, path: rule.path[...], to: &object) }
  }

  private static func apply(_ rule: Rule, path: ArraySlice<String>, to object: inout [String: Any]) {
    guard let key = path.first else { return }
    if path.count == 1 {
      guard let value = object[key] as? String, !rule.allowed.contains(value) else { return }
      object[key] = rule.fallback
      return
    }
    guard var nested = object[key] as? [String: Any] else { return }
    apply(rule, path: path.dropFirst(), to: &nested)
    object[key] = nested
  }
}
