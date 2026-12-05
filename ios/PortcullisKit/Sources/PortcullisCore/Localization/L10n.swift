import Foundation

public enum Language: String, CaseIterable, Sendable {
  case en, de

  /// Picks the first supported language from preferred BCP 47 tags (e.g. `de-CH`).
  public static func resolve(_ tags: [String]) -> Language {
    for tag in tags {
      let base = tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0).lowercased() }
      if let base, let language = Language(rawValue: base) { return language }
    }
    return .en
  }
}

/// Text from `Localizable.xcstrings` in the app's chosen language, which may differ from the
/// system language (Settings → Language). Keys are the dotted paths of the Expo app's i18next
/// resources; named placeholders (`{{name}}`) are filled here, and plural keys take `count`.
public struct L10n: Sendable {
  public let language: Language
  public let locale: Locale
  private let bundle: Bundle

  public init(language: Language, bundle: Bundle = .main) {
    self.language = language
    self.bundle = bundle.path(forResource: language.rawValue, ofType: "lproj").flatMap(Bundle.init(path:)) ?? bundle
    let region = Locale.current.region?.identifier
    locale = Locale(identifier: region.map { "\(language.rawValue)_\($0)" } ?? language.rawValue)
  }

  /// `t("events.prey.confidence", ["confidence": "87 %"])`; `count` selects a plural form.
  public func callAsFunction(_ key: String, _ values: [String: String] = [:], count: Int? = nil) -> String {
    var text = bundle.localizedString(forKey: key, value: nil, table: nil)
    if let count {
      text = String(format: text, locale: locale, Int64(count))
    }
    for (name, value) in values {
      text = text.replacingOccurrences(of: "{{\(name)}}", with: value)
    }
    return text
  }

  public func callAsFunction(_ text: LocalizedText) -> String {
    self(text.key, text.values, count: text.count)
  }
}

/// A translation key with its values, for code that must not depend on the active language.
public struct LocalizedText: Equatable, Sendable {
  public let key: String
  public let values: [String: String]
  public let count: Int?

  public init(_ key: String, _ values: [String: String] = [:], count: Int? = nil) {
    self.key = key
    self.values = values
    self.count = count
  }
}
