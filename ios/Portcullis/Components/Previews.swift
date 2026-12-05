import PortcullisAPI
import PortcullisCore
import SwiftUI

// Previews replace the Expo app's Storybook stories. They run on the swift-dependencies
// `previewValue`s: no device is trusted, storage is in memory and every network call fails, so
// screens show their signed-out, loading and error states.

private struct PreviewHost<Content: View>: View {
  var language: Language = .en
  @ViewBuilder var content: Content
  @State private var app = AppModel()

  var body: some View {
    let l10n = L10n(language: language)
    content
      .environment(app)
      .environment(\.l10n, l10n)
      .environment(\.locale, l10n.locale)
      .tint(.accent)
  }
}

#Preview("Welcome") {
  PreviewHost { NavigationStack { LoginView(showSetup: .constant(false)) } }
}

#Preview("Welcome · German, dark") {
  PreviewHost(language: .de) { NavigationStack { LoginView(showSetup: .constant(false)) } }
    .preferredColorScheme(.dark)
}

#Preview("Setup") {
  PreviewHost { SetupFlowView() }
}

#Preview("Connect") {
  PreviewHost { NavigationStack { ConnectView() } }
}

#Preview("Join · invalid link") {
  PreviewHost { JoinView(link: "https://portcullis.sventschui.ch/invite#v=1") }
}

#Preview("Protection card") {
  PreviewHost {
    ScreenScroll {
      ProtectionCard(isProtected: true, eyebrow: "Protected", title: "Locked", subtitle: "Flap locked", indicator: ("Live", true)) {
        SecondaryButton(title: "Unlock now") {}
        GlassIconButton(symbol: "video", label: "Live view") {}
      }
      ProtectionCard(isProtected: false, eyebrow: "Logging actuator", title: "Unlocked (simulated)", subtitle: "Nothing moves physically.")
    }
  }
}

#Preview("Stats and notices") {
  PreviewHost {
    ScreenScroll {
      HStack(spacing: 12) {
        StatCard(icon: "pawprint", value: "7", label: "Visits today", trend: [0, 1, 3, 0, 2, 1])
        StatCard(icon: "hare", tone: .warning, value: "1", label: "Prey detected", trend: [0, 0, 1, 0, 0, 0])
      }
      Notice(title: "Keep Portcullis nearby", message: "Stay within a few metres while setting up.")
      Notice(tone: .warning, title: "Storage is getting full", message: "Older recordings are removed first.")
      Notice(tone: .error, title: "Couldn’t verify this Portcullis", message: "Nothing was sent.")
      StatusPill(tone: .success, label: "Ready")
      KeyValueRow(label: "Camera", value: "online")
    }
  }
}

#Preview("States") {
  PreviewHost {
    ScreenScroll {
      LoadingState(label: "Loading")
      EmptyState(icon: "cat", title: "No visits recorded yet.", message: "Visits appear here as soon as the camera detects a cat.")
      ErrorState(error: ApiError(status: 503), retrying: false) {}
      Skeleton(height: 130)
    }
  }
}

#Preview("Setup components") {
  PreviewHost {
    SetupScaffold(step: 2, label: "Wi-Fi", onBack: {}, onClose: {}) {
      FeatureIcon(symbol: "wifi")
      ScreenTitle(eyebrow: "Wi-Fi", title: "Joining Home", message: "This takes up to a minute.")
      InsetGroup(padded: true) {
        ProgressStep(label: "Details sent", state: .done)
        ProgressStep(label: "Joining network", state: .active)
        ProgressStep(label: "Getting an address", state: .pending)
      }
    } footer: {
      SecondaryButton(title: "Cancel") {}
    }
  }
}

