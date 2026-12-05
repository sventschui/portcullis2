import PortcullisCore
import PortcullisDevice
import SwiftUI

/// First-device setup over BLE (Figma "15 · Secure device setup"). The screen always follows the
/// controller's phase; each phase fades in instead of hard-cutting from the previous one.
struct SetupFlowView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.l10n) private var t
  @Environment(\.dismiss) private var dismiss
  @State private var controller = SetupController()
  @State private var signingIn = false
  @State private var signInError: Error?

  var body: some View {
    let state = controller.state
    let step = SetupMachine.step(for: state.phase)
    SetupScaffold(
      step: step.step,
      label: t("setup.step.\(step.label)"),
      onBack: SetupMachine.backTarget(state) != nil ? { Task { await controller.back() } } : nil,
      onClose: state.phase != .done && state.phase != .claiming && !signingIn ? { Task { await close() } } : nil
    ) {
      content(state)
    } footer: {
      footer(state)
    }
    .animation(.easeOut(duration: 0.2), value: state.phase)
    .onAppear { controller.attach() }
    .onDisappear { controller.detach() }
    .interactiveDismissDisabled()
  }

  private func close() async {
    await controller.cancel()
    dismiss()
  }

  // MARK: Content per phase

  @ViewBuilder
  private func content(_ state: SetupState) -> some View {
    switch SetupMachine.screen(for: state.phase) {
    case .start: StartContent(phase: state.phase)
    case .nearby: NearbyContent(state: state, controller: controller)
    case .wifi: WifiContent(state: state, controller: controller)
    case .network: NetworkContent(state: state)
    case .owner: OwnerContent(state: state, controller: controller)
    case .done: DoneContent(state: state)
    }
  }

  @ViewBuilder
  private func footer(_ state: SetupState) -> some View {
    switch state.phase {
    case .start:
      StartFooter(controller: controller)
    case .bluetoothOff:
      PrimaryButton(title: t("setup.start.openSettings")) { openSettings() }
    case .noDevice:
      PrimaryButton(title: t("setup.nearby.scanAgain")) { Task { await controller.scan() } }
    case .pairingFailed:
      PrimaryButton(title: t("setup.nearby.retryPairing")) { retry(state) }
    case .connecting:
      SecondaryButton(title: t("common.cancel")) { Task { await controller.back() } }
    case .windowClosed:
      PrimaryButton(title: t("common.retry")) { retry(state) }
    case .busy:
      PrimaryButton(title: t("setup.nearby.checkAgain")) { retry(state) }
      Button(t("setup.nearby.chooseAnother")) { Task { await controller.back() } }
    case .connectionLost:
      SecondaryButton(title: t("setup.nearby.cancelSetup")) { Task { await controller.cancel() } }
    case .leaseExpired:
      PrimaryButton(title: t("setup.nearby.startAgain")) { Task { await controller.cancel() } }
    case .identityChanged:
      PrimaryButton(title: t("setup.nearby.chooseAnother")) { Task { await controller.back() } }
      SecondaryButton(title: t("setup.nearby.remove"), role: .destructive) { Task { await controller.forgetDevice() } }
    case .alreadyOnline:
      PrimaryButton(title: t("setup.wifi.keepNetwork")) { Task { await controller.keepNetwork() } }
      Button(t("setup.wifi.otherNetwork")) { controller.pickDifferentNetwork() }
    case .wifiFailed:
      if state.reusing {
        PrimaryButton(title: t("common.retry")) { Task { await controller.reach() } }
        if state.online?.kind == .wifi {
          Button(t("setup.wifi.otherNetwork")) { controller.pickDifferentNetwork() }
        }
      } else {
        PrimaryButton(title: t("setup.network.selectWifi")) { Task { await controller.chooseAnotherNetwork() } }
      }
    case .verifyFailed:
      PrimaryButton(title: t("setup.network.startOver")) { Task { await controller.cancel() } }
      Button(t("common.retry")) { Task { await controller.reach() } }
    case .joining:
      SecondaryButton(title: t("common.cancel")) { Task { await controller.chooseAnotherNetwork() } }
    case .reaching:
      Footnote(t("setup.network.autoContinue"))
    case .claimLost:
      PrimaryButton(title: t("setup.owner.signIn"), loading: signingIn) { signInAfterLostClaim() }
      ErrorMessage(error: signInError)
    case .done:
      DoneFooter(state: state, origin: controller.origin)
    default:
      // Wi-Fi and owner forms own their footers (they hold the typed values).
      EmptyView()
    }
  }

  private func retry(_ state: SetupState) {
    Task {
      if let device = state.device { await controller.select(device.peripheralId) } else { await controller.scan() }
    }
  }

  private func openSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
  }

  /// The claim may have committed although its answer was lost: sign in to the pinned device.
  private func signInAfterLostClaim() {
    signingIn = true
    signInError = nil
    Task {
      do {
        try await controller.signInAfterLostClaim { try app.adopt($0) }
        // The new session has no cookie, so `RootView` sees no sign-in that would close setup.
        dismiss()
      } catch {
        signInError = error
        signingIn = false
      }
    }
  }
}

