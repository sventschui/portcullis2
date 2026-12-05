import Dependencies
import Foundation
import Observation

public enum AppearancePreference: String, CaseIterable, Sendable {
  case system, light, dark
}

public enum LanguagePreference: Equatable, Hashable, Sendable {
  case system
  case language(Language)

  init(stored: String?) {
    self = stored.flatMap(Language.init(rawValue:)).map(LanguagePreference.language) ?? .system
  }

  var stored: String {
    switch self {
    case .system: return "system"
    case .language(let language): return language.rawValue
    }
  }
}

/// Appearance and language chosen in Settings, persisted on this phone.
@MainActor
@Observable
public final class Preferences {
  public private(set) var appearance: AppearancePreference
  public private(set) var language: LanguagePreference

  @ObservationIgnored @Dependency(\.secureStorage) private var storage

  static let appearanceKey = "preference-appearance"
  static let languageKey = "preference-language"

  public init() {
    @Dependency(\.secureStorage) var storage
    appearance = storage.get(Self.appearanceKey).flatMap(AppearancePreference.init(rawValue:)) ?? .system
    language = LanguagePreference(stored: storage.get(Self.languageKey))
  }

  public func setAppearance(_ value: AppearancePreference) {
    appearance = value
    storage.set(Self.appearanceKey, value.rawValue)
  }

  public func setLanguage(_ value: LanguagePreference) {
    language = value
    storage.set(Self.languageKey, value.stored)
  }

  /// The language text is shown in: the chosen one, or the first supported system language.
  public func resolvedLanguage(preferred: [String] = Locale.preferredLanguages) -> Language {
    switch language {
    case .language(let language): return language
    case .system: return Language.resolve(preferred)
    }
  }
}
