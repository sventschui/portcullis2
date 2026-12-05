import PortcullisAPI
import PortcullisCore
import SwiftUI

/// Visits: filter (all / with prey), grouped by day, cursor pagination, pull to refresh.
struct EventsView: View {
  @Environment(AppModel.self) private var app
  var body: some View { EventsContent(session: app.session) }
}

@MainActor
private func eventsQuery(_ session: SessionModel, _ filter: EventFilter) -> (QueryKey, @Sendable (String?) async throws -> EventPage) {
  let api = session.api
  return (QueryKey("events", "list", filter.rawValue), { cursor in
    guard let api else { throw LocalizedFailure(.noServer) }
    return try await api.call { try await $0.listEvents(query: filter.query(cursor: cursor)).ok.body.json }
  })
}

private struct EventsContent: View {
  @Environment(\.l10n) private var t
  let session: SessionModel
  @State private var filter = EventFilter.all
  @State private var events: InfiniteQuery<EventPage>

  init(session: SessionModel) {
    self.session = session
    let (key, fetch) = eventsQuery(session, .all)
    _events = State(initialValue: InfiniteQuery(session.queries, key: key, refetchInterval: .seconds(30),
      nextCursor: { $0.pageInfo.hasNextPage ? $0.pageInfo.endCursor : nil }, fetchPage: fetch))
  }

  var body: some View {
    let items = events.pages.flatMap(\.items)
    let groups = EventsPresentation.groupByDay(items, now: Date().millis)
    ScreenScroll(refresh: { await events.refetch() }) {
      Picker(t("events.title"), selection: $filter) {
        ForEach(EventFilter.offered, id: \.self) { Text(t("events.filter.\($0.rawValue)")).tag($0) }
      }
      .pickerStyle(.segmented)
      if events.isPending {
        LoadingState()
      } else if let error = events.error, items.isEmpty {
        ErrorState(error: error, retrying: events.isFetching) { await events.refetch() }
      } else if events.isSuccess && items.isEmpty {
        if filter == .all {
          EmptyState(icon: "cat", title: t("events.empty"), message: t("events.emptyBody"))
        } else {
          EmptyState(icon: "magnifyingglass", title: t("events.emptyFiltered"))
        }
      }
      ForEach(groups) { group in
        SectionHeader(t.dayHeading(group.items[0].startedAt))
        GroupCard {
          ForEach(group.items) { EventRow(event: $0) }
        }
      }
      if let error = events.nextPageError { ErrorMessage(error: error) }
      if events.hasNextPage {
        SecondaryButton(title: events.nextPageError != nil ? t("common.retry") : t("events.loadMore"), loading: events.isFetchingNextPage) {
          Task { await events.fetchNextPage() }
        }
      }
    }
    .navigationTitle(t("events.title"))
    .toolbar {
      if events.isSuccess {
        ToolbarItem(placement: .principal) { eyebrow(items) }
      }
    }
    .animation(.easeOut(duration: 0.2), value: items.map(\.id))
    .onChange(of: filter) { _, next in
      let (key, fetch) = eventsQuery(session, next)
      events.setKey(key, fetchPage: fetch)
    }
    .task { await events.run() }
  }

  private func eyebrow(_ items: [EventSummary]) -> some View {
    let today = EventsPresentation.todayCount(items, hasMore: events.hasNextPage, now: Date().millis)
    return VStack(spacing: 0) {
      Text(t("events.title")).font(.headline)
      Text(t(filter == .prey ? "events.todayPrey" : "events.today", ["more": today.complete ? "" : "+"], count: today.count))
        .font(.caption)
        .foregroundStyle(Color.muted)
    }
  }
}

/// One visit: the recording, the finding, the most telling frame, a timeline and notices.
struct EventDetailView: View {
  @Environment(AppModel.self) private var app
  let eventId: String
  var body: some View { EventDetailContent(session: app.session, eventId: eventId) }
}

