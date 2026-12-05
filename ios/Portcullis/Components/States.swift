import PortcullisCore
import SwiftUI

/// A rounded surface on the screen background.
struct Card<Content: View>: View {
  var padding: CGFloat = Space.m
  @ViewBuilder var content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: Space.m) { content }
      .padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.card, in: RoundedRectangle(cornerRadius: Radius.l, style: .continuous))
  }
}

/// A list inside a card: rows separated by hairlines, no inner padding.
struct GroupCard<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
    VStack(spacing: 0) {
      Group(subviews: content) { rows in
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
          row
          if index < rows.count - 1 {
            Divider().padding(.leading, 64)
          }
        }
      }
    }
    .frame(maxWidth: .infinity)
    .background(Color.card, in: RoundedRectangle(cornerRadius: Radius.l, style: .continuous))
    .clipShape(RoundedRectangle(cornerRadius: Radius.l, style: .continuous))
  }
}

/// A short message in a tinted box (info, warning, error).
struct Notice: View {
  var tone: Tone = .accent
  var icon: String?
  let title: String
  var message: String?

  var body: some View {
    HStack(alignment: .top, spacing: Space.m) {
      Image(systemName: icon ?? defaultIcon)
        .font(.body.weight(.semibold))
        .foregroundStyle(tone.ink)
        .frame(width: 24)
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(title).font(.headline).foregroundStyle(Color.ink)
        if let message, !message.isEmpty {
          Text(message).font(.subheadline).foregroundStyle(Color.muted)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(Space.m)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tone.soft, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
    .accessibilityElement(children: .combine)
  }

  private var defaultIcon: String {
    switch tone {
    case .warning: return "exclamationmark.triangle"
    case .error: return "xmark.circle"
    default: return "info.circle"
    }
  }
}

/// Every screen shows one of these while its data loads.
struct LoadingState: View {
  var label: String?

  var body: some View {
    VStack(spacing: Space.m) {
      ProgressView()
      if let label {
        Text(label).font(.subheadline).foregroundStyle(Color.muted)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, Space.xl)
    .accessibilityElement(children: .combine)
  }
}

/// Nothing to show (yet), with an optional way forward.
struct EmptyState<Actions: View>: View {
  let icon: String
  let title: String
  var message: String?
  @ViewBuilder var actions: Actions

  var body: some View {
    VStack(spacing: Space.m) {
      Image(systemName: icon)
        .font(.system(size: 40, weight: .regular))
        .foregroundStyle(Color.accent)
        .frame(width: 80, height: 80)
        .background(Color.accentSoft, in: RoundedRectangle(cornerRadius: Radius.l, style: .continuous))
      Text(title)
        .font(.title3.weight(.semibold))
        .foregroundStyle(Color.ink)
        .multilineTextAlignment(.center)
      if let message {
        Text(message)
          .font(.body)
          .foregroundStyle(Color.muted)
          .multilineTextAlignment(.center)
      }
      VStack(spacing: Space.s) { actions }
        .padding(.top, Space.s)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, Space.l)
  }
}

extension EmptyState where Actions == EmptyView {
  init(icon: String, title: String, message: String? = nil) {
    self.init(icon: icon, title: title, message: message) { EmptyView() }
  }
}

/// A failed load with its (translated) reason and a retry.
struct ErrorState: View {
  @Environment(\.l10n) private var t
  let error: Error?
  var title: String?
  var retrying = false
  var onRetry: (() async -> Void)?

  var body: some View {
    VStack(alignment: .leading, spacing: Space.m) {
      Notice(tone: .error, title: title ?? t("errors.generic"), message: error.map(t.error))
      if let onRetry {
        Button {
          Task { await onRetry() }
        } label: {
          if retrying { ProgressView() } else { Text(t("common.retry")) }
        }
        .buttonStyle(.bordered)
        .disabled(retrying)
      }
    }
  }
}

/// An inline error under a form or action.
struct ErrorMessage: View {
  @Environment(\.l10n) private var t
  private let text: LocalizedText?

  init(error: Error?) { text = error.map(ErrorDescription.describe) }

  /// For a failure a model has already described.
  init(text: LocalizedText?) { self.text = text }

  var body: some View {
    if let text {
      Label(t(text), systemImage: "xmark.circle")
        .font(.subheadline)
        .foregroundStyle(Color.danger)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
    }
  }
}

/// A placeholder block that holds the space of content still loading.
struct Skeleton: View {
  var height: CGFloat
  var radius: CGFloat = Radius.l

  var body: some View {
    RoundedRectangle(cornerRadius: radius, style: .continuous)
      .fill(Color.skeleton)
      .frame(height: height)
      .accessibilityHidden(true)
  }
}

struct SectionHeader<Action: View>: View {
  let title: String
  @ViewBuilder var action: Action

  var body: some View {
    HStack {
      Text(title)
        .font(.title3.weight(.semibold))
        .foregroundStyle(Color.ink)
        .accessibilityAddTraits(.isHeader)
      Spacer()
      action
    }
    .padding(.top, Space.s)
  }
}

extension SectionHeader where Action == EmptyView {
  init(_ title: String) {
    self.init(title: title) { EmptyView() }
  }
}

/// Supporting copy under a title or inside a card.
struct Copy: View {
  let text: String
  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text).font(.subheadline).foregroundStyle(Color.muted).frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// A label/value line in a card.
struct KeyValueRow: View {
  let label: String
  let value: String
  var tone: Tone?

  var body: some View {
    HStack(alignment: .firstTextBaseline) {
      Text(label).foregroundStyle(Color.muted)
      Spacer(minLength: Space.m)
      Text(value)
        .foregroundStyle(tone?.ink ?? Color.ink)
        .multilineTextAlignment(.trailing)
    }
    .font(.body)
    .accessibilityElement(children: .combine)
  }
}

/// A tappable row with an icon tile, title and optional subtitle.
struct ListRow: View {
  let icon: String
  let title: String
  var subtitle: String?
  var chevron = true
  var action: (() -> Void)?

  var body: some View {
    let content = HStack(spacing: Space.m) {
      Image(systemName: icon)
        .font(.body.weight(.semibold))
        .foregroundStyle(Color.accent)
        .frame(width: 36, height: 36)
        .background(Color.accentSoft, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.body.weight(.medium)).foregroundStyle(Color.ink)
        if let subtitle {
          Text(subtitle).font(.subheadline).foregroundStyle(Color.muted)
        }
      }
      Spacer(minLength: 0)
      if action != nil, chevron {
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.placeholder)
      }
    }
    .padding(.horizontal, Space.m)
    .padding(.vertical, 12)
    .contentShape(Rectangle())
    if let action {
      Button(action: action) { content }.buttonStyle(.plain)
    } else {
      content
    }
  }
}

/// A switch with its label in a card.
struct SettingRow: View {
  let label: String
  let isOn: Bool
  var busy = false
  var disabled = false
  let onChange: (Bool) -> Void

