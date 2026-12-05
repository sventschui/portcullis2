import Dependencies
import Foundation

/// UUIDv7 keys, one per user intent (control retry keys, Wi-Fi operation IDs). Transport retries
/// resend the identical body with the same key (ARCHITECTURE.md §6.2, §9.2).
public struct IdempotencyKeys: Sendable {
  public var next: @Sendable () -> String

  public init(next: @escaping @Sendable () -> String) { self.next = next }

  public func callAsFunction() -> String { next() }

  /// RFC 9562 UUIDv7: 48-bit Unix milliseconds, version, 74 random bits, variant.
  public static func uuidV7(millis: UInt64, random: [UInt8]) -> String {
    var bytes = [UInt8](repeating: 0, count: 16)
    for index in 0..<6 { bytes[index] = UInt8((millis >> (8 * (5 - UInt64(index)))) & 0xff) }
    for index in 6..<16 { bytes[index] = random[index - 6] }
    bytes[6] = 0x70 | (bytes[6] & 0x0f)
    bytes[8] = 0x80 | (bytes[8] & 0x3f)
    let hex = bytes.map { String(format: "%02x", $0) }.joined()
    let parts = [hex.prefix(8), hex.dropFirst(8).prefix(4), hex.dropFirst(12).prefix(4), hex.dropFirst(16).prefix(4), hex.dropFirst(20)]
    return parts.joined(separator: "-")
  }

  /// Deterministic keys for tests: `00000000-0000-7000-8000-000000000001`, `…002`, …
  public static var incrementing: IdempotencyKeys {
    let counter = LockedValue(0)
    return IdempotencyKeys {
      counter.value += 1
      return String(format: "00000000-0000-7000-8000-%012x", counter.value)
    }
  }
}

extension IdempotencyKeys: DependencyKey {
  public static var liveValue: IdempotencyKeys {
    IdempotencyKeys {
      var generator = SystemRandomNumberGenerator()
      let random = (0..<10).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
      return uuidV7(millis: UInt64(Date().timeIntervalSince1970 * 1000), random: random)
    }
  }

  public static var testValue: IdempotencyKeys { .incrementing }
}

extension DependencyValues {
  public var idempotencyKeys: IdempotencyKeys {
    get { self[IdempotencyKeys.self] }
    set { self[IdempotencyKeys.self] = newValue }
  }
}