private struct EventDetailContent: View {
  @Environment(\.l10n) private var t
  @Environment(\.dismiss) private var dismiss
  let session: SessionModel
  let eventId: String
  @State private var event: Query<EventDetail>
  @State private var frames: Query<FramePage>
  @State private var remove: Mutation<Void, Void>
  @State private var confirmingDelete = false
  @State private var scrolledPastMedia = false
  /// Height of the status and navigation bars, which lie over the player.
  @State private var barBottom: CGFloat = 0

  private static let playerHeight: CGFloat = 440

  /// The page loads enough frames at once to find the telling frame and the first prey.
  static let framesLimit = 100

  init(session: SessionModel, eventId: String) {
    self.session = session
    self.eventId = eventId
    _event = State(initialValue: session.query(QueryKey("event", eventId)) { api in
      try await api.call { try await $0.getEvent(path: .init(eventId: eventId)).ok.body.json }
    })
    _frames = State(initialValue: session.query(QueryKey("frames", eventId, "summary")) { api in
      try await api.call {
        try await $0.listDetectionFrames(path: .init(eventId: eventId), query: .init(limit: Self.framesLimit)).ok.body.json
      }
    })
    let queries = session.queries
    _remove = State(initialValue: Mutation { _ in
      let api = try session.requireAPI()
      _ = try await api.call { try await $0.deleteEvent(path: .init(eventId: eventId), headers: .init(xPortcullisClient: clientHeader)).noContent }
      queries.remove(QueryKey("event", eventId))
      queries.remove(QueryKey("frames", eventId))
      queries.invalidate(QueryKey("events"))
    })
  }