// MARK: 15.1 Start · 15.1b Bluetooth off

private struct StartContent: View {
  @Environment(\.l10n) private var t
  let phase: SetupPhase

  var body: some View {
    if phase == .bluetoothOff {
      FeatureIcon(symbol: "antenna.radiowaves.left.and.right.slash", tone: .warning)
      ScreenTitle(
        tone: .warning, eyebrow: t("setup.start.bluetoothOffEyebrow"), title: t("setup.start.bluetoothOffTitle"),
        message: t("setup.start.bluetoothOffBody"))
      Notice(tone: .warning, title: t("setup.start.allowTitle"), message: t("setup.start.allowBody"))
    } else {
      FeatureIcon(symbol: "powerplug")
      ScreenTitle(eyebrow: t("setup.start.eyebrow"), title: t("setup.start.title"), message: t("setup.start.body"))
      Notice(title: t("setup.start.requiredTitle"), message: t("setup.start.requiredBody"))
    }
  }
}

private struct StartFooter: View {
  @Environment(\.l10n) private var t
  let controller: SetupController
  @State private var busy = false

  var body: some View {
    PrimaryButton(title: t("setup.start.find"), loading: busy) {
      Task {
        busy = true
        await controller.findNearby()
        busy = false
      }
    }
  }
}

// MARK: 15.2 Nearby devices · 15.2d Connecting securely

private struct NearbyContent: View {
  @Environment(\.l10n) private var t
  let state: SetupState
  let controller: SetupController

