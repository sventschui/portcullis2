import Foundation

/// Byte encodings for fingerprints and invite tokens.
public enum Encoding {
  static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")

  /// Length of an unpadded base64url string for `bytes` bytes.
  public static func base64urlLength(_ bytes: Int) -> Int { (bytes * 4 + 2) / 3 }

  /// Decodes strict unpadded base64url; anything else (padding, `+`, `/`, stray bits) is `nil`.
  public static func base64urlDecode(_ value: String) -> [UInt8]? {
    guard Address.matches(value, "^[A-Za-z0-9_-]*$"), value.count % 4 != 1 else { return nil }
    var bytes: [UInt8] = []
    var buffer = 0
    var bits = 0
    for character in value {
      guard let index = alphabet.firstIndex(of: character) else { return nil }
      buffer = (buffer << 6) | index
      bits += 6
      if bits >= 8 {
        bits -= 8
        bytes.append(UInt8((buffer >> bits) & 0xff))
        buffer &= (1 << bits) - 1
      }
    }
    // Canonical encodings carry zero bits in the final character.
    return buffer == 0 ? bytes : nil
  }

  public static func base64urlEncode(_ bytes: [UInt8]) -> String {
    var output = ""
    var buffer = 0
    var bits = 0
    for byte in bytes {
      buffer = (buffer << 8) | Int(byte)
      bits += 8
      while bits >= 6 {
        bits -= 6
        output.append(alphabet[(buffer >> bits) & 0x3f])
      }
      buffer &= (1 << bits) - 1
    }
    if bits > 0 { output.append(alphabet[(buffer << (6 - bits)) & 0x3f]) }
    return output
  }

  public static func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  public static func hexDecode(_ value: String) -> [UInt8]? {
    guard Address.matches(value, "^(?:[0-9a-fA-F]{2})*$") else { return nil }
    var bytes: [UInt8] = []
    var index = value.startIndex
    while index < value.endIndex {
      let next = value.index(index, offsetBy: 2)
      bytes.append(UInt8(value[index..<next], radix: 16)!)
      index = next
    }
    return bytes
  }

  /// A SHA-256 fingerprint as lowercase hex, from hex or base64url input; `nil` if it is neither.
  public static func normalizeFingerprint(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    let bytes = trimmed.count == 64 ? hexDecode(trimmed) : base64urlDecode(trimmed)
    guard let bytes, bytes.count == 32 else { return nil }
    return hex(bytes)
  }
}
