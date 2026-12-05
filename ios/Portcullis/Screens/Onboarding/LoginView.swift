import PortcullisAPI
import PortcullisCore
import SwiftUI

/// Welcome (no server yet: set up a new Portcullis or connect with an account) or sign-in.
struct LoginView: View {
  @Environment(AppModel.self) private var app
  @Binding var showSetup: Bool

  var body: some View {
    if app.session.api == nil {
      WelcomeView(showSetup: $showSetup)
    } else {
      SignInView(session: app.session, showSetup: $showSetup)
    }
  }
}

enum SignedOutRoute: Hashable {
  case connect, server
}

private struct WelcomeView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.l10n) private var t
  @Binding var showSetup: Bool

  var body: some View {
    ScreenScroll {
      HStack(spacing: Space.s) {
        Image(systemName: "cat").font(.system(size: 34, weight: .semibold)).foregroundStyle(Color.accent)
        Wordmark()
      }
      .padding(.bottom, Space.xl)
      Text(t("login.welcome")).font(.largeTitle.weight(.bold)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
      Text(t("login.welcomeBody")).font(.title3).foregroundStyle(Color.muted)
      VStack(spacing: Space.m) {
        PrimaryButton(title: t("login.setUpNew")) { showSetup = true }
        NavigationLink(value: SignedOutRoute.connect) {
          Text(t("login.connectAccount")).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
      }
      .padding(.top, Space.xl)
      Copy(t("login.sameWifi")).padding(.top, Space.l)
      ErrorMessage(error: app.session.restoreError)
    }
    .navigationDestination(for: SignedOutRoute.self, destination: SignedOutDestination.init)
    .toolbar(.hidden, for: .navigationBar)
  }
}

private struct SignedOutDestination: View {
  let route: SignedOutRoute
  var body: some View {
    switch route {
    case .connect: ConnectView()
    case .server: ServerView()
    }
  }
}

private struct SignInView: View {
  @Environment(\.l10n) private var t
  let session: SessionModel
  @Binding var showSetup: Bool
  @State private var authInfo: Query<AuthInfo>
  @State private var username = ""
  @State private var password = ""
  @State private var busy = false
  @State private var error: Error?
  @FocusState private var focus: Bool

  init(session: SessionModel, showSetup: Binding<Bool>) {
    self.session = session
    _showSetup = showSetup
    _authInfo = State(initialValue: session.query(QueryKey("auth-info")) { api in try await api.call { try await $0.getAuthInfo().ok.body.json } })
  }

  private var canSubmit: Bool {
    !busy && authInfo.data != nil && !username.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
  }

  var body: some View {
    ScreenScroll {
      Image(systemName: "lock")
        .font(.system(size: 46, weight: .semibold))
        .foregroundStyle(Color.accent)
        .padding(.bottom, Space.l)
        .accessibilityHidden(true)
      Text(t("login.title")).font(.largeTitle.weight(.bold)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
      Text(t("login.signInTo", ["host": session.api?.host ?? ""])).font(.title3).foregroundStyle(Color.muted)
      if let info = authInfo.data {
        if info.bootstrapAvailable {
          Copy(t("login.noOwner")).padding(.top, Space.l)
          PrimaryButton(title: t("login.setUpNew")) { showSetup = true }.padding(.top, Space.l)
        } else {
          VStack(spacing: Space.l) {
            Field(label: t("login.username"), text: $username, contentType: .username, onSubmit: { focus = true })
            Field(label: t("login.password"), text: $password, secure: true, contentType: .password, submitLabel: .go) {
              Task { await submit() }
            }
            .focused($focus)
          }
          .padding(.vertical, Space.xl)
          PrimaryButton(title: busy ? t("login.signingIn") : t("login.signIn"), loading: busy, disabled: !canSubmit) {
            Task { await submit() }
          }
          ErrorMessage(error: error ?? session.restoreError)
          Copy(t("login.accountNote")).padding(.top, Space.l)
          setUpNewButton
        }
      } else {
        serverCheck
      }
      NavigationLink(t("login.changeServer"), value: SignedOutRoute.server)
        .padding(.top, Space.s)
    }
    .navigationDestination(for: SignedOutRoute.self, destination: SignedOutDestination.init)
    .toolbar(.hidden, for: .navigationBar)
    .task { await authInfo.run() }
  }

  /// The server check while it has no answer: running, stopped by the user, or failed. Setup stays
  /// reachable once it has ended without one, so a saved server that is gone cannot hide it.
  @ViewBuilder private var serverCheck: some View {
    if authInfo.isStopped {
      VStack(spacing: Space.m) {
        Copy(t("login.checkStopped"))
        SecondaryButton(title: t("common.retry")) { Task { await authInfo.refetch() } }
      }
      .padding(.top, Space.l)
      setUpNewButton
    } else if authInfo.isFetching || authInfo.error == nil {
      // Also while trying again after a failure, so that request can be cancelled too.
      LoadingState(label: t("login.checking"))
      Button(t("common.cancel")) { authInfo.cancel() }.frame(maxWidth: .infinity)
    } else {
      ErrorState(error: authInfo.error) { await authInfo.refetch() }
        .padding(.top, Space.l)
      setUpNewButton
    }
  }

  private var setUpNewButton: some View {
    Button(t("login.setUpNew")) { showSetup = true }
  }

  private func submit() async {
    guard canSubmit else { return }
    busy = true
    error = nil
    defer { busy = false }
    do {
      try await session.login(username: username.trimmingCharacters(in: .whitespaces), password: password)
      password = ""
    } catch {
      self.error = error
    }
  }
}

/// Manual server address ("Change server"): a Portcullis whose CA profile is installed on the phone.
struct ServerView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.l10n) private var t
  @Environment(\.dismiss) private var dismiss
  @State private var server = ""
  /// The running connection attempt; cancelling it keeps the current server.
  @State private var attempt: Task<Void, Never>?
  @State private var error: Error?

  private var busy: Bool { attempt != nil }
  private var canConnect: Bool { !busy && !server.trimmingCharacters(in: .whitespaces).isEmpty }

  var body: some View {
    ScreenScroll {
      Image(systemName: "server.rack")
        .font(.system(size: 42, weight: .semibold))
        .foregroundStyle(Color.accent)
        .frame(width: 128, height: 128)
        .background(Color.accentSoft, in: RoundedRectangle(cornerRadius: Radius.l, style: .continuous))
        .padding(.bottom, Space.l)
      Text(t("login.directTitle")).font(.largeTitle.weight(.bold)).foregroundStyle(Color.ink)
      Text(t("login.directBody")).font(.title3).foregroundStyle(Color.muted)
      Field(
        label: t("login.addressLabel"), text: $server, keyboard: .URL, placeholder: t("login.addressPlaceholder"),
        submitLabel: .go, onSubmit: connect
      )
      .padding(.vertical, Space.xl)
      PrimaryButton(title: busy ? t("login.connecting") : t("login.connect"), loading: busy, disabled: !canConnect, action: connect)
      if busy {
        Button(t("common.cancel"), action: cancel).frame(maxWidth: .infinity)
      }
      ErrorMessage(error: error ?? app.session.restoreError)
      Card {
        Text(t("login.helpTitle")).font(.title2.weight(.semibold)).foregroundStyle(Color.ink)
        Copy(t("login.helpBody"))
      }
      .padding(.top, Space.l)
    }
    .onAppear { if server.isEmpty { server = app.session.api.map { ManualServer.editableAddress($0.origin) } ?? "portcullis.local" } }
    .onDisappear(perform: cancel)
  }

  private func connect() {
    guard canConnect else { return }
    error = nil
    let address = server
    attempt = Task {
      do {
        try await app.connect(address: address)
        dismiss()
      } catch {
        // A cancelled attempt returns to editing without an error, and a newer one may be running.
        if Task.isCancelled { return }
        self.error = error
      }
      attempt = nil
    }
  }

  private func cancel() {
    attempt?.cancel()
    attempt = nil
  }
}