  var body: some View {
    let items = frames.data?.items ?? []
    ScrollView {
      if let detail = event.data {
        let summary = detail.summary
        VStack(spacing: 0) {
          EventPlayer(
            eventId: eventId,
            available: summary.recordingStatus != .unavailable,
            lengthSeconds: Double(EventsPresentation.clipLengthMs(summary, items)) / 1000,
            preyAtSeconds: EventsPresentation.preyOffsetSeconds(summary, items),
            controlsInset: Space.l
          )
          .frame(height: Self.playerHeight)
          VStack(alignment: .leading, spacing: Space.m) {
            Capsule().fill(Color.separator).frame(width: 36, height: 5).frame(maxWidth: .infinity).padding(.top, Space.s)
            ErrorMessage(error: remove.error)
            summaryView(summary)
            heroFrame(detail, items)
            timeline(summary, preyAt: EventsPresentation.firstPreyAt(items))
            notices(detail)
          }
          .padding(.horizontal, Space.m)
          .padding(.bottom, Space.xl)
          .background(Color.background, in: UnevenRoundedRectangle(topLeadingRadius: Radius.l, topTrailingRadius: Radius.l))
          .offset(y: -Space.l)
        }
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
      } else {
        VStack {
          if event.isPending { LoadingState() }
          if let error = event.error {
            let notFound = (error as? ApiError)?.status == 404
            ErrorState(error: error, retrying: event.isFetching, onRetry: notFound ? nil : { await event.refetch() })
          }
        }
        .padding(Space.m)
      }
    }
    .background(Color.background)
    .ignoresSafeArea(edges: event.data != nil ? .top : [])
    .onGeometryChange(for: CGFloat.self, of: \.safeAreaInsets.top) { barBottom = $0 }
    .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
      // The sheet overlaps the player by `Space.l`; the bar returns once the sheet reaches it.
      let past = offset > Self.playerHeight - Space.l - barBottom
      if past != scrolledPastMedia { withAnimation(.easeInOut(duration: 0.2)) { scrolledPastMedia = past } }
    }
    .mediaNavigationBar(title: t("navigation.visit"), overMedia: event.data != nil && !scrolledPastMedia)
    .refreshable {
      async let detail: Void = event.refetch()
      async let summary: Void = frames.refetch()
      _ = await (detail, summary)
    }
    .toolbar {
      if event.data != nil {
        ToolbarItem(placement: .topBarTrailing) {
          Button(role: .destructive) { confirmingDelete = true } label: {
            if remove.isPending { ProgressView() } else { Image(systemName: "trash") }
          }
          .disabled(remove.isPending)
          .accessibilityLabel(t("event.delete"))
        }
      }
    }
    .confirmationDialog(t("event.deleteConfirmTitle"), isPresented: $confirmingDelete, titleVisibility: .visible) {
      Button(t("common.delete"), role: .destructive) {
        Task {
          if await remove.run() != nil { dismiss() }
        }
      }
      Button(t("common.cancel"), role: .cancel) {}
    } message: {
      Text(t("event.deleteConfirmBody"))
    }
    .task { await event.run() }
    .task { await frames.run() }
  }

  private func summaryView(_ event: EventSummary) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      let (tone, icon): (Tone, String) =
        event.preyDetected == true ? (.warning, "pawprint") : event.preyDetected == false ? (.accent, "cat") : (.neutral, "clock")
      Label(t.prey(event), systemImage: icon)
        .font(.footnote.weight(.semibold))
        .foregroundStyle(tone.ink)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(tone.soft, in: Capsule())
      Text(event.preyDetected == true ? t("event.titlePrey") : t("events.direction.\(EventsPresentation.directionKey(event.direction))"))
        .font(.title.weight(.bold))
        .foregroundStyle(Color.ink)
        .accessibilityAddTraits(.isHeader)
      Text("\(t.dayHeading(event.startedAt))\(t("common.listSeparator"))\(Format.time(event.startedAt, t.locale))")
        .font(.subheadline)
        .foregroundStyle(Color.muted)
    }
  }

  @ViewBuilder
  private func heroFrame(_ detail: EventDetail, _ items: [DetectionFrame]) -> some View {
    if frames.isPending {
      LoadingState().aspectRatio(4 / 3, contentMode: .fit).background(Color.card, in: RoundedRectangle(cornerRadius: Radius.l))
    } else if let error = frames.error, frames.data == nil {
      ErrorState(error: error, retrying: frames.isFetching) { await frames.refetch() }
    } else if let index = EventsPresentation.heroFrameIndex(items) {
      let hero = items[index]
      let count = max(detail.savedFrameCount, items.count)
      NavigationLink(value: MainRoute.frames(eventId: eventId, frameId: hero.id)) {
        FrameImage(eventId: eventId, frame: hero) {
          VStack {
            Spacer()
            HStack {
              Spacer()
              MediaBadge(icon: "square.grid.2x2", label: t("event.allFrames", ["count": Format.number(count, t.locale)]))
            }
          }
          .padding(12)
        }
      }
      .buttonStyle(.plain)
    } else {
      EmptyState(icon: "photo.on.rectangle", title: t("event.framesEmpty"))
    }
  }

  private func timeline(_ event: EventSummary, preyAt: Millis?) -> some View {
    let time = { (ms: Millis) in Format.time(ms, t.locale, seconds: true) }
    return Card {
      timelineRow("eye", tone: .accent, label: t("event.started"), time: time(event.startedAt))
      if let preyAt {
        timelineRow("pawprint", tone: .warning, label: t("event.preyDetected"), time: time(preyAt))
      }
      timelineRow(
        "figure.walk", tone: .neutral, label: event.endedAt == nil ? t("event.ongoing") : t("event.ended"),
        time: event.endedAt.map(time) ?? "")
    }
  }

  private func timelineRow(_ icon: String, tone: Tone, label: String, time: String) -> some View {
    HStack(spacing: Space.m) {
      Image(systemName: icon)
        .font(.footnote.weight(.semibold))
        .foregroundStyle(tone.ink)
        .frame(width: 32, height: 32)
        .background(tone.soft, in: Circle())
      Text(label).foregroundStyle(Color.ink)
      Spacer()
      Text(time).font(.subheadline.monospacedDigit()).foregroundStyle(Color.muted)
    }
    .accessibilityElement(children: .combine)
  }

  /// Recording problems and retention notes; none when all is well.
  @ViewBuilder
  private func notices(_ detail: EventDetail) -> some View {
    let event = detail.summary
    if event.recordingStatus == .unavailable {
      Notice(tone: .warning, title: t("event.videoUnavailable"), message: t("errors.videoUnavailable"))
    }
    if event.recordingStatus == .partial && detail.recordingGaps.isEmpty {
      Notice(tone: .warning, title: t("event.recordingStatus", ["status": t("status.recording.partial")]), message: t("event.recordingPartial"))
    }
    if !detail.recordingGaps.isEmpty {
      Card {
        Copy(t("event.gapsTitle"))
        ForEach(Array(detail.recordingGaps.enumerated()), id: \.offset) { _, gap in
          let reason = EventsPresentation.gapReasonKey(gap.reason).map { t("event.gapReason.\($0)") } ?? gap.reason
          let start = Format.time(gap.startedAt, t.locale, seconds: true)
          let text = gap.endedAt.map {
            t("event.gap", ["start": start, "end": Format.time($0, t.locale, seconds: true), "reason": reason])
          } ?? t("event.gapOpen", ["start": start, "reason": reason])
          Copy(gap.summarized ? "\(t("event.gapSummarized")): \(text)" : text)
        }
      }
    }
    if detail.detailPruned {
      Notice(tone: .neutral, title: t("event.detailPruned"), message: t("storage.warningBody"))
    }
  }
}

