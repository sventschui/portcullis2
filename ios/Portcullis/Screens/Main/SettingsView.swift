import PortcullisAPI
import PortcullisCore
import SwiftUI

/// Account, camera, notifications, appearance, language, system status, versions and sign-out.
struct SettingsView: View {
  @Environment(AppModel.self) private var app
  var body: some View { SettingsContent(session: app.session, preferences: app.preferences) }
}

private struct SettingsContent: View {
  @Environment(\.l10n) private var t
  let session: SessionModel
  let preferences: Preferences
  @State private var status: Query<Status>
  @State private var authInfo: Query<AuthInfo>
  @State private var signingOut = false
  @State private var signOutError: Error?

  init(session: SessionModel, preferences: Preferences) {
    self.session = session
    self.preferences = preferences
    _status = State(initialValue: session.statusQuery())
    _authInfo = State(initialValue: session.query(QueryKey("auth-info")) { api in try await api.call { try await $0.getAuthInfo().ok.body.json } })
  }

  var body: some View {
    let server = session.api?.host
    ScreenScroll {
      SectionHeader(t("settings.account"))
      Card {
        KeyValueRow(label: t("users.usernameLabel"), value: session.session?.username ?? t("common.unknown"))
        KeyValueRow(label: t("settings.server"), value: server ?? t("common.unknown"))
      }
      GroupCard {
        NavigationLink(value: MainRoute.password) { ListRow(icon: "key", title: t("settings.changePassword")) }.buttonStyle(.plain)
        NavigationLink(value: MainRoute.users) {
          ListRow(icon: "person.2", title: t("settings.accounts"), subtitle: t("settings.accountsBody"))
        }
        .buttonStyle(.plain)
        NavigationLink(value: MainRoute.invites) {
          ListRow(icon: "link", title: t("settings.invite"), subtitle: t("settings.inviteBody"))
        }
        .buttonStyle(.plain)
      }
      if authInfo.data?.opaqueReady == false { Copy(t("settings.connectHint")) }

      SectionHeader(t("settings.camera"))
      CameraSettings(session: session)

      SectionHeader(t("settings.notifications"))
      NotificationSettings(session: session)

      SectionHeader(t("settings.appearance"))
      Picker(t("settings.appearance"), selection: Binding(get: { preferences.appearance }, set: { preferences.setAppearance($0) })) {
        Text(t("settings.appearanceSystem")).tag(AppearancePreference.system)
        Text(t("settings.appearanceLight")).tag(AppearancePreference.light)
        Text(t("settings.appearanceDark")).tag(AppearancePreference.dark)
      }
      .pickerStyle(.segmented)

      SectionHeader(t("settings.language"))
      Picker(t("settings.language"), selection: Binding(get: { preferences.language }, set: { preferences.setLanguage($0) })) {
        Text(t("settings.languageSystem")).tag(LanguagePreference.system)
        Text(t("settings.languageNames.en")).tag(LanguagePreference.language(.en))
        Text(t("settings.languageNames.de")).tag(LanguagePreference.language(.de))
      }
      .pickerStyle(.segmented)

      SectionHeader(t("settings.systemStatus"))
      if status.isPending {
        LoadingState()
      } else if let data = status.data {
        systemStatus(data)
      } else {
        ErrorState(error: status.error, title: t("home.statusError"), retrying: status.isFetching) { await status.refetch() }
      }

      SectionHeader(t("settings.about"))
      Card {
        KeyValueRow(label: t("settings.appVersion"),
          value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? t("common.unknown"))
        KeyValueRow(label: t("settings.serverVersion"), value: status.data?.version ?? t("common.unknown"))
      }

      SecondaryButton(title: signingOut ? t("common.signingOut") : t("common.signOut"), loading: signingOut) {
        Task { await signOut() }
      }
      if let signOutError {
        VStack(alignment: .leading, spacing: Space.m) {
          ErrorMessage(error: signOutError)
          Copy(t("settings.signOutLocalHint"))
          Button(t("settings.signOutLocal")) { Task { await session.endLocalSession() } }
        }
      }
    }
    .navigationTitle(t("settings.title"))
    .task { await status.run() }
    .task { await authInfo.run() }
  }

  private func signOut() async {
    signingOut = true
    signOutError = nil
    defer { signingOut = false }
    do { try await session.logout() } catch { signOutError = error }
  }