  var body: some View {
    let deviceName = state.device?.name.isEmpty == false ? state.device!.name : t("setup.nearby.yourPortcullis")
    switch state.phase {
    case .noDevice:
      FeatureIcon(symbol: "magnifyingglass", tone: .warning)
      ScreenTitle(tone: .warning, eyebrow: t("setup.nearby.eyebrow"), title: t("setup.nearby.noDeviceTitle"), message: t("setup.nearby.noDeviceBody"))
      Notice(tone: .warning, title: t("setup.nearby.noSignalTitle"), message: t("setup.nearby.noSignalBody"))
    case .pairingFailed:
      FeatureIcon(symbol: "personalhotspot.slash", tone: .warning)
      ScreenTitle(tone: .warning, eyebrow: t("setup.nearby.pairingEyebrow"), title: t("setup.nearby.pairingTitle"), message: t("setup.nearby.pairingBody"))
      Notice(tone: .neutral, icon: "lock", title: t("setup.nearby.noChangesTitle"), message: t("setup.nearby.noChangesBody"))
    case .connecting:
      FeatureIcon(symbol: "lock")
      ScreenTitle(eyebrow: t("setup.nearby.secureEyebrow"), title: t("setup.nearby.secureTitle"), message: t("setup.nearby.secureBody"))
      InsetGroup(padded: true) {
        Text(state.device?.name.isEmpty == false ? state.device!.name : t("common.portcullis")).font(.headline)
        ForEach(ConnectStep.allCases, id: \.self) { step in
          ProgressStep(label: t("setup.nearby.\(stepKey(step))"), state: stepState(step, current: state.connectStep))
        }
      }
    case .windowClosed:
      FeatureIcon(symbol: "timer", tone: .warning)
      ScreenTitle(tone: .warning, eyebrow: t("setup.nearby.closedEyebrow"), title: t("setup.nearby.closedTitle"), message: t("setup.nearby.closedBody"))
      Notice(tone: .warning, title: t("setup.nearby.restartTitle"), message: t("setup.nearby.restartBody"))
    case .busy:
      FeatureIcon(symbol: "iphone", tone: .warning)
      ScreenTitle(tone: .warning, eyebrow: t("setup.nearby.busyEyebrow"), title: t("setup.nearby.busyTitle"), message: t("setup.nearby.busyBody"))
      Notice(tone: .warning, title: t("setup.nearby.busyNoticeTitle"), message: t("setup.nearby.busyNoticeBody"))
    case .connectionLost:
      FeatureIcon(symbol: "arrow.triangle.2.circlepath", tone: .neutral)
      ScreenTitle(tone: .neutral, eyebrow: t("setup.nearby.lostEyebrow"), title: t("setup.nearby.lostTitle"), message: t("setup.nearby.lostBody"))
      InsetGroup(padded: true) {
        Text(t("setup.nearby.resuming")).font(.headline)
        ProgressStep(label: t("setup.nearby.lookingFor", ["name": deviceName]), state: .active)
        Text(t("setup.nearby.placeKept")).font(.footnote).foregroundStyle(Color.muted)
      }
    case .leaseExpired:
      FeatureIcon(symbol: "clock.arrow.circlepath", tone: .neutral)
      ScreenTitle(tone: .neutral, eyebrow: t("setup.nearby.expiredEyebrow"), title: t("setup.nearby.expiredTitle"), message: t("setup.nearby.expiredBody"))
      Notice(tone: .neutral, icon: "lock", title: t("setup.nearby.nothingChangedTitle"), message: t("setup.nearby.nothingChangedBody"))
    case .identityChanged:
      FeatureIcon(symbol: "xmark.shield", tone: .error)
      ScreenTitle(tone: .error, eyebrow: t("setup.nearby.identityEyebrow"), title: t("setup.nearby.identityTitle"), message: t("setup.nearby.identityBody"))
      Notice(tone: .error, title: t("setup.nearby.identityNoticeTitle"), message: t("setup.nearby.identityNoticeBody"))
    case .devices:
      FeatureIcon(symbol: "dot.radiowaves.left.and.right")
      ScreenTitle(eyebrow: t("setup.nearby.eyebrow"), title: t("setup.nearby.chooseTitle"), message: t("setup.nearby.chooseBody"))
      InsetGroup {
        ForEach(state.devices, id: \.peripheralId) { device in
          ListRow(icon: "wifi.router", title: device.name.isEmpty ? t("common.portcullis") : device.name, subtitle: t("setup.nearby.ready")) {
            Task { await controller.select(device.peripheralId) }
          }
          .accessibilityHint(t("setup.nearby.pairHint"))
          if device != state.devices.last { Divider().padding(.leading, 64) }
        }
      }
    default:
      FeatureIcon(symbol: "dot.radiowaves.left.and.right")
      ScreenTitle(eyebrow: t("setup.nearby.eyebrow"), title: t("setup.nearby.chooseTitle"), message: t("setup.nearby.looking"))
      InsetGroup {
        HStack(spacing: Space.m) {
          ProgressView().controlSize(.large)
          VStack(alignment: .leading, spacing: Space.xs) {
            Text(t("setup.nearby.searching")).font(.headline)
            Text(t("setup.nearby.searchingBody")).font(.subheadline).foregroundStyle(Color.muted)
          }
        }
        .padding(Space.m)
      }
    }
  }

  private func stepKey(_ step: ConnectStep) -> String {
    switch step {
    case .found: return "stepFound"
    case .encrypting: return "stepEncrypting"
    case .remembering: return "stepRemembering"
    }
  }

  private func stepState(_ step: ConnectStep, current: ConnectStep) -> StepState {
    step.rawValue < current.rawValue ? .done : step == current ? .active : .pending
  }
}

