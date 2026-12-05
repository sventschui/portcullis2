import Foundation

import COpaque

/// Client side of OPAQUE (RFC 9807) as used to connect a new phone to an existing account.
///
/// Wraps the vendored libopaque (`Vendor/opaque`); the server runs the same C code through its
/// Python binding. The key exchange is bound to `context = "portcullis/connect/v1" || deviceId ||
/// fingerprint`, where `fingerprint` is the SHA-256 of the SubjectPublicKeyInfo of the CA
/// certificate this phone actually observed. The identities are `idU = username`, `idS = deviceId`.
public enum Opaque {
  public static let contextPrefix = Data("portcullis/connect/v1".utf8)

  public enum Failure: Error, Equatable {
    /// Malformed input: a message of the wrong size, an empty or oversized value.
    case invalidInput
    /// KE2 did not verify: wrong password, unknown user, another device or another certificate.
    case verificationFailed
  }

  public struct Start {
    public let ke1: Data
    /// Secret client state (it contains the password). Pass it to `finish` exactly once.
    public let state: Data
  }

  public struct Finish {
    public let ke3: Data
    public let sessionKey: Data
  }

  /// `idU`: NFKC-normalized, trimmed and lower-cased, like the server's `user_identity`.
  public static func identity(_ username: String) -> String {
    username.precomposedStringWithCompatibilityMapping
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
  }

  public static func context(deviceId: String, fingerprint: Data) throws -> Data {
    guard fingerprint.count == 32, !deviceId.isEmpty else { throw Failure.invalidInput }
    return contextPrefix + Data(deviceId.utf8) + fingerprint
  }

  public static func start(password: String) throws -> Start {
    let secret = Array(password.utf8)
    guard !secret.isEmpty, secret.count <= Int(PORTCULLIS_OPAQUE_MAX_PASSWORD_BYTES) else {
      throw Failure.invalidInput
    }
    var state = [UInt8](repeating: 0, count: portcullis_opaque_state_bytes(secret.count))
    var ke1 = [UInt8](repeating: 0, count: Int(PORTCULLIS_OPAQUE_KE1_BYTES))
    let status = secret.withUnsafeBufferPointer { password in
      portcullis_opaque_login_start(password.baseAddress, password.count, &state, state.count, &ke1)
    }
    guard status == 0 else { throw Failure.invalidInput }
    return Start(ke1: Data(ke1), state: Data(state))
  }

  /// Verifies KE2 and produces KE3. The state is consumed whether or not this succeeds.
  public static func finish(
    state: Data,
    ke2: Data,
    username: String,
    deviceId: String,
    fingerprint: Data
  ) throws -> Finish {
    guard ke2.count == Int(PORTCULLIS_OPAQUE_KE2_BYTES) else { throw Failure.invalidInput }
    let context = [UInt8](try context(deviceId: deviceId, fingerprint: fingerprint))
    let idUser = Array(identity(username).utf8)
    let idServer = Array(deviceId.utf8)
    var secret = [UInt8](state)
    var ke3 = [UInt8](repeating: 0, count: Int(PORTCULLIS_OPAQUE_KE3_BYTES))
    var sessionKey = [UInt8](repeating: 0, count: Int(PORTCULLIS_OPAQUE_SESSION_KEY_BYTES))
    let status = ke2.withUnsafeBytes { ke2 in
      portcullis_opaque_login_finish(
        ke2.bindMemory(to: UInt8.self).baseAddress, &secret, secret.count,
        context, context.count, idUser, idUser.count, idServer, idServer.count, &ke3, &sessionKey)
    }
    guard status == 0 else { throw Failure.verificationFailed }
    return Finish(ke3: Data(ke3), sessionKey: Data(sessionKey))
  }
}

/// In-flight logins, so the password-bearing state never leaves this module.
final class OpaqueLogins {
  static let capacity = 4
  private let lock = NSLock()
  private var states: [(handle: String, state: Data)] = []

  func store(_ state: Data) -> String {
    let handle = UUID().uuidString
    lock.lock()
    defer { lock.unlock() }
    states.append((handle, state))
    if states.count > Self.capacity { states.removeFirst() }
    return handle
  }

  /// Removes and returns the state; a handle works once.
  func take(_ handle: String) -> Data? {
    lock.lock()
    defer { lock.unlock() }
    guard let index = states.firstIndex(where: { $0.handle == handle }) else { return nil }
    return states.remove(at: index).state
  }

  func cancel(_ handle: String) { _ = take(handle) }
}
