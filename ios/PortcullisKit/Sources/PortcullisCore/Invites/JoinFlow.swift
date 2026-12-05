import Dependencies
import Foundation
import Observation
import PortcullisAPI

/// Runs the side effects of "Join via invite": pin the CA named by the link (checking its
/// fingerprint), look the invite up, then redeem it with the chosen credentials. The password is
/// passed straight through and never stored.
@MainActor
@Observable
public final class JoinFlow {
  public private(set) var state = JoinState()
  /// Set once the invite was redeemed: the device to adopt.
  public private(set) var result: AdoptableDevice?

  @ObservationIgnored @Dependency(\.device) private var device
  @ObservationIgnored private var token: String?

  /// Device codes that mean "this address did not answer correctly"; another address may.
  static let transient: Set<String> = ["NETWORK_UNREACHABLE", "NETWORK_TIMEOUT", "TLS_UNTRUSTED", "INTERNAL_ERROR"]

  public init() {}

  public func dispatch(_ event: JoinEvent) {
    let next = JoinMachine.reduce(state, event)
    if next != state { state = next }
  }

  /// Starts from the raw link; an invalid link ends in `invalidLink` without touching the network.
  public func begin(_ rawLink: String?) async {
    let parsed = rawLink.map(InviteLink.parse) ?? .failure(.missingFragment)
    dispatch(.linkChecked(parsed))
    if case .success(let link) = parsed {
      token = link.token
      await pin()
    }
  }

  public func retry() async {
    let before = state.phase
    dispatch(.retry)
    if before == .unreachable { await pin() }
  }

  private func pin() async {
    guard let link = state.link else { return }
    var mismatch = false
    var lastCode: String?
    for endpoint in link.endpoints {
      do {
        _ = try await device.pinFromFingerprint(link.deviceId, endpoint.host, endpoint.port, link.fingerprint)
      } catch {
        lastCode = errorCode(error)
        if lastCode == "FINGERPRINT_MISMATCH" {
          mismatch = true
          continue
        }
        if let code = lastCode, Self.transient.contains(code) { continue }
        // Anything else (e.g. a changed identity) is not a reason to try another address.
        dispatch(.pinFailed(mismatch: false, code: lastCode))
        return
      }
      dispatch(.pinned(endpoint))
      await inspect(deviceId: link.deviceId, endpoint: endpoint)
      return
    }
    dispatch(.pinFailed(mismatch: mismatch, code: lastCode))
  }

  private func inspect(deviceId: String, endpoint: Endpoint) async {
    do {
      let info = try await TrustHTTP.pinned(
        device, deviceId: deviceId, origin: endpoint.origin, path: "/invites/inspect",
        body: Components.Schemas.InviteTokenRequest(token: token ?? ""), as: InviteInfo.self
      )
      dispatch(.inspected(inviter: info.inviter, expiresAt: info.expiresAt))
    } catch let error as ApiError where error.code == "INVITE_UNUSABLE" {
      dispatch(.inviteUnusable)
    } catch {
      dispatch(.inspectFailed(code: errorCode(error)))
    }
  }

  /// Validates the form and redeems the invite.
  public func submit(username: String, password: String, confirmation: String) async {
    guard state.phase == .form, let link = state.link, let endpoint = state.endpoint else { return }
    if let invalid = JoinMachine.validate(username: username, password: password, confirmation: confirmation) {
      dispatch(.formInvalid(invalid))
      return
    }
    dispatch(.submit)
    do {
      _ = try await TrustHTTP.pinned(
        device, deviceId: link.deviceId, origin: endpoint.origin, path: "/invites/redeem",
        body: Components.Schemas.RedeemInviteRequest(
          token: token ?? "",
          username: username.trimmingCharacters(in: .whitespacesAndNewlines),
          password: password
        ),
        as: Ignored.self
      )
    } catch {
      failRedeem(error)
      return
    }
    result = AdoptableDevice(deviceId: link.deviceId, origin: endpoint.origin)
    dispatch(.redeemed)
  }

  private func failRedeem(_ error: Error) {
    let code = errorCode(error)
    if let error = error as? ApiError, error.code == "INVITE_UNUSABLE" {
      dispatch(.redeemUnusable)
      return
    }
    let known: [String: JoinFormError] = [
      "USERNAME_TAKEN": .usernameTaken, "WEAK_PASSWORD": .weakPassword, "RATE_LIMITED": .rateLimited,
    ]
    dispatch(.redeemFailed(code.flatMap { known[$0] } ?? .failed, code: code))
  }
}