// MARK: 15.3 Country · 15.3a Already online · 15.4 Wi-Fi

private struct WifiContent: View {
  @Environment(\.l10n) private var t
  let state: SetupState
  let controller: SetupController
  @State private var country: String?
  @State private var pickingCountry = false
  @State private var password = ""
  @State private var hiddenSSID = ""
  @State private var hiddenOpen = false

  var body: some View {
    let selected = country ?? state.country
    switch state.phase {
    case .alreadyOnline:
      let ssid = state.online?.ssid
      FeatureIcon(symbol: "wifi", tone: .success)
      ScreenTitle(eyebrow: t("setup.wifi.eyebrow"), title: t("setup.wifi.onlineTitle"),
        message: t("setup.wifi.onlineBody", ["ssid": ssid ?? t("setup.wifi.onlineUnnamed")]))
      InsetGroup { ListRow(icon: "wifi", title: ssid ?? t("setup.done.network"), subtitle: t("setup.wifi.onlineConnected")) }
      Notice(icon: "iphone", title: t("setup.wifi.onlineSameTitle"), message: t("setup.wifi.onlineSameBody"))
    case .country:
      FeatureIcon(symbol: "globe")
      ScreenTitle(eyebrow: t("setup.wifi.eyebrow"), title: t("setup.wifi.countryTitle"), message: t("setup.wifi.countryBody"))
      VStack(alignment: .leading, spacing: Space.s) {
        Text(t("setup.wifi.country")).font(.subheadline.weight(.medium))
        Button {
          pickingCountry = true
        } label: {
          HStack {
            Text(countryLabel(selected)).foregroundStyle(Color.ink)
            Spacer()
            Image(systemName: "chevron.up.chevron.down").foregroundStyle(Color.muted)
          }
          .padding(.horizontal, Space.m)
          .frame(minHeight: 50)
          .background(Color.card, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
        }
        .buttonStyle(.plain)
        Text(t("setup.wifi.countryHelper")).font(.footnote).foregroundStyle(Color.muted)
      }
      .sheet(isPresented: $pickingCountry) {
        CountryPicker(selected: selected) { country = $0 }
      }
      PrimaryButton(title: t("setup.wifi.startScan")) { Task { await controller.confirmCountry(selected) } }
    case .wifiEmpty:
      FeatureIcon(symbol: "wifi.slash", tone: .warning)
      ScreenTitle(tone: .warning, eyebrow: t("setup.wifi.eyebrow"), title: t("setup.wifi.chooseTitle"), message: t("setup.wifi.chooseBody"))
      Notice(tone: .warning, title: t("setup.wifi.emptyTitle"), message: t("setup.wifi.emptyBody"))
      PrimaryButton(title: t("setup.wifi.scanAgain")) { Task { await controller.scanWifi() } }
      hiddenButton(t("setup.wifi.hiddenInsteadEmpty"))
    case .wifiList:
      FeatureIcon(symbol: "wifi")
      ScreenTitle(eyebrow: t("setup.wifi.eyebrow"), title: t("setup.wifi.chooseTitle"), message: t("setup.wifi.chooseBody"))
      InsetGroup {
        ForEach(state.networks, id: \.ssid) { network in
          let supported = SetupProtocol.isSupportedNetwork(network.security)
          ListRow(
            icon: "wifi", title: network.ssid, subtitle: describe(network),
            action: supported ? { choose(network) } : nil
          )
          .opacity(supported ? 1 : 0.5)
          if network != state.networks.last { Divider().padding(.leading, 64) }
        }
      }
      hiddenButton(t("setup.wifi.hiddenInstead"))
    case .wifiPassword:
      let network = state.network
      FeatureIcon(symbol: "ellipsis.rectangle")
      ScreenTitle(eyebrow: t("setup.wifi.eyebrow"), title: t("setup.wifi.passwordTitle"), message: t("setup.wifi.passwordBody", ["ssid": network?.ssid ?? ""]))
      InsetGroup { ListRow(icon: "wifi", title: network?.ssid ?? "", subtitle: network.map { securityLabel($0.security) }) }
      Field(label: t("setup.wifi.password"), text: limited($password, 63), secure: true, helper: t("setup.wifi.passwordHelper"), contentType: .password,
        submitLabel: .join) {
        join(network)
      }
      PrimaryButton(title: t("setup.wifi.connect"), disabled: network == nil || password.count < 8) { join(network) }
      Footnote(t("setup.wifi.notStored"))
    case .wifiHidden:
      let ready = !hiddenSSID.trimmingCharacters(in: .whitespaces).isEmpty && (hiddenOpen || password.count >= 8)
      FeatureIcon(symbol: "wifi.exclamationmark")
      ScreenTitle(eyebrow: t("setup.wifi.eyebrow"), title: t("setup.wifi.hiddenTitle"), message: t("setup.wifi.hiddenBody"))
      Field(label: t("setup.wifi.networkName"), text: limited($hiddenSSID, 32), placeholder: t("setup.wifi.networkNamePlaceholder"))
      Picker(t("setup.wifi.security"), selection: $hiddenOpen) {
        Text(t("setup.wifi.securityPersonal")).tag(false)
        Text(t("setup.wifi.securityOpen")).tag(true)
      }
      .pickerStyle(.segmented)
      if !hiddenOpen {
        Field(label: t("setup.wifi.password"),
          text: limited($password, 63), secure: true, contentType: .password, placeholder: t("setup.wifi.passwordPlaceholder"))
      }
      PrimaryButton(title: t("setup.wifi.connect"), disabled: !ready) {
        Task {
          await controller.join(
            ChosenNetwork(ssid: hiddenSSID.trimmingCharacters(in: .whitespaces), security: hiddenOpen ? "" : "wpa2", hidden: true),
            password: hiddenOpen ? "" : password)
        }
      }
      Footnote(t("setup.wifi.sentEncrypted"))
    default:
      FeatureIcon(symbol: "magnifyingglass")
      ScreenTitle(eyebrow: t("setup.wifi.eyebrow"), title: t("setup.wifi.chooseTitle"), message: t("setup.wifi.scanningBody"))
      InsetGroup {
        HStack(spacing: Space.m) {
          ProgressView().controlSize(.large)
          VStack(alignment: .leading, spacing: Space.xs) {
            Text(t("setup.wifi.scanning")).font(.headline)
            Text(t("setup.wifi.scanningHint")).font(.subheadline).foregroundStyle(Color.muted)
          }
        }
        .padding(Space.m)
      }
      hiddenButton(t("setup.wifi.hiddenInstead"))
    }
  }

  private func hiddenButton(_ title: String) -> some View {
    Button(title) {
      password = ""
      controller.dispatch(.chooseHidden)
    }
    .frame(maxWidth: .infinity)
  }

  private func choose(_ network: WifiNetwork) {
    password = ""
    if SetupProtocol.isOpenNetwork(network.security) {
      Task { await controller.join(ChosenNetwork(ssid: network.ssid, security: network.security, hidden: false), password: "") }
    } else {
      controller.dispatch(.chooseNetwork(network))
    }
  }

  private func join(_ network: ChosenNetwork?) {
    guard let network, password.count >= 8 else { return }
    Task { await controller.join(network, password: password) }
  }

  private func limited(_ binding: Binding<String>, _ maximum: Int) -> Binding<String> {
    Binding(get: { binding.wrappedValue }, set: { binding.wrappedValue = String($0.prefix(maximum)) })
  }

  private func countryLabel(_ code: String) -> String {
    t("setup.wifi.countryOption", ["name": Countries.name(code, t.locale), "code": code])
  }

  private func securityLabel(_ security: String) -> String {
    SetupProtocol.securityKey(security).map { t("setup.wifi.securityLabel.\($0)") } ?? security
  }

  /// "WPA2 · Strong signal".
  private func describe(_ network: WifiNetwork) -> String {
    "\(securityLabel(network.security))\(t("common.listSeparator"))\(t("setup.wifi.signal.\(SetupProtocol.signalKey(network))"))"
  }
}

private struct CountryPicker: View {
  @Environment(\.l10n) private var t
  @Environment(\.dismiss) private var dismiss
  let selected: String
  let onSelect: (String) -> Void