/// Every prey finding a visit row can show.
@MainActor
private var visitRows: some View {
  func visit(_ id: String, seconds: Int64?, prey: Bool?, confidence: Double? = nil) -> EventSummary {
    let start: Millis = 1_788_636_900_000
    return EventSummary(
      id: id, cursor: id, startedAt: start, endedAt: seconds.map { start + $0 * 1000 }, direction: .approaching,
      preyDetected: prey, preyConfidence: confidence, recordingStatus: .complete)
  }
  return NavigationStack {
    ScreenScroll {
      GroupCard {
        EventRow(event: visit("a", seconds: 24, prey: true, confidence: 0.87))
        EventRow(event: visit("b", seconds: 65, prey: true))
        EventRow(event: visit("c", seconds: 24, prey: false))
        EventRow(event: visit("d", seconds: 38_100, prey: false))
        EventRow(event: visit("e", seconds: nil, prey: nil))
      }
    }
  }
}

#Preview("Visit rows") {
  PreviewHost { visitRows }
}

#Preview("Visit rows · German, dark") {
  PreviewHost(language: .de) { visitRows }
    .preferredColorScheme(.dark)
}

#Preview("Visit rows · German, accessibility text") {
  PreviewHost(language: .de) { visitRows }
    .dynamicTypeSize(.accessibility3)
}

#Preview("Detection track") {
  PreviewHost {
    ScreenScroll {
      DetectionTrack(
        segments: [TrackSegment(start: 0.1, end: 0.35, finding: .cat), TrackSegment(start: 0.35, end: 0.55, finding: .prey)],
        position: 0.42, lengthSeconds: 24
      ) { _ in }
    }
  }
}

/// A clip without images: frames without detections, a cat, prey and a lost image; the strip
/// still loads later pages.
@MainActor
private func filmstrip(selected: String) -> some View {
  let start: Millis = 1_788_636_900_000
  let cat = Detection(className: "cat_without_prey", confidence: 0.91, box: [0.2, 0.15, 0.5, 0.7], trackId: "t1", preyAssociation: nil)
  let prey = Detection(className: "catface_with_mouse", confidence: 0.87, box: [0.45, 0.4, 0.7, 0.35], trackId: "t2", preyAssociation: "t1")
  let frames = [[], [], [cat], [cat], [cat, prey], [cat, prey], [cat], []].enumerated().map { index, detections in
    DetectionFrame(
      id: "\(index)", cursor: "\(index)", capturedAt: start + Millis(index) * 500, width: 416, height: 312, available: index != 3,
      modelVersion: "preview", rotate180: false, videoOffsetSeconds: nil,
      transform: .init(crop: [0, 0, 1, 1], modelWidth: 416, modelHeight: 416, scaleX: 1, scaleY: 1, padLeft: 0, padTop: 0),
      detections: detections)
  }
  return ScreenScroll {
    FrameFilmstrip(eventId: "preview", frames: frames, selectedId: selected, startedAt: start, loadingMore: true) { _ in }
  }
}

#Preview("Filmstrip") {
  PreviewHost { filmstrip(selected: "4") }
}

#Preview("Filmstrip · German, dark, empty frame selected") {
  PreviewHost(language: .de) { filmstrip(selected: "1") }
    .preferredColorScheme(.dark)
}

#Preview("Filmstrip · accessibility text") {
  PreviewHost { filmstrip(selected: "2") }
    .dynamicTypeSize(.accessibility3)
}

/// Every way adding an account can end.
@MainActor
private var accountOutcomes: some View {
  let mia = User(value1: .init(id: "u1", username: "mia"), value2: .init(mustChangePassword: true))
  let notices: [AccountNotice] = [
    .created(AccountPassword(userId: "u2", username: "sam", password: "example-one-time-password")),
    .lost(mia),
    .unknown(username: "alex"),
    .unknown(username: "kim", failure: LocalizedText("errors.network")),
  ]
  return ScreenScroll {
    Card { AccountNotAddedNotice(notAdded: AccountNotAdded(username: "robin", reason: LocalizedText("users.notAddedBody"))) }
    ForEach(notices) { notice in
      AccountNoticeCard(notice: notice, onDismiss: { _ in }, onRecreate: { _ in }, onCheck: { _ in })
    }
  }
}

#Preview("Account outcomes") {
  PreviewHost { accountOutcomes }
}

#Preview("Account outcomes · German, dark") {
  PreviewHost(language: .de) { accountOutcomes }
    .preferredColorScheme(.dark)
}