/// Sets or changes the caller's password. A restricted session (generated initial password) must
/// do this before anything else; the current or initial password is always required.
struct PasswordView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.l10n) private var t
  @Environment(\.dismiss) private var dismiss
  @State private var current = ""
  @State private var next = ""
  @State private var confirm = ""
  @State private var busy = false
  @State private var error: Error?
  @State private var nextTouched = false
  @State private var confirmTouched = false
  @FocusState private var focus: Int?

  private var initial: Bool { app.session.session?.mustChangePassword == true }
  private var tooShort: Bool { !next.isEmpty && next.count < SetupMachine.minimumPasswordLength }
  private var mismatch: Bool { !confirm.isEmpty && next != confirm }
  private var canSave: Bool { !busy && !current.isEmpty && !next.isEmpty && next == confirm && !tooShort }

  var body: some View {
    let minimum = String(SetupMachine.minimumPasswordLength)
    ScreenScroll {
      Text(initial ? t("password.setTitle") : t("password.changeTitle")).font(.largeTitle.weight(.bold)).foregroundStyle(Color.ink)
      Copy(initial ? t("password.setBody") : t("password.changeBody"))
      Field(label: initial ? t("password.initial") : t("password.current"), text: $current, secure: true, contentType: .password) { focus = 1 }
      Field(
        label: t("password.next"), text: $next, secure: true, helper: t("password.hint", ["count": minimum]),
        error: nextTouched && tooShort ? t("errors.passwordTooShort", ["count": minimum]) : nil, contentType: .newPassword
      ) { focus = 2 }
      .focused($focus, equals: 1)
      Field(
        label: t("password.confirm"), text: $confirm, secure: true,
        error: confirmTouched && mismatch ? t("errors.passwordMismatch") : nil, contentType: .newPassword, submitLabel: .go
      ) { Task { await save() } }
      .focused($focus, equals: 2)
      ErrorMessage(error: error)
      PrimaryButton(title: busy ? t("password.saving") : t("password.save"), loading: busy, disabled: !canSave) { Task { await save() } }
      if initial {
        Button(t("common.signOut")) { Task { await signOut() } }.disabled(busy).frame(maxWidth: .infinity)
      }
    }
    .navigationTitle(t("navigation.password"))
    .navigationBarTitleDisplayMode(.inline)
    // Field errors appear once a field is left, not while its value is still being typed.
    .onChange(of: focus) { previous, _ in
      if previous == 1 { nextTouched = true }
      if previous == 2 { confirmTouched = true }
    }
  }

  private func save() async {
    guard canSave, let api = app.session.api else { return }
    busy = true
    error = nil
    defer { busy = false }
    do {
      let body = Components.Schemas.PasswordChangeRequest(currentPassword: current, newPassword: next)
      _ = try await api.call { try await $0.changePassword(headers: .init(xPortcullisClient: clientHeader), body: .json(body)).ok }
      current = ""
      next = ""
      confirm = ""
      let wasInitial = initial
      try await app.session.refreshSession()
      if !wasInitial { dismiss() }
    } catch {
      self.error = error
    }
  }

  private func signOut() async {
    busy = true
    error = nil
    defer { busy = false }
    do { try await app.session.logout() } catch { self.error = error }
  }
}