  var body: some View {
    NavigationStack {
      ScrollViewReader { proxy in
        List(Countries.all, id: \.code) { country in
          Button {
            onSelect(country.code)
            dismiss()
          } label: {
            HStack {
              Text(t("setup.wifi.countryOption", ["name": Countries.name(country.code, t.locale), "code": country.code]))
                .foregroundStyle(Color.ink)
              Spacer()
              if country.code == selected {
                Image(systemName: "checkmark").foregroundStyle(Color.accent).fontWeight(.semibold)
              }
            }
          }
          .accessibilityAddTraits(country.code == selected ? .isSelected : [])
        }
        .onAppear { proxy.scrollTo(selected, anchor: .center) }
      }
      .navigationTitle(t("setup.wifi.country"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button(t("common.done")) { dismiss() } } }
    }
  }
}

// MARK: 15.4f Joining · 15.5 Reaching · 15.5b/c failures

private struct NetworkContent: View {
  @Environment(\.l10n) private var t
  let state: SetupState

  var body: some View {
    let ssid = state.network?.ssid ?? t("setup.network.theNetwork")
    switch state.phase {
    case .wifiFailed:
      FeatureIcon(symbol: "wifi.slash", tone: .error)
      ScreenTitle(
        tone: .error, eyebrow: t("setup.network.eyebrow"), title: t("setup.network.failedTitle"),
        message: state.reusing
          ? t("setup.network.failedWired")
          : state.errorCode == "WRONG_PASSWORD" ? t("setup.network.failedPassword") : t("setup.network.failedRange")
      )
      Notice(
        tone: .error, title: state.reusing ? t("setup.network.failedLocal") : t("setup.network.failedWifi"),
        message: t("setup.network.failure.\(SetupProtocol.networkFailureKey(state.errorCode))"))
    case .verifyFailed:
      FeatureIcon(symbol: "exclamationmark.shield", tone: .error)
      ScreenTitle(tone: .error, eyebrow: t("setup.network.verifyEyebrow"), title: t("setup.network.verifyTitle"), message: t("setup.network.verifyBody"))
      Notice(tone: .neutral, icon: "lock", title: t("setup.network.nothingSentTitle"), message: t("setup.network.nothingSentBody"))
    case .joining:
      FeatureIcon(symbol: "wifi")
      ScreenTitle(eyebrow: t("setup.network.joiningEyebrow"), title: t("setup.network.joiningTitle", ["ssid": ssid]), message: t("setup.network.joiningBody"))
      InsetGroup(padded: true) {
        Text(ssid).font(.headline)
        ForEach(Array(["stepSent", "stepJoining", "stepAddress"].enumerated()), id: \.offset) { index, label in
          ProgressStep(label: t("setup.network.\(label)"), state: joinStep(index))
        }
      }
    default:
      let first = state.online?.kind == .ethernet ? "stepNetworkConnected" : "stepWifiConnected"
      FeatureIcon(symbol: "network")
      ScreenTitle(
        eyebrow: t("setup.network.eyebrow"), title: t("setup.network.onlineTitle"),
        message: state.reusing ? t("setup.network.onlineWired") : t("setup.network.onlineWifi"))
      InsetGroup(padded: true) {
        Text(t("setup.network.progress")).font(.headline)
        ProgressStep(label: t("setup.network.\(first)"), state: .done)
        ProgressStep(label: t("setup.network.stepAddressReceived"), state: .done)
        ProgressStep(label: t("setup.network.stepPreparing"), state: .active)
      }
    }
  }