private extension View {
  /// An inline bar that, while full-bleed media sits under it, shows only its buttons: no title, no
  /// background and no scroll edge effect. All three return once the media has scrolled away.
  func mediaNavigationBar(title: String, overMedia: Bool) -> some View {
    navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbarBackground(overMedia ? .hidden : .automatic, for: .navigationBar)
      .toolbar {
        ToolbarItem(placement: .principal) {
          Text(title)
            .font(.headline)
            .opacity(overMedia ? 0 : 1)
            .accessibilityHidden(overMedia)
        }
      }
      .modifier(TopScrollEdgeEffect(hidden: overMedia))
  }
}

private struct TopScrollEdgeEffect: ViewModifier {
  let hidden: Bool

  func body(content: Content) -> some View {
    if #available(iOS 26.0, *) {
      content.scrollEdgeEffectHidden(hidden, for: .top)
    } else {
      content
    }
  }
}

/// Every detection frame of a visit: a viewer, a filmstrip and the detections over time.
struct FramesView: View {
  @Environment(AppModel.self) private var app
  let eventId: String
  let frameId: String?
  var body: some View { FramesContent(session: app.session, eventId: eventId, frameId: frameId) }
}

private struct FramesContent: View {
  @Environment(\.l10n) private var t
  @Environment(\.dynamicTypeSize) private var typeSize
  let session: SessionModel
  let eventId: String
  @State private var selectedId: String?
  @State private var event: Query<EventDetail>
  @State private var frames: InfiniteQuery<FramePage>

  init(session: SessionModel, eventId: String, frameId: String?) {
    self.session = session
    self.eventId = eventId
    _selectedId = State(initialValue: frameId)
    _event = State(initialValue: session.query(QueryKey("event", eventId)) { api in
      try await api.call { try await $0.getEvent(path: .init(eventId: eventId)).ok.body.json }
    })
    let api = session.api
    _frames = State(initialValue: InfiniteQuery(session.queries, key: QueryKey("frames", eventId, "all"), nextCursor: {
      $0.pageInfo.hasNextPage ? $0.pageInfo.endCursor : nil
    }) { cursor in
      guard let api else { throw LocalizedFailure(.noServer) }
      return try await api.call {
        try await $0.listDetectionFrames(path: .init(eventId: eventId), query: .init(cursor: cursor, limit: 100)).ok.body.json
      }
    })
  }

