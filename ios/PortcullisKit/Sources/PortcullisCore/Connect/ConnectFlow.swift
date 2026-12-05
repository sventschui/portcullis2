import Dependencies
import Foundation
import Observation
import PortcullisAPI
import PortcullisDevice

/// The device to adopt once a flow has pinned and signed in to it.
public struct AdoptableDevice: Equatable, Sendable {
  public let deviceId: String
  public let origin: String

  public init(deviceId: String, origin: String) {
    self.deviceId = deviceId
    self.origin = origin
  }
}

/// Runs the side effects of "Connect to my Portcullis".
///
/// 1. Observe: read `/auth/info` over a TLS connection whose chain must end in a CA that signed the
///    leaf. The CA's fingerprint is recorded; nothing on this connection is trusted yet.
/// 2. OPAQUE: KE1 goes out, KE2 comes back and is verified locally against `context =
///    "portcullis/connect/v1" || deviceId || observed fingerprint`. A man in the middle has another
///    CA, so KE2 does not verify and KE3 is never sent.
/// 3. Only then is KE3 sent; on success the observed CA is pinned and the session cookie kept.
///
/// The password is passed straight through and never stored.
@MainActor
@Observable
public final class ConnectFlow {
  public private(set) var state = ConnectState()
  /// Set once connected: the device to adopt.
  public private(set) var result: AdoptableDevice?

  @ObservationIgnored @Dependency(\.device) private var device
  @ObservationIgnored @Dependency(\.date) private var date
  @ObservationIgnored private var browsing: Task<Void, Never>?

  public init() {}

  public func dispatch(_ event: ConnectEvent) {
    let next = ConnectMachine.reduce(state, event)
    if next != state { state = next }
  }

  private var origin: String {
    get throws {
      guard let target = state.target else { throw UnexpectedResponse() }
      return target.endpoint.origin
    }
  }

  /// Bonjour browsing while the list is shown; pair with `stopBrowsing()`.
  public func startBrowsing() {
    browsing?.cancel()
    let stream = device.events()
    dispatch(.browseStarted)
    do {
      try device.startBrowse()
    } catch {
      dispatch(.browseFailed(code: errorCode(error) ?? "BROWSE"))
    }
    browsing = Task { [weak self] in
      for await event in stream {
        switch event {
        case .deviceDiscovered(let found): self?.dispatch(.deviceFound(found))
        case .deviceLost(let name): self?.dispatch(.deviceLost(name: name))
        default: break
        }
      }
    }
  }

  public func stopBrowsing() {
    browsing?.cancel()
    browsing = nil
    device.stopBrowse()
  }

  public func choose(_ discovered: DiscoveredDevice) async {
    dispatch(.chooseDevice(discovered))
    await observe()
  }

  public func choose(_ endpoint: Endpoint) async {
    dispatch(.chooseAddress(endpoint))
    await observe()
  }

  public func retry() async {
    let before = state.phase
    dispatch(.retry)
    if before == .unreachable { await observe() }
  }

  /// Reads what the Portcullis says about itself, over a connection that is not trusted yet.
  private func observe() async {
    guard state.phase == .checking, let target = state.target else { return }
    do {
      let (info, fingerprint) = try await TrustHTTP.observed(device, origin: try origin, path: "/auth/info", method: "GET", as: AuthInfo.self)
      if info.bootstrapAvailable {
        dispatch(.unowned)
      } else if let deviceId = info.deviceId {
        if let expected = target.expectedDeviceId, expected != deviceId {
          dispatch(.wrongDevice)
        } else {
          dispatch(.observed(deviceId: deviceId, fingerprint: fingerprint))
        }
      } else {
        dispatch(.observeFailed(code: "NO_DEVICE_ID"))
      }
    } catch {
      dispatch(.observeFailed(code: errorCode(error)))
    }
  }

  /// The OPAQUE exchange. `signOutOtherPhones` is the "I lost my other phone(s)" switch.
  public func submit(username rawUsername: String, password: String, signOutOtherPhones: Bool) async {
    guard state.phase == .credentials, let observed = state.observed else { return }
    let username = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
    dispatch(.submit)
    var handle: String?
    do {
      let started = try device.opaqueStart(password)
      handle = started.handle
      let origin = try origin
      let start = try await TrustHTTP.observed(
        device, origin: origin, path: "/auth/opaque/login/start",
        body: Components.Schemas.OpaqueLoginStartRequest(username: username, ke1: started.ke1),
        as: Components.Schemas.OpaqueLoginStartResponse.self
      )
      guard start.fingerprint == observed.fingerprint else {
        // The certificate changed between two requests: not the Portcullis we observed.
        device.opaqueCancel(started.handle)
        dispatch(.verificationFailed(now: date.now))
        return
      }
      let ke3: String
      do {
        ke3 = try device.opaqueFinish(started.handle, start.data.ke2, username, observed.deviceId, observed.fingerprint)
      } catch let error as DeviceFailure where error.code == "OPAQUE_VERIFICATION_FAILED" {
        // Wrong password, an unknown user or a fake Portcullis look the same, and KE3 is never sent.
        dispatch(.verificationFailed(now: date.now))
        return
      }
      handle = nil
      dispatch(.signingIn)
      let finish = try await TrustHTTP.observed(
        device, origin: origin, path: "/auth/opaque/login/finish",
        body: Components.Schemas.OpaqueLoginFinishRequest(loginId: start.data.loginId, ke3: ke3, signOutOtherPhones: signOutOtherPhones),
        as: Ignored.self
      )
      guard finish.fingerprint == observed.fingerprint else {
        dispatch(.verificationFailed(now: date.now))
        return
      }
      _ = try device.adoptObserved(observed.deviceId, origin, observed.fingerprint)
      result = AdoptableDevice(deviceId: observed.deviceId, origin: origin)
      dispatch(.connected)
    } catch {
      if let handle { device.opaqueCancel(handle) }
      fail(error)
    }
  }

  private func fail(_ error: Error) {
    if let error = error as? ApiError, error.status == 429 {
      dispatch(.rateLimited(retryAfterSeconds: error.retryAfterSeconds))
    } else if let error = error as? ApiError, error.status == 401 {
      dispatch(.rejected(code: errorCode(error)))
    } else {
      dispatch(.failed(code: errorCode(error)))
    }
  }
}
