import PortcullisMedia
import PortcullisCore
import SwiftUI

/// Visit labels in the app's language.
extension L10n {
  /// "Today · Sat 5 Sept", "Yesterday · Fri 4 Sept", "Thursday · 3 Sept" or "Mon 24 Aug".
  func dayHeading(_ ms: Millis, now: Millis = Date().millis) -> String {
    let days = Format.calendarDaysAgo(ms, now: now)
    if days == 0 || days == 1 {
      return self(days == 0 ? "events.day.today" : "events.day.yesterday", ["date": Format.dayMonth(ms, locale, weekday: true, now: now)])
    }
    if days > 1 && days < 7 {
      return self("events.day.weekday", ["weekday": Format.weekday(ms, locale), "date": Format.dayMonth(ms, locale, weekday: false, now: now)])
    }
    return Format.dayMonth(ms, locale, weekday: true, now: now)
  }

  /// "24 sec", "1 min 5 sec", "10 h 35 min", or "Still in progress" while the visit is open.
  func duration(_ event: EventSummary) -> String {
    guard let total = EventsPresentation.durationSeconds(event) else { return self("event.ongoing") }
    let rounded = Int(total.rounded())
    if rounded < 60 { return self("events.duration.seconds", ["count": Format.number(rounded, locale)]) }
    if rounded >= 3600 {
      return self("events.duration.hoursMinutes", ["hours": Format.number(rounded / 3600, locale), "minutes": Format.number((rounded % 3600) / 60, locale)])
    }
    let minutes = Format.number(rounded / 60, locale)
    let seconds = rounded % 60
    return seconds == 0
      ? self("events.duration.minutes", ["minutes": minutes])
      : self("events.duration.minutesSeconds", ["minutes": minutes, "seconds": Format.number(seconds, locale)])
  }

  /// The prey finding as shown to people; never claims a physical block.
  func prey(_ event: EventSummary) -> String {
    let finding = PreyFinding(event)
    if case .confidence(let value) = finding {
      return self("events.prey.confidence", ["confidence": Format.percent(value, locale)])
    }
    return self("events.prey.\(finding.key)")
  }

  /// A model class as shown to people: "Cat with mouse"; unknown classes lose their underscores.
  func detectionClass(_ className: String) -> String {
    EventsPresentation.detectionClassKey(className).map { self("event.className.\($0)") } ?? className.replacingOccurrences(of: "_", with: " ")
  }
}

/// One visit in a list: thumbnail, what happened, its duration and prey finding, and when it was.
/// Narrow rows move the time below the text; accessibility text sizes also move the text below
/// the thumbnail.
struct EventRow: View {
  @Environment(\.l10n) private var t
  @Environment(\.media) private var media
  @Environment(\.dynamicTypeSize) private var typeSize
  let event: EventSummary

  private struct Facts {
    let isPrey: Bool
    let title: String
    let duration: String
    let finding: String?
    let time: String
  }

