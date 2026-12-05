import Dependencies
import Foundation
import Observation
import PortcullisDevice

/// Runs the side effects of the setup flow (BLE, Noise session, trusted HTTPS) and reports their
/// outcome to the pure reducer in `SetupMachine`. It owns the state so effects always read the
/// latest phase. Passwords are passed straight through and never stored in state.
@MainActor
@Observable
public final class SetupController {
  public private(set) var state = SetupState()
  /// Origin of the paired device once its HTTPS identity is verified.
  public private(set) var origin: String?

  @ObservationIgnored @Dependency(\.device) private var device
  @ObservationIgnored @Dependency(\.continuousClock) private var clock
  @ObservationIgnored @Dependency(\.idempotencyKeys) private var keys
  @ObservationIgnored @Dependency(\.date) private var date

  static let scanTimeout: Duration = .seconds(15)
  static let operationPoll: Duration = .milliseconds(1500)
  static let operationTimeout: TimeInterval = 120
  static let reconnectDelay: Duration = .seconds(3)
  static let reconnectAttempts = 40

  @ObservationIgnored private var events: Task<Void, Never>?
  @ObservationIgnored private var scanTimer: Task<Void, Never>?
  @ObservationIgnored private var reconnecting = false
  /// Ticket used for network-confirm and then the claim (it is consumed by the claim).
  @ObservationIgnored private var ticket: String?
  @ObservationIgnored private var disposed = false
  @ObservationIgnored private var requestCounter = 0

  public init() {}

  public func dispatch(_ event: SetupEvent) {
    let next = SetupMachine.reduce(state, event)
    if next != state { state = next }
  }

  /// Subscribes to device events; pair with `detach()`.
  public func attach() {
    disposed = false
    events?.cancel()
    let stream = device.events()
    events = Task { [weak self] in
      for await event in stream {
        guard let self else { return }
        self.handle(event)
      }
    }
  }

  /// Leaving setup: stop scanning and drop the BLE link.
  public func detach() {
    disposed = true
    scanTimer?.cancel()
    events?.cancel()
    events = nil
    device.stopScan()
    Task { [device] in await device.disconnect() }
  }

  private func handle(_ event: DeviceEvent) {
    switch event {
    case .deviceFound(let found):
      dispatch(.deviceFound(found))
    case .bluetoothState(.poweredOn) where state.phase == .bluetoothOff:
      // Coming back from Settings with Bluetooth on resumes the search.
      Task { await scan() }
    case .connectionLost:
      dispatch(.connectionLost)
      if state.phase == .connectionLost { Task { await reconnect() } }
    default:
      break
    }
  }

  private var deviceId: String {
    get throws {
      guard let id = state.device?.deviceId else { throw SetupError(code: "NOT_CONNECTED") }
      return id
    }
  }

  private func call<T: Decodable>(
    _ operation: SetupOperation,
    _ type: T.Type,
    payload: [String: Any] = [:],
    operationId: String? = nil,
    timeout: TimeInterval = 20
  ) async throws -> T {
    requestCounter = (requestCounter + 1) % 1_000_000
    let requestId = "r\(String(date.now.millis, radix: 36))-\(requestCounter)"
    let envelope = try SetupProtocol.envelope(operation: operation, requestId: requestId, operationId: operationId, payload: payload)
    return try SetupProtocol.parse(try await device.request(envelope, timeout), operation: operation, as: type)
  }

  private func fail(_ error: Error) {
    guard !disposed else { return }
    dispatch(.failed(code: errorCode(error) ?? "INTERNAL_ERROR"))
    // A drop under an in-flight request lands here, possibly without a `connectionLost` event.
    if state.phase == .connectionLost { Task { await reconnect() } }
  }

  // MARK: Pairing

  /// "Find nearby Portcullis": asks for Bluetooth, then scans.
  public func findNearby() async {
    var bluetooth = await device.bluetoothState()
    if bluetooth == .unknown || bluetooth == .resetting {
      bluetooth = await firstSettledBluetoothState()
    }
    guard bluetooth == .poweredOn else {
      dispatch(.bluetoothUnavailable)
      return
    }
    await scan()
  }

