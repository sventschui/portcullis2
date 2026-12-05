import CryptoKit
import XCTest

@testable import PortcullisDevice

/// Official cacophony vectors for Noise_XX_25519_ChaChaPoly_SHA256 plus a transcript produced by
/// the Python `noiseprotocol` library the server uses (`tools/generate_fixtures.py`).
final class NoiseTests: XCTestCase {
  private let initStatic = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
  private let respStatic = "0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20"
  private let initEphemeral = "202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f"
  private let respEphemeral = "4142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f60"

  private func key(_ hex: String) throws -> Curve25519.KeyAgreement.PrivateKey {
    try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(hex: hex))
  }

  private func responder(prologue: [UInt8], staticHex: String, ephemeralHex: String) throws -> Noise.HandshakeState {
    try Noise.HandshakeState(
      config: Noise.Config(
        cipherSuite: Noise.CipherSuite(keyCurve: .x25519, cipher: .ChaChaPoly1305, hashFunction: .sha256),
        handshakePattern: Noise.Handshakes.XX,
        initiator: false,
        prologue: prologue,
        staticKeypair: try key(staticHex),
        ephemeralKeypair: try key(ephemeralHex)
      )
    )
  }

  private func runVector(
    prologue: [UInt8],
    msg1: String,
    msg2: String,
    msg3: String,
    transport1: String,
    transport2: String
  ) throws {
    let phone = try NoiseInitiatorChannel(
      staticKey: try key(initStatic),
      prologue: prologue,
      ephemeralKey: try key(initEphemeral)
    )
    let pi = try responder(prologue: prologue, staticHex: respStatic, ephemeralHex: respEphemeral)

    let m1 = try phone.writeMessage1()
    XCTAssertEqual(m1.hexString, msg1)
    _ = try pi.readMessage([UInt8](m1))
    let m2 = Data(try pi.writeMessage(payload: []).buffer)
    XCTAssertEqual(m2.hexString, msg2)
    let remote = try phone.readMessage2(m2)
    XCTAssertEqual(remote, try key(respStatic).publicKey.rawRepresentation)
    let m3 = try phone.writeMessage3()
    XCTAssertEqual(m3.hexString, msg3)
    let (_, piReceive, piSend) = try pi.readMessage([UInt8](m3))
    XCTAssertTrue(phone.isEstablished)

    let yellow = Data("yellowsubmarine".utf8)
    let c1 = try phone.encrypt(yellow)
    XCTAssertEqual(c1.hexString, transport1)
    XCTAssertEqual(Data(try XCTUnwrap(piReceive).decrypt(ciphertext: [UInt8](c1))), yellow)
    let submarine = Data("submarineyellow".utf8)
    let c2 = Data(try XCTUnwrap(piSend).encrypt(plaintext: [UInt8](submarine)))
    XCTAssertEqual(c2.hexString, transport2)
    XCTAssertEqual(try phone.decrypt(c2), submarine)
  }

  func testCacophonyVectorWithoutPrologue() throws {
    try runVector(
      prologue: [],
      msg1: "358072d6365880d1aeea329adf9121383851ed21a28e3b75e965d0d2cd166254",
      msg2:
        // swiftlint:disable:next line_length
        "64b101b1d0be5a8704bd078f9895001fc03e8e9f9522f188dd128d9846d484663414af878d3e46a2f58911a816d6e8346d4ea17a6f2a0bb4ef4ed56c133cff4560a34e36ea82109f26cf2e5a5caf992b608d55c747f615e5a3425a7a19eefb8f",
      msg3:
        "87f864c11ba449f46a0a4f4e2eacbb7b0457784f4fca1937f572c93603e9c4d97e5ea11b16f3968710b23a3be3202dc1b5e1ce3c963347491e74f5c0768a9b42",
      transport1: "a52ef02ba60e12696d1d6b9ef4245c88fca757b6134ad6e76b56e310a6adf6",
      transport2: "2445aa438ebd649281c636cc7269ca82f1d9023d72520943aeabf909cdf521"
    )
  }

  func testCacophonyVectorWithPrologue() throws {
    try runVector(
      prologue: [UInt8](Data(hex: "6e6f74736563726574")),
      msg1: "358072d6365880d1aeea329adf9121383851ed21a28e3b75e965d0d2cd166254",
      msg2:
        // swiftlint:disable:next line_length
        "64b101b1d0be5a8704bd078f9895001fc03e8e9f9522f188dd128d9846d484663414af878d3e46a2f58911a816d6e8346d4ea17a6f2a0bb4ef4ed56c133cff4588f043d1e49a3289b1beeab8f96b0551a48cddf9f38b1a12e46c6908644198f3",
      msg3:
        "87f864c11ba449f46a0a4f4e2eacbb7b0457784f4fca1937f572c93603e9c4d95a04fa1f1c41fb3f00d496f242c1e44ce5b749b3d54bf74cea2dad086d601fb6",
      transport1: "a52ef02ba60e12696d1d6b9ef4245c88fca757b6134ad6e76b56e310a6adf6",
      transport2: "2445aa438ebd649281c636cc7269ca82f1d9023d72520943aeabf909cdf521"
    )
  }

  func testSetupPrologueLayout() throws {
    let fixture = try Fixtures.local("noise-interop.json")
    let prologue = SetupPrologue.make(
      device: try XCTUnwrap(UUID(uuidString: try XCTUnwrap(fixture["device_id"] as? String))),
      window: try XCTUnwrap(UUID(uuidString: try XCTUnwrap(fixture["window_id"] as? String))),
      client: try XCTUnwrap(UUID(uuidString: try XCTUnwrap(fixture["client_id"] as? String)))
    )
    XCTAssertEqual(Data(prologue).hexString, fixture["prologue_hex"] as? String)
    XCTAssertEqual(prologue.count, 19 + 48)
  }

  func testInteropWithPythonResponder() throws {
    let fixture = try Fixtures.local("noise-interop.json")
    func hex(_ name: String) throws -> String { try XCTUnwrap(fixture[name] as? String) }
    let phone = try NoiseInitiatorChannel(
      staticKey: try key(try hex("init_static_hex")),
      prologue: [UInt8](Data(hex: try hex("prologue_hex"))),
      ephemeralKey: try key(try hex("init_ephemeral_hex"))
    )
    XCTAssertEqual(try phone.writeMessage1().hexString, try hex("msg1_hex"))

    // The Pi's message 2 arrives fragmented by the server's framing code.
    let reassembler = Reassembler()
    var record: SetupRecord?
    for fragment in try XCTUnwrap(fixture["msg2_fragments_hex"] as? [String]) {
      record = try reassembler.feed(Data(hex: fragment))
    }
    let reply = try XCTUnwrap(record)
    XCTAssertEqual(reply.kind, .handshake)
    XCTAssertEqual(reply.messageId, 7)
    XCTAssertEqual(reply.payload.hexString, try hex("msg2_hex"))

    let remote = try phone.readMessage2(reply.payload)
    XCTAssertEqual(remote, try key(try hex("resp_static_hex")).publicKey.rawRepresentation)
    XCTAssertEqual(try phone.writeMessage3().hexString, try hex("msg3_hex"))
    XCTAssertEqual(
      try phone.encrypt(Data(try hex("request_plain").utf8)).hexString,
      try hex("request_ct_hex")
    )
    XCTAssertEqual(
      String(decoding: try phone.decrypt(Data(hex: try hex("response_ct_hex"))), as: UTF8.self),
      try hex("response_plain")
    )
  }

  func testWrongPrologueFailsTheHandshake() throws {
    let fixture = try Fixtures.local("noise-interop.json")
    var prologue = [UInt8](Data(hex: try XCTUnwrap(fixture["prologue_hex"] as? String)))
    prologue[prologue.count - 1] ^= 0x01
    let phone = try NoiseInitiatorChannel(
      staticKey: try key(try XCTUnwrap(fixture["init_static_hex"] as? String)),
      prologue: prologue,
      ephemeralKey: try key(try XCTUnwrap(fixture["init_ephemeral_hex"] as? String))
    )
    _ = try phone.writeMessage1()
    XCTAssertThrowsError(try phone.readMessage2(Data(hex: try XCTUnwrap(fixture["msg2_hex"] as? String)))) {
      XCTAssertEqual($0 as? NoiseChannelError, .handshakeFailed)
    }
  }

  func testTamperedTransportIsRejected() throws {
    let fixture = try Fixtures.local("noise-interop.json")
    func hex(_ name: String) throws -> String { try XCTUnwrap(fixture[name] as? String) }
    let phone = try NoiseInitiatorChannel(
      staticKey: try key(try hex("init_static_hex")),
      prologue: [UInt8](Data(hex: try hex("prologue_hex"))),
      ephemeralKey: try key(try hex("init_ephemeral_hex"))
    )
    XCTAssertThrowsError(try phone.encrypt(Data("early".utf8)))
    _ = try phone.writeMessage1()
    try phone.readMessage2(Data(hex: try hex("msg2_hex")))
    _ = try phone.writeMessage3()
    var ciphertext = [UInt8](Data(hex: try hex("response_ct_hex")))
    ciphertext[0] ^= 0x01
    XCTAssertThrowsError(try phone.decrypt(Data(ciphertext))) {
      XCTAssertEqual($0 as? NoiseChannelError, .decryptionFailed)
    }
  }
}
