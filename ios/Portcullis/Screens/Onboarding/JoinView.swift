import PortcullisCore
import SwiftUI

/// "Join via invite": opened by the universal link; pins the Portcullis, then creates the account.
struct JoinView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.l10n) private var t
  let link: String?
  @State private var flow = JoinFlow()
  @State private var started = false
  @State private var username = ""
  @State private var password = ""
  @State private var confirmation = ""
  @State private var adoptError: Error?
  @FocusState private var focus: Int?

  var body: some View {
    let state = flow.state
    NavigationStack {
      Group {
        switch state.phase {
        case .checking, .pinning, .inspecting, .redeeming, .done:
          ScreenScroll {
            Text(t("join.title")).font(.largeTitle.weight(.bold)).foregroundStyle(Color.ink)
            if let adoptError {
              ErrorMessage(error: adoptError)
              SecondaryButton(title: t("join.close"), action: close)
            } else {
              LoadingState(label: t(loadingKey(state.phase)))
            }
          }
        case .invalidLink:
          ScreenScroll {
            EmptyState(icon: "link", title: t("join.invalidTitle"), message: t("join.invalidBody")) {
              PrimaryButton(title: t("join.close"), action: close)
            }
          }
        case .unreachable:
          ScreenScroll {
            EmptyState(icon: "wifi.slash", title: t("join.unreachableTitle"), message: t("join.unreachableBody")) {
              PrimaryButton(title: t("common.retry")) { Task { await flow.retry() } }
              Button(t("join.close"), action: close)
            }
          }
        case .identityMismatch:
          ScreenScroll {
            EmptyState(icon: "exclamationmark.shield", title: t("join.mismatchTitle"), message: t("join.mismatchBody")) {
              SecondaryButton(title: t("join.close"), action: close)
            }
          }
        case .unusable:
          ScreenScroll {
            EmptyState(icon: "ticket", title: t("join.unusableTitle"), message: t("join.unusableBody")) {
              SecondaryButton(title: t("join.close"), action: close)
            }
          }
        case .form: form(state)
        }
      }
      .animation(.easeOut(duration: 0.2), value: state.phase)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          if state.phase != .redeeming && state.phase != .done {
            Button(t("join.close"), action: close)
          }
        }
      }
    }
    .task {
      // The link is read once; it carries a token and is dropped as soon as the flow has it.
      guard !started else { return }
      started = true
      await flow.begin(link)
    }
    .onChange(of: state.phase) { _, phase in
      guard phase == .done, let result = flow.result else { return }
      do {
        try app.adopt(result)
        // Don't wait for a sign-in to close this cover: should the restore fail, the sign-in screen
        // behind it explains why and offers a way forward.
        dismissCover()
      } catch {
        adoptError = error
      }
    }
    .interactiveDismissDisabled(state.phase == .redeeming)
  }

  private func loadingKey(_ phase: JoinPhase) -> String {
    switch phase {
    case .checking: return "join.checking"
    case .pinning: return "join.pinning"
    case .inspecting: return "join.inspecting"
    default: return "join.redeeming"
    }
  }

  private func close() {
    dismissCover()
  }

  @Environment(\.dismiss) private var dismissCover

  @ViewBuilder
  private func form(_ state: JoinState) -> some View {
    let error = state.formError.map { t(formErrorKey($0)) }
    ScreenScroll {
      Text(t("join.chooseTitle")).font(.largeTitle.weight(.bold)).foregroundStyle(Color.ink)
      if let inviter = state.inviter { Copy(t("join.invitedBy", ["inviter": inviter])) }
      if let expiresAt = state.expiresAt { Copy(t("join.expiresAt", ["date": Format.dateTime(expiresAt, t.locale)])) }
      Field(
        label: t("join.username"), text: edited($username),
        error: state.formError == .usernameRequired || state.formError == .usernameTaken ? error : nil, contentType: .username,
        maxLength: Username.maxLength
      ) { focus = 1 }
      Field(
        label: t("join.password"), text: edited($password), secure: true, helper: t("join.passwordHint"),
        error: state.formError == .passwordTooShort || state.formError == .weakPassword ? error : nil, contentType: .newPassword
      ) { focus = 2 }
      .focused($focus, equals: 1)
      Field(
        label: t("join.confirm"), text: edited($confirmation), secure: true,
        error: state.formError == .passwordsDiffer ? error : nil, contentType: .newPassword, submitLabel: .go, onSubmit: submit
      )
      .focused($focus, equals: 2)
      PrimaryButton(title: t("join.submit"), action: submit)
      if state.formError == .rateLimited || state.formError == .failed {
        Notice(tone: .error, title: t("errors.generic"), message: error)
      }
    }
  }

  private func edited(_ binding: Binding<String>) -> Binding<String> {
    Binding(get: { binding.wrappedValue }, set: { binding.wrappedValue = $0; flow.dispatch(.formEdited) })
  }

  private func submit() {
    Task { await flow.submit(username: username, password: password, confirmation: confirmation) }
  }

  private func formErrorKey(_ error: JoinFormError) -> String {
    switch error {
    case .usernameRequired: return "join.errorUsernameRequired"
    case .passwordTooShort: return "join.errorPasswordShort"
    case .passwordsDiffer: return "join.errorPasswordsDiffer"
    case .usernameTaken: return "join.errorUsernameTaken"
    case .weakPassword: return "join.errorWeakPassword"
    case .rateLimited: return "join.errorRateLimited"
    case .failed: return "join.errorFailed"
    }
  }
}
