import PortcullisCore
import SwiftUI

/// A large rounded tile with a gradient and a symbol, heading a setup screen.
struct FeatureIcon: View {
  let symbol: String
  var tone: Tone = .accent

  var body: some View {
    Image(systemName: symbol)
      .font(.system(size: 34, weight: .semibold))
      .foregroundStyle(.white)
      .frame(width: 72, height: 72)
      .background(
        LinearGradient(colors: tone.gradient, startPoint: .topLeading, endPoint: .bottomTrailing),
        in: RoundedRectangle(cornerRadius: 20, style: .continuous)
      )
      .shadow(color: tone.gradient[1].opacity(0.35), radius: 12, y: 6)
      .accessibilityHidden(true)
  }
}

/// Eyebrow, title and body of a setup screen.
struct ScreenTitle: View {
  var tone: Tone = .accent
  let eyebrow: String
  let title: String
  var message: String?

  var body: some View {
    VStack(alignment: .leading, spacing: Space.s) {
      Text(eyebrow.uppercased())
        .font(.footnote.weight(.semibold))
        .foregroundStyle(tone.ink)
      Text(title)
        .font(.largeTitle.weight(.bold))
        .foregroundStyle(Color.ink)
        .accessibilityAddTraits(.isHeader)
      if let message {
        Text(message).font(.body).foregroundStyle(Color.muted)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

enum StepState { case done, active, pending }

/// One line of a progress checklist.
struct ProgressStep: View {
  @Environment(\.l10n) private var t
  let label: String
  let state: StepState

  var body: some View {
    HStack(spacing: Space.m) {
      Group {
        switch state {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accent)
        case .active: ProgressView()
        case .pending: Image(systemName: "circle").foregroundStyle(Color.placeholder)
        }
      }
      .frame(width: 24, height: 24)
      Text(label).foregroundStyle(state == .pending ? Color.muted : Color.ink)
      Spacer(minLength: 0)
    }
    .padding(.vertical, 6)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(label), \(t(stateKey))")
  }

  private var stateKey: String {
    switch state {
    case .done: return "common.progress.done"
    case .active: return "common.progress.active"
    case .pending: return "common.progress.pending"
    }
  }
}

/// A padded group on the grouped background, for checklists in setup.
struct InsetGroup<Content: View>: View {
  var padded = false
  @ViewBuilder var content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: padded ? Space.xs : 0) { content }
      .padding(padded ? Space.m : 0)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.card, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
      .clipShape(RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
  }
}

/// Setup chrome: the step bar (back, "Step n of 4", close), scrolling content and a pinned footer.
struct SetupScaffold<Content: View, Footer: View>: View {
  @Environment(\.l10n) private var t
  let step: Int
  let label: String
  var onBack: (() -> Void)?
  var onClose: (() -> Void)?
  @ViewBuilder var content: Content
  @ViewBuilder var footer: Footer

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        circleButton("chevron.left", label: t("setup.bar.back"), action: onBack)
        Spacer()
        VStack(spacing: 6) {
          HStack(spacing: 4) {
            ForEach(1...4, id: \.self) { index in
              Capsule().fill(index <= step ? Color.accent : Color.border).frame(width: 28, height: 4)
            }
          }
          Text(label)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(t("setup.step.indicator", ["step": String(step), "label": label]))
        Spacer()
        circleButton("xmark", label: t("setup.bar.close"), action: onClose)
      }
      .padding(.horizontal, Space.m)
      .padding(.vertical, Space.s)
      ScrollView {
        VStack(alignment: .leading, spacing: Space.l) { content }
          .padding(Space.m)
          .frame(maxWidth: 560)
          .frame(maxWidth: .infinity)
      }
      VStack(spacing: Space.s) { footer }
        .padding(.horizontal, Space.m)
        .padding(.top, Space.s)
        .padding(.bottom, Space.m)
        .frame(maxWidth: 560)
    }
    .background(Color.background)
  }

  @ViewBuilder
  private func circleButton(_ symbol: String, label: String, action: (() -> Void)?) -> some View {
    if let action {
      Button(action: action) {
        Image(systemName: symbol)
          .font(.body.weight(.semibold))
          .frame(width: 44, height: 44)
          .background(Color.card, in: Circle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(Color.ink)
      .accessibilityLabel(label)
    } else {
      Color.clear.frame(width: 44, height: 44)
    }
  }
}

/// Secondary text under the setup footer button.
struct Footnote: View {
  let text: String
  init(_ text: String) { self.text = text }
  var body: some View {
    Text(text).font(.footnote).foregroundStyle(Color.muted).multilineTextAlignment(.center)
  }
}