  private func firstSettledBluetoothState() async -> BluetoothState {
    let stream = device.events()
    return await withTaskGroup(of: BluetoothState.self) { group in
      group.addTask {
        for await event in stream {
          if case .bluetoothState(let value) = event, value != .unknown, value != .resetting { return value }
        }
        return .unknown
      }
      group.addTask { [clock] in
        try? await clock.sleep(for: .seconds(60))
        return .unknown
      }
      let first = await group.next() ?? .unknown
      group.cancelAll()
      return first
    }
  }

  public func scan() async {
    scanTimer?.cancel()
    dispatch(.scanStarted)
    do {
      try await device.scan()
    } catch {
      fail(error)
      return
    }
    scanTimer = Task { [weak self, clock] in
      try? await clock.sleep(for: Self.scanTimeout)
      guard !Task.isCancelled else { return }
      self?.dispatch(.scanTimedOut)
    }
  }

  public func select(_ peripheralId: String) async {
    scanTimer?.cancel()
    device.stopScan()
    dispatch(.selectDevice(peripheralId: peripheralId))
    do {
      try await openSession(peripheralId)
    } catch {
      // Ignore failures of an attempt the user already abandoned (back / close).
      if state.phase == .connecting { fail(error) }
    }
  }

  /// Connect, handshake, `session.open`, set the clock, then pick Ethernet or Wi-Fi.
  private func openSession(_ peripheralId: String) async throws {
    let connected = try await device.connect(peripheralId)
    // Back or Cancel ran while connecting: don't take a lease the user already walked away from.
    guard state.phase == .connecting || state.phase == .connectionLost else {
      await device.disconnect()
      return
    }
    dispatch(.handshakeDone(deviceId: connected.deviceId))
    let opened = try await call(.sessionOpen, SessionOpenResult.self)
    guard opened.device_id.lowercased() == connected.deviceId else { throw SetupError(code: "DEVICE_IDENTITY_CHANGED") }
    if opened.owned {
      dispatch(.sessionReady(online: nil, owned: true))
      return
    }
    // The Pi may not have a real-time clock; TLS validity checks need a sane time.
    _ = try await call(.clockSet, EmptyResult.self, payload: ["unix_ms": date.now.millis])
    if state.phase == .connectionLost {
      if let operationId = state.operationId, state.resumePhase == .joining {
        let operation = try await call(.operationGet, OperationResult.self, payload: ["operation_id": operationId])
        dispatch(.operationUpdated(operation.state, errorCode: operation.error_code))
      }
      let resume = state.resumePhase
      dispatch(.reconnected)
      if resume == .joining {
        Task { await followOperation() }
      } else if resume == .reaching {
        Task { await reach() }
      }
      return
    }
    let online = try await call(.endpointGet, EndpointResult.self).validated().onlineNetwork
    dispatch(.sessionReady(online: online, owned: false))
    // Wi-Fi waits on 15.3a for the user to keep it or pick another network.
    if online?.kind == .ethernet { await reach() }
  }

  private func reconnect() async {
    guard !reconnecting else { return }
    reconnecting = true
    defer { reconnecting = false }
    for _ in 0..<Self.reconnectAttempts where !disposed {
      guard state.phase == .connectionLost, let target = state.device else { return }
      do {
        try await openSession(target.peripheralId)
        return
      } catch {
        fail(error)
      }
      try? await clock.sleep(for: Self.reconnectDelay)
    }
    if state.phase == .connectionLost { dispatch(.failed(code: "SETUP_LEASE_EXPIRED")) }
  }

  /// The setup bar's back button. Leaving the device list also drops the BLE link.
  public func back() async {
    switch SetupMachine.backTarget(state) {
    case .start:
      scanTimer?.cancel()
      device.stopScan()
      await device.disconnect()
      dispatch(.back)
    case .devices:
      if state.phase != .connecting {
        // Release the lease so nothing stays reserved for this phone; not connected is fine.
        _ = try? await call(.sessionCancel, EmptyResult.self, timeout: 5)
      }
      await device.disconnect()
      await scan()
    case .some:
      dispatch(.back)
    case nil:
      break
    }
  }

