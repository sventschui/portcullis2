import CryptoKit
import Foundation

enum NoiseChannelError: Error, Equatable {
  case handshakeFailed
  case notEstablished
  case decryptionFailed
}

extension UUID {
  /// The 16 raw network-order bytes.
  var rawBytes: [UInt8] {
    withUnsafeBytes(of: uuid) { Array($0) }
  }
}

enum SetupPrologue {
  static let prefix = Array("portcullis/setup/v1".utf8)

  /// `UTF8("portcullis/setup/v1") ‖ device_uuid16 ‖ window_uuid16 ‖ client_uuid16`.
  static func make(device: UUID, window: UUID, client: UUID) -> [UInt8] {
    prefix + device.rawBytes + window.rawBytes + client.rawBytes
  }
}

/// Phone side of `Noise_XX_25519_ChaChaPoly_SHA256`: writes message 1, reads 2, writes 3.
/// This is the only type that touches the vendored Noise implementation.
final class NoiseInitiatorChannel {
  private let handshake: Noise.HandshakeState
  private var sender: Noise.CipherState?
  private var receiver: Noise.CipherState?
  private(set) var remoteStatic: Data?

  init(
    staticKey: Curve25519.KeyAgreement.PrivateKey,
    prologue: [UInt8],
    ephemeralKey: Curve25519.KeyAgreement.PrivateKey? = nil
  ) throws {
    handshake = try Noise.HandshakeState(
      config: Noise.Config(
        cipherSuite: Noise.CipherSuite(keyCurve: .x25519, cipher: .ChaChaPoly1305, hashFunction: .sha256),
        handshakePattern: Noise.Handshakes.XX,
        initiator: true,
        prologue: prologue,
        staticKeypair: staticKey,
        ephemeralKeypair: ephemeralKey
      )
    )
  }

  var isEstablished: Bool { sender != nil && receiver != nil }

  func writeMessage1() throws -> Data {
    do {
      return Data(try handshake.writeMessage(payload: []).buffer)
    } catch {
      throw NoiseChannelError.handshakeFailed
    }
  }

  /// Reads the responder's message and returns its authenticated static public key.
  @discardableResult
  func readMessage2(_ message: Data) throws -> Data {
    do {
      _ = try handshake.readMessage([UInt8](message))
      let key = try handshake.peerStatic().rawRepresentation
      remoteStatic = key
      return key
    } catch {
      throw NoiseChannelError.handshakeFailed
    }
  }

  func writeMessage3() throws -> Data {
    do {
      let (buffer, c1, c2) = try handshake.writeMessage(payload: [])
      guard let c1, let c2 else { throw NoiseChannelError.handshakeFailed }
      sender = c1
      receiver = c2
      return Data(buffer)
    } catch {
      throw NoiseChannelError.handshakeFailed
    }
  }

  func encrypt(_ plaintext: Data) throws -> Data {
    guard let sender else { throw NoiseChannelError.notEstablished }
    return Data(try sender.encrypt(plaintext: [UInt8](plaintext)))
  }

  func decrypt(_ ciphertext: Data) throws -> Data {
    guard let receiver else { throw NoiseChannelError.notEstablished }
    do {
      return Data(try receiver.decrypt(ciphertext: [UInt8](ciphertext)))
    } catch {
      throw NoiseChannelError.decryptionFailed
    }
  }
}
