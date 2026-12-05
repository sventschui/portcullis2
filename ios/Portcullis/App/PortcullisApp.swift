import PortcullisCore
import SwiftUI

@main
struct PortcullisApp: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @State private var app: AppModel

  init() {
    prepareDependencies { $0.push = .live }
    _app = State(initialValue: AppModel())
  }

  var body: some Scene {
    WindowGroup {
      RootView()
        .environment(app)
        .onAppear { delegate.app = app }
        // Universal link (https://portcullis.sventschui.ch/invite#…): the token lives only in memory.
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
          if let url = activity.webpageURL { open(url) }
        }
        .onOpenURL(perform: open)
    }
  }

  private func open(_ url: URL) {
    if InviteLink.looksLikeInvite(url.absoluteString) {
      app.pendingInvite = url.absoluteString
    }
  }
}

/// The app's language, chosen in Settings or taken from the system.
extension EnvironmentValues {
  @Entry var l10n = L10n(language: .en)
}

/// Text for any error: only stable codes become messages; raw server or exception text never shows.
extension L10n {
  func error(_ error: Error) -> String {
    self(ErrorDescription.describe(error))
  }
}
