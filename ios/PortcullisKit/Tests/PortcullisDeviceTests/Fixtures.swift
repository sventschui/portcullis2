import Foundation
import XCTest

/// Fixtures are read from the source tree (the simulator shares the host file system), so the
/// shared contract fixtures in `api/fixtures/` are used as-is rather than copied.
enum Fixtures {
  static let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  static let repositoryRoot = testsDirectory
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // PortcullisKit
    .deletingLastPathComponent()  // ios
    .deletingLastPathComponent()  // repository

  static func json(_ url: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: url)
    return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  static func shared(_ name: String) throws -> [String: Any] {
    try json(repositoryRoot.appendingPathComponent("api/fixtures/ble-setup-v1/\(name)"))
  }

  static func local(_ name: String) throws -> [String: Any] {
    try json(testsDirectory.appendingPathComponent("Fixtures/\(name)"))
  }
}

extension Data {
  init(hex: String) {
    var bytes: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
      let next = hex.index(index, offsetBy: 2)
      bytes.append(UInt8(hex[index..<next], radix: 16)!)
      index = next
    }
    self.init(bytes)
  }

  var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