  /// "Cancel": release the lease so nothing stays half-configured, then start over.
  public func cancel() async {
    await release()
    origin = nil
    dispatch(.reset)
  }

  /// Releases the setup lease and drops the BLE link; pins and cookies stay.
  private func release() async {
    scanTimer?.cancel()
    device.stopScan()
    // Not connected or already gone: the lease expires on its own.
    _ = try? await call(.sessionCancel, EmptyResult.self, timeout: 5)
    await device.disconnect()
  }

  /// 15.6d "Sign in": the claim may have committed although its answer was lost. Releases the lease
  /// and hands the device pinned during setup to `adopt`, which makes it the app's destination, so
  /// its sign-in follows. Unlike `cancel()` the state stays: setup must not fall back to its start
  /// screen while the caller closes it. Without a verified device there is nothing to adopt, and
  /// the caller just closes. Rethrows what `adopt` throws; the screen then stays as it was.
  public func signInAfterLostClaim(adopt: (AdoptableDevice) throws -> Void) async throws {
    await release()
    // Setup was left meanwhile (e.g. an invite link took over): don't switch servers behind its back.
    guard !disposed, let deviceId = state.device?.deviceId, let origin else { return }
    try adopt(AdoptableDevice(deviceId: deviceId, origin: origin))
  }

  /// "Remove from this phone" after a changed identity: drop pins, keys and cookies.
  public func forgetDevice() async {
    let deviceId = state.device?.deviceId
    await device.disconnect()
    if let deviceId { try? device.forget(deviceId) }
    dispatch(.reset)
  }

  // MARK: Wi-Fi

  public func confirmCountry(_ country: String) async {
    dispatch(.countryConfirmed(country))
    await scanWifi(rescan: false)
  }

  public func scanWifi(rescan: Bool = true) async {
    if rescan { dispatch(.rescanWifi) }
    do {
      let result = try await call(.wifiScan, WifiScanResult.self, timeout: 45)
      dispatch(.wifiScanned(SetupProtocol.visibleNetworks(result.networks)))
    } catch {
      fail(error)
    }
  }

  public func join(_ network: ChosenNetwork, password: String) async {
    let operationId = keys()
    dispatch(.join(network, operationId: operationId))
    do {
      var payload: [String: Any] = ["ssid": network.ssid, "country": state.country]
      if !password.isEmpty { payload["password"] = password }
      report(try await call(.wifiConfigure, OperationResult.self, payload: payload, operationId: operationId))
      await followOperation()
    } catch {
      fail(error)
    }
  }

  private func report(_ operation: OperationResult) {
    dispatch(.operationUpdated(operation.state, errorCode: operation.error_code))
  }

  private func followOperation() async {
    let started = date.now
    do {
      while !disposed {
        guard state.phase == .joining, let operationId = state.operationId else {
          if state.phase == .reaching { await reach() }
          return
        }
        if date.now.timeIntervalSince(started) > Self.operationTimeout {
          _ = try await call(.wifiRollback, OperationResult.self, payload: ["operation_id": operationId])
          dispatch(.operationUpdated(.failed, errorCode: "TIMEOUT"))
          return
        }
        try await clock.sleep(for: Self.operationPoll)
        report(try await call(.operationGet, OperationResult.self, payload: ["operation_id": operationId]))
      }
    } catch {
      fail(error)
    }
  }

  /// 15.3a "Continue": keep the network the Pi is already on.
  public func keepNetwork() async {
    dispatch(.keepNetwork)
    await reach()
  }

  /// "Use a different network" (15.3a, 15.5b): pick country and Wi-Fi as for an offline Pi.
  public func pickDifferentNetwork() {
    dispatch(.chooseOtherNetwork)
  }

  /// "Try again" on a failed join: go back to the list so the password can be re-entered.
  public func chooseAnotherNetwork() async {
    if let operationId = state.operationId, state.operationState != .rolledBack {
      // Failed operations are already rolled back by the Pi.
      _ = try? await call(.wifiRollback, OperationResult.self, payload: ["operation_id": operationId])
    }
    await scanWifi(rescan: true)
  }