  var body: some View {
    Toggle(isOn: Binding(get: { isOn }, set: { onChange($0) })) {
      HStack {
        Text(label).foregroundStyle(Color.ink)
        if busy { ProgressView().padding(.leading, Space.s) }
      }
    }
    .disabled(disabled || busy)
  }
}

struct StatusPill: View {
  let tone: Tone
  let label: String

  var body: some View {
    Text(label)
      .font(.footnote.weight(.semibold))
      .foregroundStyle(tone.ink)
      .padding(.horizontal, 10)
      .padding(.vertical, 4)
      .background(tone.soft, in: Capsule())
  }
}

/// A screen's scrollable content with the standard gutters and vertical rhythm.
struct ScreenScroll<Content: View>: View {
  var refresh: (() async -> Void)?
  @ViewBuilder var content: Content

  var body: some View {
    let scroll = ScrollView {
      VStack(alignment: .leading, spacing: Space.m) { content }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.m)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
    }
    .background(Color.background)
    if let refresh {
      scroll.refreshable { await refresh() }
    } else {
      scroll
    }
  }
}

/// A full-width primary action. Screens show at most one.
struct PrimaryButton: View {
  let title: String
  var loading = false
  var disabled = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      ZStack {
        Text(title).opacity(loading ? 0 : 1)
        if loading { ProgressView().tint(.onAccent) }
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(.borderedProminent)
    .buttonBorderShape(.capsule)
    .controlSize(.large)
    .disabled(disabled || loading)
  }
}

/// A full-width secondary action.
struct SecondaryButton: View {
  let title: String
  var loading = false
  var disabled = false
  var role: ButtonRole?
  let action: () -> Void

  var body: some View {
    Button(role: role, action: action) {
      ZStack {
        Text(title).opacity(loading ? 0 : 1)
        if loading { ProgressView() }
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(.bordered)
    .buttonBorderShape(.capsule)
    .controlSize(.large)
    .disabled(disabled || loading)
  }
}

/// A labelled text field with helper and error text.
struct Field: View {
  @Environment(\.l10n) private var t
  let label: String
  @Binding var text: String
  var secure = false
  var helper: String?
  var error: String?
  var contentType: UITextContentType?
  var keyboard: UIKeyboardType = .default
  var placeholder: String?
  /// Longer input is cut off, like `maxLength` in the Expo app.
  var maxLength: Int?
  var submitLabel: SubmitLabel = .next
  var onSubmit: (() -> Void)?
  @State private var revealed = false

  var body: some View {
    VStack(alignment: .leading, spacing: Space.s) {
      Text(label).font(.subheadline.weight(.medium)).foregroundStyle(Color.ink)
      HStack {
        Group {
          if secure && !revealed {
            SecureField(placeholder ?? "", text: $text)
          } else {
            TextField(placeholder ?? "", text: $text)
          }
        }
        .textContentType(contentType)
        .keyboardType(keyboard)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .submitLabel(submitLabel)
        .onSubmit { onSubmit?() }
        // Cut after the edit, not in the binding: the text field then shows the shortened value.
        .onChange(of: text) {
          if let maxLength, text != Username.limited(text, to: maxLength) { text = Username.limited(text, to: maxLength) }
        }
        if secure {
          Button {
            revealed.toggle()
          } label: {
            Image(systemName: revealed ? "eye.slash" : "eye").foregroundStyle(Color.muted)
          }
          .buttonStyle(.plain)
          .accessibilityLabel(t(revealed ? "setup.wifi.hidePassword" : "setup.wifi.showPassword"))
        }
      }
      .padding(.horizontal, Space.m)
      .frame(minHeight: 50)
      .background(Color.card, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
          .strokeBorder(error == nil ? Color.border : Color.danger, lineWidth: 1)
      )
      if let error {
        Label(error, systemImage: "xmark.circle").font(.footnote).foregroundStyle(Color.danger)
      } else if let helper {
        Text(helper).font(.footnote).foregroundStyle(Color.muted)
      }
    }
  }
}