  var body: some View {
    let text = VisitRowText(event, locale: t.locale)
    let facts = Facts(
      isPrey: text.isPrey, title: t(text.title), duration: t.duration(event), finding: text.finding.map { t($0) },
      time: Format.time(event.startedAt, t.locale))
    NavigationLink(value: MainRoute.event(event.id)) {
      Group {
        if typeSize.isAccessibilitySize {
          VStack(alignment: .leading, spacing: Space.s) {
            HStack {
              thumbnail
              Spacer(minLength: 0)
              chevron
            }
            details(facts, showsTime: true)
          }
        } else {
          ViewThatFits(in: .horizontal) {
            columns(facts, timeBelow: false)
            columns(facts, timeBelow: true)
          }
        }
      }
      .padding(.horizontal, Space.m)
      .padding(.vertical, 12)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(VisitRowText.spoken(title: facts.title, duration: facts.duration, finding: facts.finding, time: facts.time))
  }

  private func columns(_ facts: Facts, timeBelow: Bool) -> some View {
    HStack(spacing: 12) {
      thumbnail
      details(facts, showsTime: timeBelow)
      if !timeBelow { time(facts).fixedSize() }
      chevron
    }
  }

  private func details(_ facts: Facts, showsTime: Bool) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(facts.title)
        .font(.body.weight(.medium))
        .foregroundStyle(facts.isPrey ? Color.warningInk : Color.ink)
      subtitle(facts)
        .font(.subheadline)
        .foregroundStyle(Color.muted)
        // Takes the width that is left and wraps in it. With no ideal width of its own, a long
        // subtitle alone never moves the time below the text.
        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
      if showsTime { time(facts) }
    }
  }

  /// Duration and prey finding on one line, or one below the other where that does not fit.
  @ViewBuilder
  private func subtitle(_ facts: Facts) -> some View {
    if let finding = facts.finding {
      let tinted = Text(finding).foregroundStyle(facts.isPrey ? Color.warningInk : Color.muted)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 0) {
          Text(facts.duration + t("common.listSeparator"))
          tinted
        }
        .lineLimit(1)
        VStack(alignment: .leading, spacing: 2) {
          Text(facts.duration).fixedSize(horizontal: false, vertical: true)
          tinted.fixedSize(horizontal: false, vertical: true)
        }
      }
    } else {
      Text(facts.duration)
    }
  }

  private func time(_ facts: Facts) -> some View {
    Text(facts.time).font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
  }

  private var thumbnail: some View {
    ZStack(alignment: .topTrailing) {
      LazyImage(request: media?.image("/events/\(event.id.urlPathEncoded)/thumbnail")) { state in
        if let image = state.image {
          image.resizable().scaledToFill()
        } else {
          Image(systemName: event.preyDetected == true ? "pawprint" : "cat")
            .font(.system(size: 20))
            .foregroundStyle(Color.accent)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.accentSoft)
        }
      }
      .pipeline(media?.pipeline ?? .shared)
      .frame(width: 64, height: 48)
      .clipShape(RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
      if event.preyDetected == true {
        // A fixed size: the mark must stay inside its badge at every text size.
        Image(systemName: "exclamationmark")
          .font(.system(size: 11, weight: .heavy))
          .foregroundStyle(.white)
          .frame(width: 18, height: 18)
          .background(Color.preySolid, in: Circle())
          .offset(x: 4, y: -4)
      }
    }
  }

  private var chevron: some View {
    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.placeholder)
  }
}

/// A detection frame with its boxes, labels and confidences drawn over the image.
struct FrameImage<Overlay: View>: View {
  @Environment(\.l10n) private var t
  @Environment(\.media) private var media
  let eventId: String
  let frame: DetectionFrame
  /// Cuts boxes to the image and keeps each label on one line inside it.
  var fitsLabels = false
  @ViewBuilder var overlay: Overlay

  var body: some View {
    let aspect = CGFloat(frame.width) / CGFloat(max(1, frame.height))
    ZStack {
      Color.media
      if frame.available {
        LazyImage(request: media?.image(frame.imagePath(eventId: eventId))) { state in
          if let image = state.image {
            image.resizable().scaledToFit()
          } else if state.error != nil {
            unavailable
          } else {
            ProgressView().tint(.onMedia)
          }
        }
        .pipeline(media?.pipeline ?? .shared)
      } else {
        unavailable
      }
      if !fitsLabels {
        DetectionOverlay(detections: frame.detections)
      } else if frame.available {
        // Boxes over the note about a lost image would only cross it out.
        FittedDetectionOverlay(detections: frame.detections)
      }
      overlay
    }
    .aspectRatio(aspect, contentMode: .fit)
    .clipShape(RoundedRectangle(cornerRadius: Radius.l, style: .continuous))
    .accessibilityElement(children: .combine)
    .accessibilityLabel(t("event.frameLabel", ["time": Format.time(frame.capturedAt, t.locale, seconds: true)]))
  }

  private var unavailable: some View {
    Label(t("event.frameUnavailable"), systemImage: "photo").font(.footnote).foregroundStyle(Color.onMedia)
  }
}