  var body: some View {
    let items = frames.pages.flatMap(\.items)
    let found = items.firstIndex { $0.id == selectedId }
    let index = found ?? EventsPresentation.heroFrameIndex(items) ?? 0
    ScreenScroll {
      if event.isPending || frames.isPending { LoadingState() }
      if let error = event.error ?? (items.isEmpty ? frames.error : nil) {
        ErrorState(error: error, retrying: event.isFetching || frames.isFetching) {
          await event.refetch()
          await frames.refetch()
        }
      }
      if event.data != nil, frames.isSuccess, items.isEmpty {
        EmptyState(icon: "photo.on.rectangle", title: t("event.framesEmpty"))
      }
      if let detail = event.data, index < items.count {
        let summary = detail.summary
        viewer(
          items, index: index, total: frames.hasNextPage ? detail.savedFrameCount : items.count,
          startedAt: summary.startedAt, lengthMs: EventsPresentation.clipLengthMs(summary, items))
      }
    }
    .navigationTitle(t("event.clipFrames"))
    .navigationBarTitleDisplayMode(.inline)
    .task { await event.run() }
    .task { await frames.run() }
    // The track and the frame count describe the whole clip, so every page is loaded.
    .task(id: frames.pages.count) {
      if frames.hasNextPage, frames.nextPageError == nil { await frames.fetchNextPage() }
    }
  }

  @ViewBuilder
  private func viewer(_ frames: [DetectionFrame], index: Int, total: Int, startedAt: Millis, lengthMs: Millis) -> some View {
    let frame = frames[index]
    let fraction = { (ms: Millis) in lengthMs > 0 ? Double(ms - startedAt) / Double(lengthMs) : 0 }
    FrameImage(eventId: eventId, frame: frame, fitsLabels: true) { frameBadges(frame) }
    frameInfo(frames, index: index, total: total)
    // `self.frames` is the query; the parameter holds the frames loaded so far.
    FrameFilmstrip(
      eventId: eventId, frames: frames, selectedId: frame.id, startedAt: startedAt,
      loadingMore: self.frames.hasNextPage && self.frames.nextPageError == nil
    ) { selectedId = $0 }
    if let error = self.frames.nextPageError {
      ErrorMessage(error: error)
      SecondaryButton(title: t("common.retry")) {
        Task { await self.frames.fetchNextPage() }
      }
    }
    DetectionTrack(
      segments: EventsPresentation.detectionTrack(frames, startedAt: startedAt, lengthMs: lengthMs),
      position: fraction(frame.capturedAt),
      lengthSeconds: Double(lengthMs) / 1000
    ) { at in
      // The frame closest to the tapped position.
      let nearest = frames.min { abs(fraction($0.capturedAt) - at) < abs(fraction($1.capturedAt) - at) }
      selectedId = nearest?.id
    }
  }

  /// Capture time and prey mark along the bottom of the large frame, stacked where they do not
  /// fit side by side.
  private func frameBadges(_ frame: DetectionFrame) -> some View {
    let time = MediaBadge(label: Format.time(frame.capturedAt, t.locale, seconds: true))
    let prey = EventsPresentation.finding(frame) == .prey ? MediaBadge(icon: "pawprint", label: t("event.preyOnFrame")) : nil
    return ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.s) {
        time
        Spacer()
        prey
      }
      VStack(alignment: .leading, spacing: Space.s) {
        time
        prey
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    // The image does not grow with the text, so its badges stop growing early.
    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    .padding(12)
    .frame(maxHeight: .infinity, alignment: .bottom)
  }