  // MARK: Trusted local connection

  /// Pins the identity from `endpoint.get` (its BLE key must be the one this Noise session
  /// authenticated), finds the Pi on the LAN and proves TLS against the pinned CA via /health.
  /// Only then is a Wi-Fi candidate committed.
  public func reach() async {
    do {
      dispatch(.reachProgress(.verifying))
      let deviceId = try deviceId
      let endpoint = try await call(.endpointGet, EndpointResult.self).validated()
      _ = try device.trustEndpoint(
        deviceId,
        SetupEndpoint(
          hostname: endpoint.hostname,
          port: endpoint.port,
          caDerBase64: endpoint.ca_der_b64,
          caSha256: endpoint.ca_sha256,
          blePublicKeyBase64: endpoint.ble_public_key_b64
        )
      )
      // The hostname resolves through the OS; the addresses reported over the encrypted BLE
      // channel are the fallback when .local resolution is slow or filtered.
      let candidates =
        [SetupAPI.origin(hostname: endpoint.hostname, port: endpoint.port)]
        + endpoint.addresses.filter { Address.matches($0, #"^\d+\.\d+\.\d+\.\d+$"#) }
        .map { SetupAPI.origin(hostname: $0, port: endpoint.port) }
      var reached: String?
      var lastError: Error = SetupError(code: "NOT_DISCOVERED")
      for candidate in candidates {
        do {
          try await SetupAPI.checkHealth(try SetupAPI.client(deviceId: deviceId, origin: candidate, device: device, timeout: 10))
          reached = candidate
          break
        } catch {
          lastError = error
          if errorCode(error) == "TLS_UNTRUSTED" { throw error }
        }
      }
      guard let reached else { throw lastError }
      origin = reached
      // Handoff order: /health, then network-confirm (harmless on Ethernet), then the claim
      // with the same ticket. A candidate not confirmed before the claim rolls back.
      let ticket = try await call(.claimTicket, ClaimTicketResult.self).ticket
      self.ticket = ticket
      try await SetupAPI.confirmNetwork(try SetupAPI.client(deviceId: deviceId, origin: reached, device: device, ticket: ticket))
      dispatch(.reached)
    } catch {
      fail(error)
    }
  }

  // MARK: Owner

  private func claimTicket() async throws -> String {
    if let ticket { return ticket }
    let fresh = try await call(.claimTicket, ClaimTicketResult.self).ticket
    ticket = fresh
    return fresh
  }

  public func submitOwner(username: String, password: String) async {
    if let invalid = SetupMachine.validateOwner(username: username, password: password) {
      dispatch(.ownerInvalid(invalid))
      return
    }
    let trimmed = username.trimmingCharacters(in: .whitespacesAndNewlines)
    dispatch(.submitOwner(username: trimmed))
    guard let origin, let deviceId = try? deviceId else {
      fail(SetupError(code: "NOT_DISCOVERED"))
      return
    }
    let claim = { (ticket: String) in
      _ = try await SetupAPI.claimOwner(
        try SetupAPI.client(deviceId: deviceId, origin: origin, device: self.device, ticket: ticket, timeout: 30),
        username: trimmed,
        password: password
      )
    }
    do {
      do {
        try await claim(try await claimTicket())
      } catch let error as ApiError where error.status == 401 {
        // A ticket lives five minutes; one fresh ticket covers a slow owner form. If the lease is
        // really gone, minting the new ticket over BLE fails and takes the error path below.
        ticket = nil
        try await claim(try await claimTicket())
      }
      ticket = nil
    } catch {
      if error is SetupError || error is ApiError || (errorCode(error).map { !$0.hasPrefix("NETWORK_") } ?? false) {
        // A definite answer (or no ticket over BLE): the claim did not happen.
        fail(error)
      } else {
        // No answer: the claim may have committed. Recover by signing in.
        dispatch(.claimLost)
      }
      return
    }
    // Harmless to skip; ownership is already committed.
    try? await SetupAPI.completeSetup(try SetupAPI.client(deviceId: deviceId, origin: origin, device: device))
    await device.disconnect()
    dispatch(.claimed)
  }
}
