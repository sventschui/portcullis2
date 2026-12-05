import PortcullisCore
import PortcullisDevice
import SwiftUI

/// "Connect to my Portcullis": a new or replacement phone for an existing account, via OPAQUE.
struct ConnectView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.l10n) private var t
  @Environment(\.dismiss) private var dismiss
  @State private var flow = ConnectFlow()
  @State private var address = ""
  @State private var addressInvalid = false
  @State private var username = ""
  @State private var password = ""
  @State private var lostPhones = false
  @State private var adoptError: Error?
  @FocusState private var passwordFocused: Bool

  var body: some View {
    let state = flow.state
    Group {
      switch state.phase {
      case .discover: discover(state)
      case .checking: ScreenScroll { LoadingState(label: t("connect.checking")) }
      case .unreachable:
        ScreenScroll {
          EmptyState(icon: "wifi.slash", title: t("connect.unreachableTitle"), message: t("connect.unreachableBody")) {
            PrimaryButton(title: t("connect.tryAgain")) { Task { await flow.retry() } }
            Button(t("connect.back")) { flow.dispatch(.back) }
          }
        }
      case .unowned, .wrongDevice:
        ScreenScroll {
          EmptyState(
            icon: "questionmark.shield",
            title: t(state.phase == .unowned ? "connect.unownedTitle" : "connect.wrongDeviceTitle"),
            message: t(state.phase == .unowned ? "connect.unownedBody" : "connect.wrongDeviceBody")
          ) {
            SecondaryButton(title: t("connect.back")) { flow.dispatch(.back) }
          }
        }
      case .credentials: credentials(state)
      case .verifying, .signingIn, .done:
        ScreenScroll {
          LoadingState(label: t(state.phase == .verifying ? "connect.working" : "connect.signingIn"))
          ErrorMessage(error: adoptError)
        }
      case .verificationFailed:
        ScreenScroll {
          TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = ConnectMachine.cooldownRemainingSeconds(state, now: context.date)
            EmptyState(icon: "exclamationmark.shield", title: t("connect.verifyFailedTitle"), message: t("connect.verifyFailedBody")) {
              SecondaryButton(
                title: seconds > 0 ? t("connect.startOverIn", ["seconds": String(seconds)]) : t("connect.startOver"),
                disabled: seconds > 0
              ) { flow.dispatch(.startOver(now: Date())) }
              Button(t("connect.close")) { dismiss() }
            }
          }
        }
      case .rejected, .rateLimited, .failed:
        let key = state.phase == .rejected ? "rejected" : state.phase == .rateLimited ? "rateLimited" : "failed"
        ScreenScroll {
          EmptyState(icon: "wifi.slash", title: t("connect.\(key)Title"), message: t("connect.\(key)Body")) {
            PrimaryButton(title: t("connect.tryAgain")) { flow.dispatch(.retry) }
            Button(t("connect.close")) { dismiss() }
          }
        }
      }
    }
    .animation(.easeOut(duration: 0.2), value: state.phase)
    .navigationBarTitleDisplayMode(.inline)
    .onChange(of: state.phase == .discover, initial: true) { _, browsing in
      // Bonjour browsing runs only while the list is shown.
      if browsing { flow.startBrowsing() } else { flow.stopBrowsing() }
    }
    .onDisappear { flow.stopBrowsing() }
    .onChange(of: state.phase) { _, phase in
      // Switches the app to the connected device, which replaces this screen.
      guard phase == .done, let result = flow.result else { return }
      do { try app.adopt(result) } catch { adoptError = error }
    }
  }

  @ViewBuilder
  private func discover(_ state: ConnectState) -> some View {
    ScreenScroll {
      Text(t("connect.title")).font(.largeTitle.weight(.bold)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
      Copy(t("connect.body"))
      SectionHeader(t("connect.devicesTitle"))
      if state.errorCode != nil {
        Notice(tone: .warning, title: t("connect.browseFailedTitle"), message: t("connect.browseFailedBody"))
      } else if state.devices.isEmpty {
        if state.browsing {
          LoadingState(label: t("connect.scanning"))
        } else {
          EmptyState(icon: "server.rack", title: t("connect.emptyTitle"), message: t("connect.emptyBody"))
        }
      } else {
        GroupCard {
          ForEach(state.devices, id: \.name) { device in
            ListRow(icon: "server.rack", title: device.name, subtitle: device.host) {
              Task { await flow.choose(device) }
            }
          }
        }
      }
      SectionHeader(t("connect.manualTitle"))
      Card {
        Field(
          label: t("connect.manualLabel"), text: $address, helper: t("connect.manualHint"),
          error: addressInvalid ? t("connect.manualInvalid") : nil, keyboard: .URL, submitLabel: .go, onSubmit: chooseAddress
        )
        .onChange(of: address) { addressInvalid = false }
        SecondaryButton(title: t("connect.manualAction"), disabled: address.trimmingCharacters(in: .whitespaces).isEmpty, action: chooseAddress)
      }
      Button(t("connect.close")) { dismiss() }.frame(maxWidth: .infinity)
    }
  }

  private func chooseAddress() {
    guard let endpoint = Address.parseManual(address) else {
      addressInvalid = true
      return
    }
    Task { await flow.choose(endpoint) }
  }

  @ViewBuilder
  private func credentials(_ state: ConnectState) -> some View {
    let canSubmit = !username.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
    ScreenScroll {
      Text(t("connect.credentialsTitle")).font(.largeTitle.weight(.bold)).foregroundStyle(Color.ink)
      Copy(t("connect.credentialsFor", ["name": state.target?.name ?? state.target?.endpoint.host ?? ""]))
      Field(label: t("connect.username"), text: $username, contentType: .username) { passwordFocused = true }
      Field(label: t("connect.password"), text: $password, secure: true, contentType: .password, submitLabel: .go, onSubmit: submit)
        .focused($passwordFocused)
      Card {
        SettingRow(label: t("connect.lostPhones"), isOn: lostPhones) { lostPhones = $0 }
        Copy(t("connect.lostPhonesBody"))
      }
      PrimaryButton(title: t("connect.submit"), disabled: !canSubmit, action: submit)
      Button(t("connect.back")) { flow.dispatch(.back) }.frame(maxWidth: .infinity)
    }
  }

  private func submit() {
    guard !username.trimmingCharacters(in: .whitespaces).isEmpty, !password.isEmpty else { return }
    // The password is handed to the flow once and not kept in view state.
    let secret = password
    password = ""
    Task { await flow.submit(username: username, password: secret, signOutOtherPhones: lostPhones) }
  }
}