  /// The selected frame in words, with steps to its neighbours; the steps move below the words at
  /// accessibility text sizes.
  private func frameInfo(_ frames: [DetectionFrame], index: Int, total: Int) -> some View {
    let large = typeSize.isAccessibilitySize
    let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
    return layout {
      VStack(alignment: .leading, spacing: 2) {
        Text(t("event.frameOf", ["number": Format.number(index + 1, t.locale), "total": Format.number(max(total, frames.count), t.locale)]))
          .font(.headline.monospacedDigit())
          .foregroundStyle(Color.ink)
        frameSummary(frames[index])
          .font(.subheadline)
          .foregroundStyle(Color.muted)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      HStack(spacing: 12) {
        step("chevron.left", label: t("event.previousFrame"), to: index > 0 ? frames[index - 1].id : nil)
        step("chevron.right", label: t("event.nextFrame"), to: index + 1 < frames.count ? frames[index + 1].id : nil)
      }
      .buttonStyle(.bordered)
      .buttonBorderShape(.circle)
    }
  }

  /// The most telling prediction, on one line wherever it fits, so that the filmstrip stays
  /// still while stepping through frames; narrow screens drop the word "confidence" first.
  @ViewBuilder
  private func frameSummary(_ frame: DetectionFrame) -> some View {
    let values = EventsPresentation.primaryDetection(frame).map {
      ["className": t.detectionClass($0.detection.className), "confidence": Format.percent($0.detection.confidence, t.locale)]
    }
    let full = values.map { t("event.frameSummary", $0) } ?? t("event.noDetections")
    let short = values.map { t("event.detection", $0) } ?? full
    if typeSize.isAccessibilitySize {
      Text(full).lineLimit(3, reservesSpace: true).minimumScaleFactor(0.8)
    } else {
      ViewThatFits(in: .horizontal) {
        Text(full).lineLimit(1)
        Text(short).lineLimit(1)
        Text(short).lineLimit(2).minimumScaleFactor(0.8)
      }
      // Read in full, however much fits.
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(full)
    }
  }

  private func step(_ symbol: String, label: String, to id: String?) -> some View {
    // The bordered style pads the symbol out to a 44 pt circle.
    Button { selectedId = id } label: { Image(systemName: symbol).frame(width: 30, height: 30) }
      .disabled(id == nil)
      .accessibilityLabel(label)
  }
}

/// The live camera, started on demand while this screen is visible and the app is in front.
struct LiveView: View {
  @Environment(AppModel.self) private var app
  var body: some View { LiveContent(session: app.session) }
}

private struct LiveContent: View {
  @Environment(\.l10n) private var t
  @Environment(\.scenePhase) private var scenePhase
  let session: SessionModel
  @State private var status: Query<Status>
  @State private var attempt = 0
  @State private var error: Error?
  @State private var visible = false

  init(session: SessionModel) {
    self.session = session
    _status = State(initialValue: session.statusQuery())
  }

  var body: some View {
    let camera = status.data?.camera
    let cameraReady = camera == .online
    let busy = (error as? ApiError)?.code == "LIVE_VIEW_BUSY"
    ScreenScroll {
      if status.isPending { LoadingState() }
      if let failure = status.error, status.data == nil {
        ErrorState(error: failure, retrying: status.isFetching) { await status.refetch() }
      }
      if status.data != nil, !cameraReady {
        Notice(tone: .warning, icon: "video.slash", title: t("live.cameraUnavailable"),
          message: camera == .starting ? t("live.cameraStarting") : t("live.cameraOff"))
      }
      if cameraReady {
        if let error {
          Notice(tone: busy ? .warning : .error, icon: "video.slash", title: busy ? t("live.busy") : t("live.unavailable"), message: t.error(error))
          SecondaryButton(title: t("common.retry")) {
            self.error = nil
            attempt += 1
          }
        } else {
          LiveVideo(active: visible && scenePhase == .active, attempt: attempt) { error = $0 }
          Copy(t("live.delay"))
        }
      }
    }
    .navigationTitle(t("navigation.live"))
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { visible = true }
    .onDisappear { visible = false }
    .task { await status.run() }
    .task { await session.live?.hold() }
  }
}
