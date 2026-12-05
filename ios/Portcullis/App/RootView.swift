import PortcullisCore
import PortcullisMedia
import SwiftUI

/// Signed-out, password-change and signed-in stacks, chosen from the session; setup and invite
/// links cover them full screen.
struct RootView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.scenePhase) private var scenePhase
  @State private var showSetup = false
  @State private var invite: InviteLinkItem?

  var body: some View {
    let session = app.session
    let l10n = L10n(language: app.preferences.resolvedLanguage())
    ZStack {
      if session.restoring {
        BootView()
          .transition(.opacity)
      } else if let current = session.session {
        if current.mustChangePassword {
          NavigationStack { PasswordView() }
        } else {
          MainView()
        }
      } else {
        NavigationStack { LoginView(showSetup: $showSetup) }
      }
    }
    .animation(.easeOut(duration: 0.25), value: session.restoring)
    .id(ObjectIdentifier(session))
    .fullScreenCover(isPresented: $showSetup) {
      SetupFlowView()
    }
    .fullScreenCover(item: $invite) { item in
      JoinView(link: item.link)
    }
    .onChange(of: app.pendingInvite, initial: true) { _, link in
      // Opened signed in or not; the link moves out of the app model into this screen only.
      guard let link else { return }
      app.pendingInvite = nil
      showSetup = false
      invite = InviteLinkItem(link: link)
    }
    .environment(\.l10n, l10n)
    .environment(\.locale, l10n.locale)
    .preferredColorScheme(colorScheme)
    .tint(.accent)
    .onChange(of: scenePhase, initial: true) { _, phase in
      // Inactive (Control Center, notification shade) still counts as foreground for data.
      app.setForeground(phase != .background)
    }
    .onChange(of: session.session != nil) { _, signedIn in
      // Adopting a device from setup or an invite signs in; close whatever covered the stack.
      if signedIn {
        showSetup = false
        invite = nil
      }
    }
  }

  private var colorScheme: ColorScheme? {
    switch app.preferences.appearance {
    case .system: return nil
    case .light: return .light
    case .dark: return .dark
    }
  }
}

struct InviteLinkItem: Identifiable {
  let id = UUID()
  let link: String
}

/// Calm brand screen shown while the stored session is restored.
struct BootView: View {
  var body: some View {
    VStack(spacing: Space.xl) {
      VStack(spacing: Space.m) {
        Image(systemName: "cat")
          .font(.system(size: 48, weight: .semibold))
          .foregroundStyle(Color.accent)
        Wordmark()
      }
      ProgressView()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.background)
  }
}

struct Wordmark: View {
  var body: some View {
    Text(verbatim: "portcullis")
      .font(.title.weight(.bold))
      .foregroundStyle(Color.accent)
      .accessibilityLabel(Text(verbatim: "Portcullis"))
  }
}

/// Destinations pushed inside the signed-in tabs.
enum MainRoute: Hashable {
  case event(String)
  case frames(eventId: String, frameId: String?)
  case live
  case control
  case users
  case invites
  case password
}

/// The signed-in app: Home, Visits and Settings tabs, each with its own navigation stack.
struct MainView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.l10n) private var t
  @State private var tab = Tab.home
  @State private var paths: [Tab: [MainRoute]] = [:]
  @State private var media: MediaSources?
  @Dependency(\.device) private var device

  enum Tab: Hashable { case home, events, settings }

  var body: some View {
    let session = app.session
    TabView(selection: $tab) {
      stack(.home) { HomeView(openVisits: { tab = .events }) }
        .tabItem { Label(t("tabs.home"), systemImage: "house") }
        .tag(Tab.home)
      stack(.events) { EventsView() }
        .tabItem { Label(t("tabs.events"), systemImage: "list.bullet") }
        .tag(Tab.events)
      stack(.settings) { SettingsView() }
        .tabItem { Label(t("tabs.settings"), systemImage: "slider.horizontal.3") }
        .tag(Tab.settings)
    }
    .environment(\.media, media)
    .onAppear {
      // One image pipeline per session (RootView re-creates this view for another server).
      if media == nil { media = session.api.map { MediaSources(api: $0, device: device) } }
    }
    .task { await session.keepPushRegistered() }
    .onChange(of: app.pendingNotification, initial: true) { _, target in
      guard let target else { return }
      app.pendingNotification = nil
      switch target {
      case .event(let id):
        tab = .home
        paths[.home, default: []].append(.event(id))
      case .storage:
        tab = .home
        paths[.home] = []
      }
    }
  }

  private func stack(_ tab: Tab, @ViewBuilder root: () -> some View) -> some View {
    NavigationStack(path: Binding(get: { paths[tab] ?? [] }, set: { paths[tab] = $0 })) {
      root()
        .navigationDestination(for: MainRoute.self) { route in
          switch route {
          case .event(let id): EventDetailView(eventId: id)
          case .frames(let eventId, let frameId): FramesView(eventId: eventId, frameId: frameId)
          case .live: LiveView()
          case .control: ControlView()
          case .users: UsersView()
          case .invites: InvitesView()
          case .password: PasswordView()
          }
        }
    }
  }
}

extension EnvironmentValues {
  @Entry var media: MediaSources?
}