  private func joinStep(_ index: Int) -> StepState {
    let order: [OperationState] = [.pending, .linkConnected, .addressReady]
    let current = (order.firstIndex(of: state.operationState ?? .pending) ?? 0) + 1
    return index < current ? .done : index == current ? .active : .pending
  }
}

// MARK: 15.6 Owner · 15.6d Claim lost

private struct OwnerContent: View {
  @Environment(\.l10n) private var t
  let state: SetupState
  let controller: SetupController
  @State private var username = ""
  @State private var password = ""

  var body: some View {
    if state.phase == .claimLost {
      FeatureIcon(symbol: "person.crop.circle.badge.questionmark", tone: .neutral)
      ScreenTitle(tone: .neutral, eyebrow: t("setup.owner.checkEyebrow"), title: t("setup.owner.checkTitle"), message: t("setup.owner.checkBody"))
      Notice(title: t("setup.owner.trySignInTitle"), message: t("setup.owner.trySignInBody"))
    } else {
      let claiming = state.phase == .claiming
      let minimum = String(SetupMachine.minimumPasswordLength)
      FeatureIcon(symbol: "person.badge.plus")
      ScreenTitle(eyebrow: t("setup.owner.eyebrow"), title: t("setup.owner.title"), message: t("setup.owner.body"))
      Field(
        label: t("setup.owner.username"), text: edited($username, 128),
        error: state.ownerError == .usernameTaken
          ? t("setup.owner.usernameTaken") : state.ownerError == .invalid ? t("setup.owner.usernameRequired") : nil,
        contentType: .username
      )
      .disabled(claiming)
      Field(
        label: t("setup.owner.password"), text: edited($password, 1024), secure: true,
        helper: t("setup.owner.passwordHint", ["count": minimum]),
        error: state.ownerError == .passwordTooShort ? t("setup.owner.passwordTooShort", ["count": minimum]) : nil,
        contentType: .newPassword, submitLabel: .done
      )
      .disabled(claiming)
      PrimaryButton(
        title: claiming ? t("setup.owner.creating") : t("setup.owner.create"), loading: claiming,
        disabled: username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty
      ) {
        Task {
          await controller.submitOwner(username: username, password: password)
          if controller.state.phase == .done { password = "" }
        }
      }
      Footnote(claiming ? t("setup.owner.keepOpen") : t("setup.owner.trustedNote"))
    }
  }

