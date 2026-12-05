import Foundation
import Testing

@testable import PortcullisCore

private func plain(_ value: String) -> String {
  value.replacingOccurrences(of: "\u{00a0}", with: " ").replacingOccurrences(of: "\u{202f}", with: " ")
}

private let en = Locale(identifier: "en_GB")
private let de = Locale(identifier: "de_CH")

@Suite("Formatting")
struct FormattingTests {
  @Test func formatsByteSizesWithLocaleSeparators() {
    #expect(Format.bytes(12_884_901_888, Locale(identifier: "en")) == "12.9 GB")
    #expect(Format.bytes(12_884_901_888, Locale(identifier: "de")) == "12,9 GB")
    #expect(Format.bytes(512, Locale(identifier: "en")) == "512 B")
    #expect(Format.bytes(-5, Locale(identifier: "en")) == "0 B")
    #expect(Format.bytes(4_294_967_296, Locale(identifier: "en")) == "4.3 GB")
  }

  @Test func formatsPercentagesPerLocale() {
    #expect(plain(Format.percent(0.873, Locale(identifier: "en"))) == "87%")
    #expect(plain(Format.percent(0.873, Locale(identifier: "de"))) == "87 %")
  }

  @Test func formatsDurationsAndSeconds() {
    #expect(Format.duration(65, en) == "1:05")
    #expect(Format.duration(3725, en) == "1:02:05")
    #expect(Format.seconds(1.96, Locale(identifier: "de")) == "2,0 s")
    #expect(Format.clipOffset(3, en) == "0:03.0")
    #expect(Format.clipOffset(65.46, Locale(identifier: "de")) == "1:05,5")
    #expect(Format.clipOffset(59.97, en) == "1:00.0")
  }

  @Test func namesTheWeekdayInTheLargeTitleDate() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let ms = calendar.date(from: DateComponents(year: 2026, month: 9, day: 5, hour: 12))!.millis
    #expect(Format.longDay(ms, en).hasPrefix("Saturday"))
    #expect(Format.longDay(ms, de).hasPrefix("Samstag"))
  }

  @Test func showsOnlyTheTimeForToday() {
    let now = Date(timeIntervalSince1970: 1_791_644_400).millis
    #expect(!Format.moment(now - 3_600_000, en, now: now).contains("2026"))
    #expect(Format.moment(now - 4 * 86_400_000, en, now: now).contains("2026"))
  }

  @Test func namesRegionsInTheDisplayLanguage() {
    #expect(Format.regionName("CH", Locale(identifier: "de"), fallback: "Switzerland") == "Schweiz")
    #expect(Format.regionName("CH", Locale(identifier: "en"), fallback: "Switzerland") == "Switzerland")
  }

  @Test func resolvesTheLanguageFromPreferredTags() {
    #expect(Language.resolve(["fr-FR", "de-CH"]) == .de)
    #expect(Language.resolve(["fr"]) == .en)
  }
}
