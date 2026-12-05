import PortcullisCore
import SwiftUI

/// Why the last attempt added no account. Sits under the add button.
struct AccountNotAddedNotice: View {
  @Environment(\.l10n) private var t
  let notAdded: AccountNotAdded

  var body: some View {
    Notice(tone: .error, title: t("users.notAddedTitle", ["username": notAdded.username]), message: t(notAdded.reason))
  }
}

/// One thing still to say about a username: its one-time password, a lost password with the
/// follow-up, or an unknown outcome with a way to check again.
struct AccountNoticeCard: View {
  @Environment(\.l10n) private var t
  let notice: AccountNotice
  var activity: AccountCreation.Activity?
  let onDismiss: (AccountPassword) -> Void
  let onRecreate: (User) -> Void
  let onCheck: (String) -> Void
  @State private var confirmingRecreate = false

  var body: some View {
    switch notice {
    case .created(let account):
      SecretCard(
        title: t("users.initialTitle"), message: t("users.initialBody", ["username": account.username]), secret: account.password,
        shareText: t("users.shareMessage", ["username": account.username, "password": account.password]),
        shareLabel: t("common.share"), doneLabel: t("users.initialDone")
      ) { onDismiss(account) }
      .id(account.userId)
    case .lost(let user, let failure):
      Card {
        Notice(tone: .warning, title: t("users.createdUnknownTitle", ["username": user.username]), message: t("users.createdUnknownBody"))
        SecondaryButton(
          title: t("users.createdUnknownAction"), loading: activity == .recreating(user.id), disabled: activity != nil
        ) { confirmingRecreate = true }
        ErrorMessage(text: failure)
      }
      .alert(t("users.createdUnknownConfirmTitle", ["username": user.username]), isPresented: $confirmingRecreate) {
        Button(t("common.cancel"), role: .cancel) {}
        Button(t("users.createdUnknownAction"), role: .destructive) { onRecreate(user) }
      } message: {
        Text(t("users.createdUnknownConfirmBody"))
      }
    case .unknown(let username, let failure):
      Card {
        Notice(tone: .warning, icon: "questionmark.circle", title: t("users.unknownTitle", ["username": username]), message: t("users.unknownBody"))
        SecondaryButton(title: t("setup.nearby.checkAgain"), loading: activity == .checking(notice.id), disabled: activity != nil) {
          onCheck(username)
        }
        ErrorMessage(text: failure)
      }
    }
  }
}

extension View {
  /// Speaks each piece of account news to VoiceOver, ahead of the focused button's own changes.
  func announcesAccountNews(_ news: AccountAnnouncement?) -> some View {
    modifier(AccountNewsAnnouncer(news: news))
  }
}

private struct AccountNewsAnnouncer: ViewModifier {
  @Environment(\.l10n) private var t
  let news: AccountAnnouncement?

  func body(content: Content) -> some View {
    content.onChange(of: news) {
      guard let news else { return }
      var text = AttributedString("\(t(news.title)). \(t(news.message))")
      text.accessibilitySpeechAnnouncementPriority = .high
      AccessibilityNotification.Announcement(text).post()
    }
  }
}