  @ViewBuilder
  private func systemStatus(_ status: Status) -> some View {
    Card {
      KeyValueRow(label: t("control.automationTitle"), value: t("status.automation.\(status.automationMode.rawValue)"))
      KeyValueRow(label: t("settings.flap"), value: t("status.physical.\(status.physicalState.rawValue)"), tone: status.physicalState == .fault ? .error : nil)
      KeyValueRow(label: t("settings.camera"), value: t("status.camera.\(status.camera.rawValue)"), tone: status.camera == .online ? nil : .warning)
      KeyValueRow(
        label: t("settings.accelerator"),
        value: status.inference?.backend.flatMap { $0 == ._empty_ ? nil : t("status.backend.\($0.rawValue)") }
          ?? t("status.accelerator.\(status.hailo.rawValue)"))
      KeyValueRow(label: t("event.recording"), value: t("status.recording.\(status.recordingStatus.rawValue)"))
    }
    SectionHeader(t("settings.storage"))
    StorageSummary(status: status)
  }
}

private struct CameraSettings: View {
  @Environment(\.l10n) private var t
  @State private var settings: Query<Settings>
  @State private var command: ControlCommand?

  init(session: SessionModel) {
    _settings = State(initialValue: session.query(QueryKey("settings")) { api in try await api.call { try await $0.getSettings().ok.body.json } })
    _command = State(initialValue: session.api.map { ControlCommand(api: $0, queries: session.queries) })
  }

  var body: some View {
    Group {
      if settings.isPending {
        LoadingState()
      } else if let data = settings.data, let command {
        let moving = command.pending || (command.command?.operation == .setCamera && !Commands.isTerminal(command.command!.status))
        // Keep the switch on the requested value while the server applies it, instead of flicking back.
        let requested: Bool? = if case .bool(let value) = command.requested?.body["rotate180"] { value } else { nil }
        Card {
          SettingRow(label: t("settings.rotate"), isOn: moving ? requested ?? data.camera.rotate180 : data.camera.rotate180, busy: moving) { rotate in
            Task { await command.submit(.setCamera, .rotate180(rotate), status: nil) }
          }
          Copy(moving ? t("settings.applying") : t("settings.rotateBody"))
          ErrorMessage(error: command.error ?? command.commandFailure)
          if command.canRetry {
            Copy(t("control.retryHint"))
            SecondaryButton(title: t("common.retry")) { Task { await command.retry() } }
          }
        }
      } else {
        ErrorState(error: settings.error, retrying: settings.isFetching) { await settings.refetch() }
      }
    }
    .task { await settings.run() }
  }
}

private struct NotificationSettings: View {
  @Environment(\.l10n) private var t
  @Environment(\.openURL) private var openURL
  let session: SessionModel
  @State private var state: Query<NotificationState>
  @State private var toggle: Mutation<Bool, Void>

  init(session: SessionModel) {
    self.session = session
    _state = State(initialValue: Query(session.queries, key: QueryKey("notifications")) { await NotificationRegistration().state() })
    let queries = session.queries
    _toggle = State(initialValue: Mutation { enable in
      defer { queries.invalidate(QueryKey("notifications")) }
      try await session.setPushAlerts(enable)
    })
  }

  var body: some View {
    Group {
      if let data = state.data {
        let on = data.enabled && data.permission == .granted
        Card {
          SettingRow(label: t("settings.notificationsBody"), isOn: on, busy: toggle.isPending, disabled: data.permission == .denied && !data.enabled) { next in
            Task { await toggle.run(next) }
          }
          Copy(data.permission == .denied ? t("settings.notificationsDenied") : on ? t("settings.notificationsOn") : t("settings.notificationsOff"))
          if data.permission == .denied {
            Button(t("settings.openSettings")) {
              if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
          }
          ErrorMessage(error: toggle.error)
        }
      } else if let error = state.error {
        ErrorState(error: error) { await state.refetch() }
      } else {
        LoadingState()
      }
    }
    .task { await state.run() }
  }
}

/// Account management: list, add (one-time initial password), and delete accounts.
struct UsersView: View {
  @Environment(AppModel.self) private var app
  var body: some View { UsersContent(session: app.session) }
}

private struct UsersContent: View {
  @Environment(\.l10n) private var t
  let session: SessionModel
  @State private var users: Query<[User]>
  /// The add form and everything still to be said about it. Generated passwords live only here.
  @State private var accounts: AccountCreation
  @State private var remove: Mutation<User, User>
  @State private var deleting: User?
  @FocusState private var typing: Bool