extension FrameImage where Overlay == EmptyView {
  init(eventId: String, frame: DetectionFrame) {
    self.init(eventId: eventId, frame: frame) { EmptyView() }
  }
}

/// Boxes in normalized source coordinates ([x, y, width, height] of the upright image).
struct DetectionOverlay: View {
  @Environment(\.l10n) private var t
  let detections: [Detection]

  var body: some View {
    let highlights = EventsPresentation.preyHighlights(detections)
    GeometryReader { geometry in
      ForEach(Array(detections.enumerated()), id: \.offset) { index, detection in
        let box = detection.box
        if box.count == 4 {
          let prey = highlights[index]
          let rect = CGRect(
            x: box[0] * geometry.size.width, y: box[1] * geometry.size.height,
            width: box[2] * geometry.size.width, height: box[3] * geometry.size.height)
          ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6)
              .strokeBorder(prey ? Color.detectionPrey : Color.detectionCat, lineWidth: 2)
            Text(t("event.detection", ["className": t.detectionClass(detection.className), "confidence": Format.percent(detection.confidence, t.locale)]))
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 4)
              .padding(.vertical, 2)
              .background(prey ? Color.detectionPreyLabel : Color.detectionCatLabel, in: RoundedRectangle(cornerRadius: 4))
              .offset(y: rect.minY > 18 ? -18 : 0)
          }
          .frame(width: rect.width, height: rect.height)
          .position(x: rect.midX, y: rect.midY)
        }
      }
    }
    .accessibilityHidden(true)
  }
}

/// Labelled boxes that stay readable around small detections near an edge: each is cut to the
/// image, and its label keeps to one line inside it.
struct FittedDetectionOverlay: View {
  @Environment(\.l10n) private var t
  let detections: [Detection]

  var body: some View {
    let boxes = Array(EventsPresentation.displayBoxes(detections).enumerated())
    GeometryReader { geometry in
      let image = geometry.size
      let points = { (rect: CGRect) in
        CGRect(x: rect.minX * image.width, y: rect.minY * image.height, width: rect.width * image.width, height: rect.height * image.height)
      }
      ZStack(alignment: .topLeading) {
        ForEach(boxes, id: \.offset) { _, box in
          let rect = points(box.rect)
          RoundedRectangle(cornerRadius: 6)
            .strokeBorder(box.prey ? Color.detectionPrey : Color.detectionCat, lineWidth: 2)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
        }
        // Above every box, so that no outline crosses a label.
        ForEach(boxes, id: \.offset) { _, box in
          let rect = points(box.rect)
          label(box)
            .alignmentGuide(.leading) { -EventsPresentation.labelOrigin(box: rect, label: CGSize(width: $0.width, height: $0.height), image: image).x }
            .alignmentGuide(.top) { -EventsPresentation.labelOrigin(box: rect, label: CGSize(width: $0.width, height: $0.height), image: image).y }
        }
      }
      .frame(width: image.width, height: image.height, alignment: .topLeading)
    }
    // The image does not grow with the text; the same facts are written out below it.
    .dynamicTypeSize(...DynamicTypeSize.xLarge)
    .accessibilityHidden(true)
  }

  private func label(_ box: DisplayBox) -> some View {
    Text(t("event.detection", ["className": t.detectionClass(box.detection.className), "confidence": Format.percent(box.detection.confidence, t.locale)]))
      .font(.caption2.weight(.semibold))
      .foregroundStyle(.white)
      .lineLimit(1)
      .padding(.horizontal, 4)
      .padding(.vertical, 2)
      .background(box.prey ? Color.detectionPreyLabel : Color.detectionCatLabel, in: RoundedRectangle(cornerRadius: 4))
  }
}

/// Every frame of a clip, oldest first, as a strip of thumbnails that keeps the selected one in
/// the middle. A spinner ends the strip while later pages load. Spans the screen's gutters.
struct FrameFilmstrip: View {
  @Environment(\.l10n) private var t
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// Thumbnails grow with the offsets below them, up to twice their size.
  @ScaledMetric(relativeTo: .caption2) private var scaledWidth: CGFloat = 64
  let eventId: String
  let frames: [DetectionFrame]
  let selectedId: String
  let startedAt: Millis
  var loadingMore = false
  let onSelect: (String) -> Void

