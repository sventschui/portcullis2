import XCTest

@testable import PortcullisDevice

final class FramingTests: XCTestCase {
  func testSharedValidFixturesFragmentAndReassemble() throws {
    let fixtures = try Fixtures.shared("frames.json")
    let valid = try XCTUnwrap(fixtures["valid"] as? [[String: Any]])
    XCTAssertFalse(valid.isEmpty)
    for fixture in valid {
      let name = fixture["name"] as? String ?? "?"
      let kind = try XCTUnwrap(RecordKind(rawValue: UInt8(try XCTUnwrap(fixture["kind"] as? Int))))
      let record = SetupRecord(
        kind: kind,
        messageId: UInt16(try XCTUnwrap(fixture["message_id"] as? Int)),
        payload: Data(hex: try XCTUnwrap(fixture["payload_hex"] as? String))
      )
      let expected = try XCTUnwrap(fixture["fragments_hex"] as? [String])
      let fragments = try Framing.fragment(record, fragmentSize: try XCTUnwrap(fixture["fragment_size"] as? Int))
      XCTAssertEqual(fragments.map(\.hexString), expected, name)

      let reassembler = Reassembler()
      var result: SetupRecord?
      for (index, fragment) in expected.enumerated() {
        result = try reassembler.feed(Data(hex: fragment))
        if index < expected.count - 1 { XCTAssertNil(result, name) }
      }
      XCTAssertEqual(result, record, name)
    }
  }

  func testSharedInvalidFixturesAreRejected() throws {
    let fixtures = try Fixtures.shared("frames.json")
    let invalid = try XCTUnwrap(fixtures["invalid_fragments_hex"] as? [String])
    XCTAssertFalse(invalid.isEmpty)
    for fragment in invalid {
      XCTAssertThrowsError(try Reassembler().feed(Data(hex: fragment)), fragment)
    }
  }

  func testFragmentSizeFollowsMtu() {
    XCTAssertEqual(Framing.fragmentSize(maximumWriteLength: 20), 20)
    XCTAssertEqual(Framing.fragmentSize(maximumWriteLength: 509), 244)
    XCTAssertEqual(Framing.fragmentSize(maximumWriteLength: 4), 10)
  }

  func testRejectsOversizedRecords() {
    let record = SetupRecord(kind: .transport, messageId: 1, payload: Data(count: 4097))
    XCTAssertThrowsError(try Framing.fragment(record, fragmentSize: 244)) {
      XCTAssertEqual($0 as? FramingError, .recordTooLarge)
    }
  }

  private func fragments(_ size: Int = 12) throws -> [Data] {
    try Framing.fragment(SetupRecord(kind: .transport, messageId: 9, payload: Data(0..<9)), fragmentSize: size)
  }

  func testRejectsOutOfOrderAndDuplicateFragments() throws {
    let parts = try fragments()
    var reassembler = Reassembler()
    XCTAssertNil(try reassembler.feed(parts[0]))
    XCTAssertThrowsError(try reassembler.feed(parts[2])) { XCTAssertEqual($0 as? FramingError, .outOfOrder) }

    reassembler = Reassembler()
    XCTAssertNil(try reassembler.feed(parts[0]))
    XCTAssertThrowsError(try reassembler.feed(parts[0])) { XCTAssertEqual($0 as? FramingError, .outOfOrder) }

    XCTAssertThrowsError(try Reassembler().feed(parts[1])) { XCTAssertEqual($0 as? FramingError, .notRecordStart) }
  }

  func testRejectsForeignMessageIdAndLengthMismatch() throws {
    let parts = try fragments()
    let reassembler = Reassembler()
    XCTAssertNil(try reassembler.feed(parts[0]))
    var foreign = [UInt8](parts[1])
    foreign[2] ^= 0xff
    XCTAssertThrowsError(try reassembler.feed(Data(foreign))) { XCTAssertEqual($0 as? FramingError, .foreignFragment) }

    // Declares 2 bytes but carries 3.
    XCTAssertThrowsError(try Reassembler().feed(Data(hex: "020001000000010002616263"))) {
      XCTAssertEqual($0 as? FramingError, .longerThanDeclared)
    }
    // Declares 4 bytes but the last fragment ends after 2.
    XCTAssertThrowsError(try Reassembler().feed(Data(hex: "0200010000000100046162"))) {
      XCTAssertEqual($0 as? FramingError, .shorterThanDeclared)
    }
  }

  func testIncompleteRecordTimesOut() throws {
    var now: TimeInterval = 0
    let reassembler = Reassembler(clock: { now })
    let parts = try fragments()
    XCTAssertNil(try reassembler.feed(parts[0]))
    now = 10.5
    XCTAssertTrue(reassembler.isStale)
    // A stale partial record is a violation (the link is dropped), not a silent reset.
    XCTAssertThrowsError(try reassembler.feed(parts[1])) { XCTAssertEqual($0 as? FramingError, .recordTimedOut) }
    XCTAssertFalse(reassembler.isStale)
    XCTAssertNil(try reassembler.feed(parts[0]))
  }

  func testResetsAfterAnError() throws {
    let parts = try fragments()
    let reassembler = Reassembler()
    XCTAssertThrowsError(try reassembler.feed(Data([0x09])))
    XCTAssertNil(try reassembler.feed(parts[0]))
    XCTAssertNil(try reassembler.feed(parts[1]))
    XCTAssertEqual(try reassembler.feed(parts[2])?.payload, Data(0..<9))
  }
}