  init(session: SessionModel) {
    self.session = session
    _users = State(initialValue: session.query(AccountCreation.queryKey) { api in try await AccountCreation.list(api) })
    _accounts = State(initialValue: AccountCreation(api: session.api, queries: session.queries))
    _remove = State(initialValue: Mutation { user in
      let api = try session.requireAPI()
      // A 409 carries the stable LAST_USER code, which maps to its own message.
      _ = try await api.call { try await $0.deleteUser(path: .init(userId: user.id), headers: .init(xPortcullisClient: clientHeader)).noContent }
      return user
    })
  }

  var body: some View {
    let me = session.session?.userId
    ScreenScroll(refresh: { await users.refetch() }) {
      Copy(t("users.body"))
      Card {
        Field(
          label: t("users.usernameLabel"), text: $accounts.username, helper: t("users.usernameHint"), contentType: .username,
          maxLength: Username.maxLength, submitLabel: .done, onSubmit: add
        )
        .focused($typing)
        PrimaryButton(title: accounts.activity == .adding ? t("users.adding") : t("users.add"), loading: accounts.activity == .adding,
          disabled: !accounts.canAdd, action: add)
        if let notAdded = accounts.notAdded { AccountNotAddedNotice(notAdded: notAdded) }
      }
      ForEach(accounts.notices) { notice in
        AccountNoticeCard(
          notice: notice, activity: accounts.activity,
          onDismiss: { accounts.dismissPassword(userId: $0.userId) },
          onRecreate: { user in Task { await accounts.recreate(user) } },
          onCheck: { name in Task { await accounts.checkAgain(name) } })
      }

      SectionHeader(t("users.title"))
      if users.isPending { LoadingState() }
      if let error = users.error, users.data == nil {
        ErrorState(error: error, retrying: users.isFetching) { await users.refetch() }
      }
      if users.data?.isEmpty == true { EmptyState(icon: "person.2", title: t("users.empty")) }
      ForEach(users.data ?? []) { user in
        userRow(user, isSelf: user.id == me)
      }
      ErrorMessage(error: remove.error)
    }
    .navigationTitle(t("navigation.users"))
    .navigationBarTitleDisplayMode(.inline)
    .alert(
      deleting.map { $0.id == me ? t("users.deleteSelfTitle") : t("users.deleteTitle", ["username": $0.username]) } ?? "",
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
      presenting: deleting
    ) { user in
      Button(t("common.cancel"), role: .cancel) {}
      Button(t("users.deleteAction"), role: .destructive) { Task { await delete(user) } }
    } message: { user in
      Text(user.id == me ? t("users.deleteSelfBody") : t("users.deleteBody"))
    }
    .onChange(of: users.data) { _, list in
      if let list { accounts.accountsLoaded(list) }
    }
    .announcesAccountNews(accounts.announcement)
    .task { await users.run() }
  }

  private func add() {
    guard accounts.canAdd else { return }
    // The keyboard would cover what comes next.
    typing = false
    Task { await accounts.add() }
  }

  private func delete(_ user: User) async {
    guard let removed = await remove.run(user) else { return }
    if removed.id == session.session?.userId {
      // The server revoked this session with the account.
      await session.endLocalSession()
    } else {
      accounts.accountDeleted(removed)
      session.queries.invalidate(AccountCreation.queryKey)
    }
  }

  private func userRow(_ user: User, isSelf: Bool) -> some View {
    HStack(spacing: Space.m) {
      Image(systemName: "person")
        .font(.body.weight(.semibold))
        .foregroundStyle(Color.accent)
        .frame(width: 40, height: 40)
        .background(Color.accentSoft, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
      VStack(alignment: .leading, spacing: Space.s) {
        Text(isSelf ? "\(user.username) (\(t("users.you")))" : user.username).font(.headline).foregroundStyle(Color.ink).lineLimit(1)
        StatusPill(tone: user.mustChangePassword ? .warning : .success, label: user.mustChangePassword ? t("users.mustChange") : t("users.ready"))
        if let createdAt = user.createdAt { Copy(t("users.created", ["date": Format.date(createdAt, t.locale)])) }
      }
      Spacer()
      Button(t("common.delete")) { deleting = user }
        .disabled(remove.isPending && remove.variables?.id == user.id)
    }
    .padding(Space.m)
    .background(Color.card, in: RoundedRectangle(cornerRadius: Radius.l, style: .continuous))
  }
}

/// Create a single-use invite link, share it, list the open ones and revoke them.
struct InvitesView: View {
  @Environment(AppModel.self) private var app
  var body: some View { InvitesContent(session: app.session) }
}

private struct InvitesContent: View {
  @Environment(\.l10n) private var t
  let session: SessionModel
  @State private var invites: Query<[Invite]>
  @State private var note = ""
  /// The link (with its one-time token) lives only in this state until dismissed.
  @State private var link: String?
  @State private var create: Mutation<String, String>
  @State private var revoke: Mutation<Invite, Void>
  @State private var revoking: Invite?