  var body: some View {
    let width = min(scaledWidth, 128)
    ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        LazyHStack(alignment: .top, spacing: Space.s) {
          ForEach(Array(frames.enumerated()), id: \.element.id) { index, frame in
            FilmstripFrame(
              eventId: eventId, frame: frame, number: index + 1,
              offset: EventsPresentation.frameOffset(frame, startedAt: startedAt, t.locale),
              selected: frame.id == selectedId, width: width
            ) { onSelect(frame.id) }
            .id(frame.id)
          }
          if loadingMore {
            ProgressView()
              .frame(width: width, height: FilmstripFrame.imageHeight(width: width))
              .accessibilityLabel(t("common.loading"))
          }
        }
        .padding(.horizontal, Space.m)
        // Room for the selection ring, which the scroll view would otherwise clip.
        .padding(.top, Space.xs)
      }
      .scrollIndicators(.hidden)
      .padding(.top, -Space.xs)
      .padding(.horizontal, -Space.m)
      .accessibilityElement(children: .contain)
      .accessibilityLabel(t("event.frames"))
      .onAppear { proxy.scrollTo(selectedId, anchor: .center) }
      .onChange(of: selectedId) { _, id in
        withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(id, anchor: .center) }
      }
    }
  }
}

/// One entry of the filmstrip: a thumbnail with its boxes above its offset in the visit. Frames
/// without detections are dimmed. The selected one has a ring around its image, clear of the
/// boxes, and an accented offset.
struct FilmstripFrame: View {
  @Environment(\.l10n) private var t
  @Environment(\.media) private var media
  let eventId: String
  let frame: DetectionFrame
  /// Position in the clip, from 1.
  let number: Int
  let offset: String
  let selected: Bool
  let width: CGFloat
  let action: () -> Void

  static func imageHeight(width: CGFloat) -> CGFloat { width * 3 / 4 }