  private func edited(_ binding: Binding<String>, _ maximum: Int) -> Binding<String> {
    Binding(
      get: { binding.wrappedValue },
      set: {
        binding.wrappedValue = String($0.prefix(maximum))
        controller.dispatch(.ownerEdited)
      })
  }
}

// MARK: 15.7 Done

private struct DoneContent: View {
  @Environment(\.l10n) private var t
  let state: SetupState

  var body: some View {
    let wired = state.reusing && state.online?.kind == .ethernet
    let networkName = (state.reusing ? state.online?.ssid : state.network?.ssid) ?? t("setup.done.network")
    FeatureIcon(symbol: "checkmark", tone: .success)
    ScreenTitle(eyebrow: t("setup.done.eyebrow"), title: t("setup.done.title"), message: t("setup.done.body"))
    InsetGroup {
      ListRow(icon: "wifi.router", title: state.device?.name.isEmpty == false ? state.device!.name : t("common.portcullis"), subtitle: t("setup.done.paired"))
      Divider().padding(.leading, 64)
      ListRow(icon: wired ? "network" : "wifi", title: wired ? t("setup.done.wired") : networkName, subtitle: t("setup.done.online"))
      Divider().padding(.leading, 64)
      ListRow(icon: "person", title: state.username ?? "", subtitle: t("setup.done.owner"))
    }
  }
}

private struct DoneFooter: View {
  @Environment(AppModel.self) private var app
  @Environment(\.l10n) private var t
  @Environment(\.dismiss) private var dismiss
  let state: SetupState
  let origin: String?
  @State private var busy = false
  @State private var error: Error?

  var body: some View {
    PrimaryButton(title: t("setup.done.goHome"), loading: busy) {
      guard let deviceId = state.device?.deviceId, let origin else { return }
      busy = true
      error = nil
      do {
        // Switches the app to this device; its session cookie is already in the device jar.
        try app.adopt(AdoptableDevice(deviceId: deviceId, origin: origin))
        // Don't wait for a sign-in to close setup: should the restore fail, the sign-in screen
        // behind it explains why and offers a way forward.
        dismiss()
      } catch {
        self.error = error
        busy = false
      }
    }
    Footnote(t("setup.done.saved"))
    ErrorMessage(error: error)
  }
}
