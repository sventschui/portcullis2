import PortcullisCore
import SwiftUI

/// The home/control hero: what the flap claims about protection, never more than it knows.
struct ProtectionCard<Actions: View>: View {
  let isProtected: Bool
  let eyebrow: String
  let title: String
  var subtitle: String?
  var indicator: (label: String, active: Bool)?
  @ViewBuilder var actions: Actions

  var body: some View {
    VStack(alignment: .leading, spacing: Space.m) {
      HStack {
        Label(eyebrow, systemImage: isProtected ? "checkmark.shield" : "exclamationmark.circle")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(Color.protectionEyebrow)
        Spacer()
        if let indicator {
          HStack(spacing: 6) {
            Circle().fill(indicator.active ? Color.detectionCat : Color.protectionCopy.opacity(0.5)).frame(width: 8, height: 8)
            Text(indicator.label)
          }
          .font(.caption.weight(.semibold))
          .foregroundStyle(Color.protectionCopy)
          .padding(.horizontal, 10)
          .padding(.vertical, 4)
          .background(Color.protectionGlass, in: Capsule())
        }
      }
      Text(title)
        .font(.largeTitle.weight(.bold))
        .foregroundStyle(Color.protectionCopy)
        .accessibilityAddTraits(.isHeader)
      if let subtitle {
        Text(subtitle).font(.subheadline).foregroundStyle(Color.protectionCopy.opacity(0.85))
      }
      HStack(spacing: Space.s) { actions }
    }
    .padding(Space.l)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(isProtected ? Color.protection : Color.protectionAlert, in: RoundedRectangle(cornerRadius: Radius.l, style: .continuous))
    .environment(\.colorScheme, .dark)
  }
}

extension ProtectionCard where Actions == EmptyView {
  init(isProtected: Bool, eyebrow: String, title: String, subtitle: String?) {
    self.init(isProtected: isProtected, eyebrow: eyebrow, title: title, subtitle: subtitle, indicator: nil) { EmptyView() }
  }
}

/// A translucent round icon button on the protection card.
struct GlassIconButton: View {
  let symbol: String
  let label: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.body.weight(.semibold))
        .foregroundStyle(Color.protectionCopy)
        .frame(width: 48, height: 48)
        .background(Color.protectionGlass, in: Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
  }
}

/// A count of today with a small four-hour-slot sparkline.
struct StatCard: View {
  let icon: String
  var tone: Tone = .accent
  let value: String
  let label: String
  var trend: [Int]?

  var body: some View {
    VStack(alignment: .leading, spacing: Space.s) {
      HStack(alignment: .top) {
        Image(systemName: icon)
          .font(.body.weight(.semibold))
          .foregroundStyle(tone.ink)
          .frame(width: 36, height: 36)
          .background(tone.soft, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
        Spacer()
        if let trend, !trend.isEmpty {
          let peak = max(1, trend.max() ?? 1)
          HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(trend.enumerated()), id: \.offset) { _, count in
              Capsule()
                .fill(count > 0 ? tone.ink : Color.border)
                .frame(width: 5, height: max(4, 28 * CGFloat(count) / CGFloat(peak)))
            }
          }
          .frame(height: 28, alignment: .bottom)
          .accessibilityHidden(true)
        }
      }
      Text(value).font(.largeTitle.weight(.bold).monospacedDigit()).foregroundStyle(Color.ink)
      Text(label).font(.subheadline).foregroundStyle(Color.muted)
    }
    .padding(Space.m)
    .frame(maxWidth: .infinity, alignment: .leading)
    .frame(minHeight: 130)
    .background(Color.card, in: RoundedRectangle(cornerRadius: Radius.l, style: .continuous))
    .accessibilityElement(children: .combine)
  }
}

/// Storage and alert-delivery diagnostics, with a warning when retention is under pressure.
struct StorageSummary: View {
  @Environment(\.l10n) private var t
  let status: Status

  var body: some View {
    let storage = status.storage
    if storage.pressure == .warning {
      Notice(tone: .warning, icon: "internaldrive", title: t("storage.warningTitle"), message: t("storage.warningBody"))
    }
    if storage.pressure == .critical {
      Notice(tone: .error, icon: "internaldrive", title: t("storage.criticalTitle"), message: t("storage.criticalBody"))
    }
    Card {
      KeyValueRow(
        label: t("storage.pressure"), value: t("status.pressure.\(storage.pressure.rawValue)"),
        tone: storage.pressure == .critical ? .error : storage.pressure == .warning ? .warning : nil)
      KeyValueRow(label: t("storage.free"), value: Format.bytes(storage.freeBytes, t.locale))
      KeyValueRow(label: t("storage.media"), value: Format.bytes(storage.mediaBytes, t.locale))
      if let database = storage.databaseBytes {
        KeyValueRow(label: t("storage.database"), value: Format.bytes(database + (storage.walBytes ?? 0), t.locale))
      }
      if let notifications = status.notifications {
        KeyValueRow(label: t("storage.notificationsQueue"), value: Format.number(notifications.queueLength, t.locale))
        KeyValueRow(
          label: t("storage.lastDeliveryError"), value: notifications.lastDeliveryError ?? t("storage.none"),
          tone: notifications.lastDeliveryError != nil ? .warning : nil)
        if let next = notifications.nextStorageAlertEligibleAt {
          KeyValueRow(label: t("storage.nextStorageAlert"), value: Format.moment(next, t.locale, now: Date().millis))
        }
      }
    }
  }
}

/// A one-time secret (initial password, invite link) with copy, share and done.
struct SecretCard: View {
  @Environment(\.l10n) private var t
  let title: String
  let message: String
  let secret: String
  let shareText: String
  let shareLabel: String
  let doneLabel: String
  let onDone: () -> Void
  @State private var copied = false

  var body: some View {
    Card {
      Text(title).font(.headline).foregroundStyle(Color.ink)
      Copy(message)
      Text(secret)
        .font(.body.monospaced())
        .textSelection(.enabled)
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.background, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
      HStack(spacing: Space.s) {
        Button {
          UIPasteboard.general.string = secret
          copied = true
        } label: {
          Label(copied ? t("common.copied") : t("common.copy"), systemImage: copied ? "checkmark" : "doc.on.doc").frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        ShareLink(item: shareText) {
          Label(shareLabel, systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
      }
      Button(doneLabel, action: onDone).frame(maxWidth: .infinity)
    }
  }
}

/// Asks how long a manual lock/unlock override should last.
struct DurationChoices: ViewModifier {
  @Environment(\.l10n) private var t
  @Binding var isPresented: Bool
  let onChoose: (OverrideDuration) -> Void

  func body(content: Content) -> some View {
    content.confirmationDialog(t("control.durationTitle"), isPresented: $isPresented, titleVisibility: .visible) {
      ForEach(OverrideDuration.allCases, id: \.self) { duration in
        Button(t("control.\(duration.labelKey)")) { onChoose(duration) }
      }
      Button(t("common.cancel"), role: .cancel) {}
    }
  }
}

extension View {
  func durationChoices(isPresented: Binding<Bool>, onChoose: @escaping (OverrideDuration) -> Void) -> some View {
    modifier(DurationChoices(isPresented: isPresented, onChoose: onChoose))
  }
}
