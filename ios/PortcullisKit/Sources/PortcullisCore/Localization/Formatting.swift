import Foundation

/// Unix milliseconds, as every API timestamp.
public typealias Millis = Int64

extension Date {
  public init(millis: Millis) { self.init(timeIntervalSince1970: TimeInterval(millis) / 1000) }
  public var millis: Millis { Millis((timeIntervalSince1970 * 1000).rounded()) }
}

/// Locale-aware formatting. Every function takes the locale of the app's language, so dates,
/// numbers and units follow the language chosen in Settings rather than the system's.
public enum Format {
  /// "10 Oct 2026, 21:35": medium date with short time.
  public static func dateTime(_ ms: Millis, _ locale: Locale) -> String {
    Date(millis: ms).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))
  }

  public static func date(_ ms: Millis, _ locale: Locale) -> String {
    Date(millis: ms).formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale))
  }

  public static func time(_ ms: Millis, _ locale: Locale, seconds: Bool = false) -> String {
    let style = seconds
      ? Date.FormatStyle(locale: locale).hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits).second(.twoDigits)
      : Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)
    return Date(millis: ms).formatted(style)
  }

  /// Time only when `ms` is on the same calendar day as `now`, otherwise date and time.
  public static func moment(_ ms: Millis, _ locale: Locale, now: Millis, calendar: Calendar = .current) -> String {
    calendar.isDate(Date(millis: ms), inSameDayAs: Date(millis: now)) ? time(ms, locale) : dateTime(ms, locale)
  }

  /// Local midnight of the day containing `ms`.
  public static func startOfDay(_ ms: Millis, calendar: Calendar = .current) -> Millis {
    calendar.startOfDay(for: Date(millis: ms)).millis
  }

  /// Whole calendar days between the local days of `ms` and `now` (0 = same day).
  public static func calendarDaysAgo(_ ms: Millis, now: Millis, calendar: Calendar = .current) -> Int {
    calendar.dateComponents([.day], from: calendar.startOfDay(for: Date(millis: ms)), to: calendar.startOfDay(for: Date(millis: now))).day ?? 0
  }

  /// "Sat, 5 Sep" (with weekday) or "5 Sep"; adds the year when it is not `now`'s.
  public static func dayMonth(_ ms: Millis, _ locale: Locale, weekday: Bool, now: Millis, calendar: Calendar = .current) -> String {
    let sameYear = calendar.component(.year, from: Date(millis: ms)) == calendar.component(.year, from: Date(millis: now))
    var style = Date.FormatStyle(locale: locale, calendar: calendar).day().month(.abbreviated)
    if weekday { style = style.weekday(.abbreviated) }
    if !sameYear { style = style.year() }
    return Date(millis: ms).formatted(style)
  }

  /// Large-title eyebrow such as "Saturday 5 Sept" / "Samstag, 5. Sept.".
  public static func longDay(_ ms: Millis, _ locale: Locale) -> String {
    Date(millis: ms).formatted(Date.FormatStyle(locale: locale).weekday(.wide).day().month(.abbreviated))
  }

  /// Full weekday name, e.g. "Thursday".
  public static func weekday(_ ms: Millis, _ locale: Locale) -> String {
    Date(millis: ms).formatted(Date.FormatStyle(locale: locale).weekday(.wide))
  }

  public static func number(_ value: Int, _ locale: Locale) -> String {
    value.formatted(.number.locale(locale))
  }

  /// 0.87 → "87%" / "87 %" depending on the locale.
  public static func percent(_ fraction: Double, _ locale: Locale) -> String {
    fraction.formatted(.percent.precision(.fractionLength(0)).locale(locale))
  }

  /// Decimal (SI) byte sizes: 12884901888 → "12.9 GB" / "12,9 GB".
  public static func bytes(_ bytes: Int, _ locale: Locale) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(max(0, bytes))
    var unit = 0
    while value >= 1000, unit < units.count - 1 {
      value /= 1000
      unit += 1
    }
    let digits = unit == 0 || value >= 100 ? 0 : 1
    return "\(value.formatted(.number.precision(.fractionLength(0...digits)).locale(locale))) \(units[unit])"
  }

  /// Compact duration such as "1:05" (m:ss) or "1:02:05" (h:mm:ss).
  public static func duration(_ totalSeconds: Double, _ locale: Locale) -> String {
    let seconds = max(0, Int(totalSeconds.rounded()))
    let h = seconds / 3600
    let m = (seconds % 3600) / 60
    let s = seconds % 60
    let two = { (value: Int) in value.formatted(.number.precision(.integerLength(2)).grouping(.never).locale(locale)) }
    return h > 0 ? "\(number(h, locale)):\(two(m)):\(two(s))" : "\(number(m, locale)):\(two(s))"
  }

  /// Position within a clip with tenths, such as "0:03.0" / "0:03,0" (m:ss.t).
  public static func clipOffset(_ totalSeconds: Double, _ locale: Locale) -> String {
    let tenths = max(0, Int((totalSeconds * 10).rounded()))
    let minutes = tenths / 600
    let seconds = Double(tenths % 600) / 10
    let text = seconds.formatted(
      .number.precision(.integerAndFractionLength(integer: 2, fraction: 1)).grouping(.never).locale(locale))
    return "\(number(minutes, locale)):\(text)"
  }

  /// Seconds with one decimal: 1.96 → "2.0 s" / "2,0 s".
  public static func seconds(_ value: Double, _ locale: Locale) -> String {
    "\(value.formatted(.number.precision(.fractionLength(1)).locale(locale))) s"
  }

  /// Region name in the display language, falling back to `fallback`.
  public static func regionName(_ code: String, _ locale: Locale, fallback: String) -> String {
    locale.localizedString(forRegionCode: code) ?? fallback
  }
}