  init(session: SessionModel) {
    self.session = session
    _invites = State(initialValue: session.query(QueryKey("invites")) { api in try await api.call { try await $0.listInvites().ok.body.json } })
    @Dependency(\.device) var device
    _create = State(initialValue: Mutation { note in
      let api = try session.requireAPI()
      guard let deviceId = api.deviceId else { throw LocalizedFailure(.generic) }
      let body = Components.Schemas.CreateInviteRequest(note: note.isEmpty ? nil : note)
      let created = try await api.call {
        try await $0.createInvite(headers: .init(xPortcullisClient: clientHeader), body: .json(body)).created.body.json
      }
      let info = try device.deviceLinkInfo(deviceId)
      return try InviteLink.build(
        deviceId: deviceId, host: info.hostname, port: info.port,
        address: info.address.map { Endpoint(host: $0, port: info.port) }, fingerprint: info.caFingerprint, token: created.token)
    })
    let queries = session.queries
    _revoke = State(initialValue: Mutation { invite in
      defer { queries.invalidate(QueryKey("invites")) }
      let api = try session.requireAPI()
      _ = try await api.call { try await $0.revokeInvite(path: .init(inviteId: invite.id), headers: .init(xPortcullisClient: clientHeader)).noContent }
    })
  }

  var body: some View {
    ScreenScroll(refresh: { await invites.refetch() }) {
      Copy(t("invite.body"))
      Notice(tone: .warning, title: t("invite.title"), message: t("invite.warning"))
      if let link {
        SecretCard(
          title: t("invite.shareTitle"), message: t("invite.shareBody"), secret: link,
          shareText: t("invite.shareMessage", ["link": link]), shareLabel: t("invite.shareAction"), doneLabel: t("invite.done")
        ) { self.link = nil }
      }
      Card {
        Field(label: t("invite.noteLabel"), text: Binding(get: { note }, set: { note = String($0.prefix(200)); create.reset() }), helper: t("invite.noteHint"))
        PrimaryButton(title: create.isPending ? t("invite.creating") : t("invite.create"), loading: create.isPending) {
          Task {
            if let built = await create.run(note.trimmingCharacters(in: .whitespaces)) {
              link = built
              note = ""
              session.queries.invalidate(QueryKey("invites"))
            }
          }
        }
        ErrorMessage(error: create.error)
      }

      SectionHeader(t("invite.outstanding"))
      if invites.isPending { LoadingState() }
      if let error = invites.error, invites.data == nil {
        ErrorState(error: error, retrying: invites.isFetching) { await invites.refetch() }
      }
      if invites.data?.isEmpty == true { EmptyState(icon: "link", title: t("invite.empty"), message: t("invite.emptyBody")) }
      ForEach(invites.data ?? []) { invite in
        HStack(spacing: Space.m) {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text(invite.note ?? t("invite.noNote")).font(.headline).foregroundStyle(Color.ink)
            Copy(t("invite.by", ["inviter": invite.inviter]))
            Copy(t("invite.expires", ["date": Format.date(invite.expiresAt, t.locale)]))
          }
          Spacer()
          Button(t("invite.revoke"), role: .destructive) { revoking = invite }
            .disabled(revoke.isPending && revoke.variables?.id == invite.id)
        }
        .padding(Space.m)
        .background(Color.card, in: RoundedRectangle(cornerRadius: Radius.l, style: .continuous))
      }
      ErrorMessage(error: revoke.error)
    }
    .navigationTitle(t("navigation.invites"))
    .navigationBarTitleDisplayMode(.inline)
    .alert(t("invite.revokeTitle"), isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), presenting: revoking) { invite in
      Button(t("common.cancel"), role: .cancel) {}
      Button(t("invite.revoke"), role: .destructive) { Task { await revoke.run(invite) } }
    } message: { _ in
      Text(t("invite.revokeBody"))
    }
    .task { await invites.run() }
  }
}