  var body: some View {
    Button(action: action) {
      VStack(spacing: Space.s) {
        thumbnail
        Text(offset)
          .font(.caption2.monospacedDigit().weight(selected ? .semibold : .regular))
          .foregroundStyle(selected ? Color.accent : Color.muted)
          .lineLimit(1)
          .minimumScaleFactor(0.5)
      }
      .frame(width: width)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(t("event.frameNumber", ["number": Format.number(number, t.locale), "offset": offset]))
    .accessibilityValue(spokenFinding)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private var thumbnail: some View {
    let shape = RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
    return ZStack {
      Color.media
      ZStack {
        if frame.available {
          LazyImage(request: media?.image(frame.imagePath(eventId: eventId))) { state in
            if let image = state.image {
              image.resizable()
            } else if state.error != nil {
              unavailable
            }
          }
          .pipeline(media?.pipeline ?? .shared)
        } else {
          unavailable
        }
        CompactDetectionOverlay(detections: frame.detections)
      }
      .aspectRatio(CGFloat(frame.width) / CGFloat(max(1, frame.height)), contentMode: .fit)
    }
    .frame(width: width, height: Self.imageHeight(width: width))
    .clipShape(shape)
    .opacity(EventsPresentation.isDimmed(frame, selected: selected) ? 0.6 : 1)
    .overlay {
      if selected {
        RoundedRectangle(cornerRadius: Radius.s + Space.xs, style: .continuous)
          .strokeBorder(Color.accent, lineWidth: 2.5)
          .padding(-Space.xs)
      }
    }
  }

  private var unavailable: some View {
    Image(systemName: "photo")
      .font(.system(size: 14))
      .foregroundStyle(Color.onMedia.opacity(0.7))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  /// What sets frames apart without seeing them: prey, the most telling prediction, a lost image.
  private var spokenFinding: String {
    var facts: [String] = []
    if EventsPresentation.finding(frame) == .prey { facts.append(t("event.preyOnFrame")) }
    if let primary = EventsPresentation.primaryDetection(frame)?.detection {
      facts.append(t("event.frameSummary", ["className": t.detectionClass(primary.className), "confidence": Format.percent(primary.confidence, t.locale)]))
    } else {
      facts.append(t("event.noDetections"))
    }
    if !frame.available { facts.append(t("event.frameUnavailable")) }
    return EventsPresentation.spokenList(facts)
  }
}

/// Thin boxes without labels, for thumbnails; never drawn outside the image.
struct CompactDetectionOverlay: View {
  let detections: [Detection]

  var body: some View {
    GeometryReader { geometry in
      ForEach(Array(EventsPresentation.displayBoxes(detections).enumerated()), id: \.offset) { _, box in
        RoundedRectangle(cornerRadius: 4)
          .strokeBorder(box.prey ? Color.detectionPrey : Color.detectionCat, lineWidth: 1.5)
          .frame(width: box.rect.width * geometry.size.width, height: box.rect.height * geometry.size.height)
          .offset(x: box.rect.minX * geometry.size.width, y: box.rect.minY * geometry.size.height)
      }
    }
    .accessibilityHidden(true)
  }
}

/// A translucent label laid over media.
struct MediaBadge: View {
  var icon: String?
  let label: String

  var body: some View {
    HStack(spacing: 6) {
      if let icon { Image(systemName: icon) }
      Text(label)
    }
    .font(.footnote.weight(.semibold))
    .foregroundStyle(Color.onMedia)
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(Color.mediaScrim, in: Capsule())
  }
}

/// Detection stretches across the clip, with the current position and a legend.
struct DetectionTrack: View {
  @Environment(\.l10n) private var t
  let segments: [TrackSegment]
  let position: Double
  let lengthSeconds: Double
  let onSelect: (Double) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.s) {
      Text(t("event.trackTitle")).font(.headline).foregroundStyle(Color.ink)
      GeometryReader { geometry in
        ZStack(alignment: .leading) {
          Capsule().fill(Color.detectionNone)
          ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
            Rectangle()
              .fill(segment.finding == .prey ? Color.detectionPrey : Color.detectionCat)
              .frame(width: max(2, (segment.end - segment.start) * geometry.size.width))
              .offset(x: segment.start * geometry.size.width)
          }
          Capsule()
            .fill(Color.ink)
            .frame(width: 3, height: 20)
            .offset(x: min(max(0, position), 1) * geometry.size.width - 1.5)
        }
        .frame(height: 12)
        .clipShape(Capsule())
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onEnded { onSelect(min(1, max(0, $0.location.x / geometry.size.width))) })
      }
      .frame(height: 24)
      HStack {
        Text(Format.duration(0, t.locale))
        Spacer()
        Text(Format.duration(lengthSeconds, t.locale))
      }
      .font(.caption.monospacedDigit())
      .foregroundStyle(Color.muted)
      // One entry below the other where large text would otherwise break words apart.
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.m) { legendEntries }
        VStack(alignment: .leading, spacing: Space.s) { legendEntries }
      }
      .font(.caption)
    }
    .padding(Space.m)
    .background(Color.card, in: RoundedRectangle(cornerRadius: Radius.l, style: .continuous))
  }

  @ViewBuilder
  private var legendEntries: some View {
    legend(Color.detectionCat, t("event.legend.cat"))
    legend(Color.detectionPrey, t("event.legend.prey"))
    legend(Color.detectionNone, t("event.legend.none"))
  }

  private func legend(_ color: Color, _ label: String) -> some View {
    HStack(spacing: 6) {
      Circle().fill(color).frame(width: 8, height: 8)
      Text(label).foregroundStyle(Color.muted)
    }
  }
}

extension DetectionFrame {
  /// The API path of the frame's image.
  func imagePath(eventId: String) -> String { "/events/\(eventId.urlPathEncoded)/frames/\(id.urlPathEncoded)" }
}

extension String {
  /// One path segment, percent-encoded.
  var urlPathEncoded: String {
    addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? self
  }
}
