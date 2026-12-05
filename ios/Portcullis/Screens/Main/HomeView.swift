import PortcullisAPI
import PortcullisCore
import SwiftUI

/// Home: protection summary (never treats detection or a logging actuator as a physical block),
/// today's counts and the latest visits.
struct HomeView: View {
  @Environment(AppModel.self) private var app
  let openVisits: () -> Void
  var body: some View { HomeContent(session: app.session, openVisits: openVisits) }
}

private struct HomeContent: View {
  @Environment(\.l10n) private var t
  let session: SessionModel
  let openVisits: () -> Void
  @State private var status: Query<Status>
  @State private var latest: Query<EventPage>
  @State private var today: Query<TodayStats>
  @State private var control: ControlCommand?
  @State private var choosingDuration = false
  @State private var dayStart = Format.startOfDay(Date().millis)

  /// Visits shown on Home; the full list lives on the Visits tab.
  static let latestCount = 2

  init(session: SessionModel, openVisits: @escaping () -> Void) {
    self.session = session
    self.openVisits = openVisits
    _status = State(initialValue: session.statusQuery())
    _latest = State(initialValue: session.query(QueryKey("events", "latest"), refetchInterval: { _ in .seconds(30) }) { api in
      try await api.call { try await $0.listEvents(query: EventFilter.all.query(cursor: nil, limit: Self.latestCount)).ok.body.json }
    })
    _today = State(initialValue: Self.todayQuery(session, dayStart: Format.startOfDay(Date().millis)))
    _control = State(initialValue: session.api.map { ControlCommand(api: $0, queries: session.queries) })
  }

  /// Keyed by the day so the counts reset at midnight. Lives under `events`, which the live
  /// socket invalidates whenever a visit starts or ends, so it polls only without the socket.
  static func todayQuery(_ session: SessionModel, dayStart: Millis) -> Query<TodayStats> {
    session.query(QueryKey("events", "stats", String(dayStart)),
      refetchInterval: { [weak live = session.live] _ in live?.isLive == true ? nil : .seconds(30) }) { api in
      TodayStats(try await api.call { try await $0.getEventStats(query: EventsPresentation.todayStatsQuery(now: dayStart)).ok.body.json })
    }
  }

  var body: some View {
    let data = status.data
    ScreenScroll(refresh: refresh) {
      VStack(alignment: .leading, spacing: 2) {
        Text(Format.longDay(Date().millis, t.locale).uppercased()).font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
        Wordmark()
      }
      if status.isPending {
        // Matches the protection card's size so the sections below do not jump.
        Skeleton(height: 224)
      }
      if let error = status.error, data == nil {
        ErrorState(error: error, title: t("home.statusError"), retrying: status.isFetching) { await status.refetch() }
      }
      if let data {
        protection(data)
        if let controlError = control?.error ?? control?.commandFailure {
          Notice(tone: .error, title: t("home.controlError"), message: t.error(controlError))
        }
        if status.error != nil {
          Notice(tone: .warning, title: t("home.statusError"), message: t("errors.network"))
        }
      }
      stats
      SectionHeader(title: t("home.latestVisits")) {
        Button(t("home.viewAll"), action: openVisits)
      }
      latestVisits
    }
    .navigationTitle(t("tabs.home"))
    .toolbar(.hidden, for: .navigationBar)
    .task { await status.run() }
    .task { await latest.run() }
    .task(id: dayStart) { await today.run() }
    .task { await session.live?.hold() }
    // The day rolls over at midnight; re-key the counts.
    .task {
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(60))
        let start = Format.startOfDay(Date().millis)
        if start != dayStart {
          dayStart = start
          today = Self.todayQuery(session, dayStart: start)
        }
      }
    }
  }

  private func refresh() async {
    async let a: Void = status.refetch()
    async let b: Void = latest.refetch()
    async let c: Void = today.refetch()
    _ = await (a, b, c)
  }

  @ViewBuilder
  private func protection(_ data: Status) -> some View {
    let presentation = ProtectionPresentation(data)
    let live = session.live?.isLive == true
    // Offer the opposite of what the flap is (or is moving to); the duration is always asked.
    let locked = data.physicalState == .locked || data.physicalState == .locking || data.manualOverride == .forceLock
    let separator = t("common.listSeparator")
    let subtitle = [
      t("home.flap", ["state": t("status.physical.\(data.physicalState.rawValue)")]),
      data.manualOverride != nil && data.manualOverride != ._empty_ ? data.overrideExpiresAt.map { t("home.until", ["time": Format.time($0, t.locale)]) } : nil,
    ].compactMap { $0 }.joined(separator: separator)
    ProtectionCard(
      isProtected: presentation.isProtected,
      eyebrow: t("status.eyebrow.\(presentation.eyebrow)"),
      title: t("status.title.\(presentation.title)"),
      subtitle: subtitle,
      indicator: (live ? t("common.live") : t("home.refreshing"), live)
    ) {
      Button {
        choosingDuration = true
      } label: {
        Group {
          if control?.busy == true {
            ProgressView().tint(.onAccent)
          } else {
            Label(locked ? t("home.unlockNow") : t("home.lockNow"), systemImage: locked ? "lock.open" : "lock")
          }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .foregroundStyle(Color.protection)
        .background(Color.protectionCopy, in: Capsule())
      }
      .buttonStyle(.plain)
      .disabled(control?.busy == true || (!locked && data.emergencyStopLatched))
      .durationChoices(isPresented: $choosingDuration) { duration in
        Task { await control?.submit(locked ? .unlock : .lock, .duration(duration), status: data) }
      }
      NavigationLink(value: MainRoute.control) {
        Image(systemName: "lock.shield").font(.body.weight(.semibold)).foregroundStyle(Color.protectionCopy)
          .frame(width: 48, height: 48).background(Color.protectionGlass, in: Circle())
      }
      .accessibilityLabel(t("home.controlTitle"))
      NavigationLink(value: MainRoute.live) {
        Image(systemName: "video").font(.body.weight(.semibold)).foregroundStyle(Color.protectionCopy)
          .frame(width: 48, height: 48).background(Color.protectionGlass, in: Circle())
      }
      .accessibilityLabel(t("home.liveView"))
    }
  }

  @ViewBuilder
  private var stats: some View {
    if today.isPending {
      HStack(spacing: 12) {
        Skeleton(height: 130)
        Skeleton(height: 130)
      }
    } else {
      let stats = today.data
      let count = { (value: Int) in stats != nil ? Format.number(value, t.locale) : "–" }
      HStack(spacing: 12) {
        StatCard(icon: "pawprint", value: count(stats?.visits ?? 0), label: t("home.visitsToday"), trend: stats?.visitTrend)
        StatCard(icon: "hare", tone: .warning, value: count(stats?.prey ?? 0), label: t("home.preyToday"), trend: stats?.preyTrend)
      }
    }
  }

  @ViewBuilder
  private var latestVisits: some View {
    let items = latest.data?.items ?? []
    if latest.isPending { LoadingState() }
    if let error = latest.error, latest.data == nil {
      ErrorState(error: error, retrying: latest.isFetching) { await latest.refetch() }
    }
    if !items.isEmpty {
      GroupCard { ForEach(items) { EventRow(event: $0) } }
    } else if latest.data != nil {
      EmptyState(icon: "cat", title: t("home.noVisits"), message: t("home.noVisitsBody"))
    }
  }
}

/// Manual flap control: automatic locking, lock/unlock overrides, prey-block reset and the
/// emergency stop. Every action reflects server-confirmed state; nothing is assumed locally.
struct ControlView: View {
  @Environment(AppModel.self) private var app
  var body: some View { ControlContent(session: app.session) }
}

private struct ControlContent: View {
  @Environment(\.l10n) private var t
  let session: SessionModel
  @State private var status: Query<Status>
  @State private var control: ControlCommand?
  @State private var stop: Mutation<Void, Void>
  @State private var choosing: ControlOperation?
  @State private var confirm: Confirmation?

  enum Confirmation: Identifiable {
    case clearPrey, reset, stop
    var id: Self { self }
  }

  init(session: SessionModel) {
    self.session = session
    _status = State(initialValue: session.statusQuery())
    _control = State(initialValue: session.api.map { ControlCommand(api: $0, queries: session.queries) })
    let queries = session.queries
    // Emergency stop bypasses ordinary admission: no body, no retry key, always safe to repeat.
    _stop = State(initialValue: Mutation { _ in
      defer { queries.invalidate(QueryKey("status")) }
      let api = try session.requireAPI()
      _ = try await api.call { try await $0.emergencyStop(headers: .init(xPortcullisClient: clientHeader)).accepted }
    })
  }

  var body: some View {
    Group {
      if status.isPending {
        ScreenScroll { LoadingState() }
      } else if let data = status.data, let control {
        content(data, control)
      } else {
        ScreenScroll {
          ErrorState(error: status.error, title: t("control.unavailable"), retrying: status.isFetching) { await status.refetch() }
        }
      }
    }
    .navigationTitle(t("navigation.control"))
    .navigationBarTitleDisplayMode(.inline)
    .task { await status.run() }
    .task { await session.live?.hold() }
  }

  @ViewBuilder
  private func content(_ data: Status, _ control: ControlCommand) -> some View {
    let presentation = ProtectionPresentation(data)
    let busy = control.busy
    let submit = { (operation: ControlOperation, options: ControlOptions) -> Void in
      _ = Task { await control.submit(operation, options, status: data) }
    }
    ScreenScroll(refresh: { await status.refetch() }) {
      ProtectionCard(
        isProtected: presentation.isProtected,
        eyebrow: t("status.eyebrow.\(presentation.eyebrow)"),
        title: t("status.title.\(presentation.title)"),
        // The eyebrow already says "logging actuator"; explain what that means here.
        subtitle: data.actuatorMode == .logging ? t("control.simulated") : t("control.body")
      )
      feedback(control)

      SectionHeader(t("control.automationSection"))
      Card {
        SettingRow(
          label: t("control.automationTitle"), isOn: data.automationMode == .automatic,
          busy: busy && control.intent?.operation == .setAutomation, disabled: busy || data.emergencyStopLatched
        ) { submit(.setAutomation, .enabled($0)) }
        Copy(data.automationMode == .automatic ? t("control.automationOn") : t("control.automationOff"))
      }

      SectionHeader(t("control.manualTitle"))
      Card {
        manualSummary(data)
        HStack(spacing: Space.m) {
          SecondaryButton(title: t("control.lock"), disabled: busy || data.emergencyStopLatched) { choosing = .lock }
          SecondaryButton(title: t("control.unlock"), disabled: busy) { choosing = .unlock }
        }
        if data.manualOverride != nil && data.manualOverride != ._empty_ {
          Button(t("control.clearOverride")) { submit(.clearOverride, .none) }.disabled(busy).frame(maxWidth: .infinity)
        }
      }
      .durationChoices(isPresented: Binding(get: { choosing != nil }, set: { if !$0 { choosing = nil } })) { duration in
        if let operation = choosing { submit(operation, .duration(duration)) }
      }

      SectionHeader(t("control.preyTitle"))
      Card {
        Copy(data.preyBlock != nil ? t("control.preyActive") : data.resetSuppressionActive == true ? t("control.preySuppressed") : t("control.preyNone"))
        if data.preyBlock != nil {
          SecondaryButton(title: t("control.clearPrey"), disabled: busy) { confirm = .clearPrey }
        }
      }

      SectionHeader(t("control.stopTitle"))
      Card {
        if data.emergencyStopLatched {
          Notice(tone: .error, icon: "xmark.octagon", title: t("control.stopTitle"), message: t("control.stopActive"))
          SecondaryButton(title: t("control.reset"), disabled: busy) { confirm = .reset }
        } else {
          Copy(t("control.stopBody"))
          SecondaryButton(title: t("control.stop"), loading: stop.isPending, role: .destructive) { confirm = .stop }
            .tint(.danger)
          ErrorMessage(error: stop.error)
        }
      }
    }
    .alert(item: $confirm) { which in
      switch which {
      case .clearPrey:
        Alert(
          title: Text(t("control.clearPreyConfirmTitle")), message: Text(t("control.clearPreyConfirmBody")),
          primaryButton: .destructive(Text(t("control.clearPrey"))) { submit(.resetPreyBlock, .none) },
          secondaryButton: .cancel(Text(t("common.cancel"))))
      case .reset:
        Alert(
          title: Text(t("control.resetConfirmTitle")), message: Text(t("control.resetConfirmBody")),
          primaryButton: .destructive(Text(t("control.reset"))) { submit(.resetEmergencyStop, .none) },
          secondaryButton: .cancel(Text(t("common.cancel"))))
      case .stop:
        Alert(
          title: Text(t("control.stopConfirmTitle")), message: Text(t("control.stopConfirmBody")),
          primaryButton: .destructive(Text(t("control.stop"))) { Task { await stop.run() } },
          secondaryButton: .cancel(Text(t("common.cancel"))))
      }
    }
  }

  @ViewBuilder
  private func manualSummary(_ status: Status) -> some View {
    if let override = status.manualOverride, override != ._empty_ {
      let kind = override == .forceLock ? t("control.manualLock") : t("control.manualUnlock")
      let until = status.overrideExpiresAt.map {
        t("control.manualUntil", ["time": Format.moment($0, t.locale, now: Date().millis)]) } ?? t("control.manualIndefinite")
      Copy("\(kind) \(until)")
      if status.overrideEstablished == false { Copy(t("control.manualPending")) }
    } else {
      Copy(t("control.manualNone"))
    }
  }

  @ViewBuilder
  private func feedback(_ control: ControlCommand) -> some View {
    if control.command != nil || control.error != nil || control.pending {
      Card {
        Copy(t("control.commandTitle"))
        if control.pending, let intent = control.intent {
          StatusPill(tone: .accent,
            label: "\(t("control.operation.\(intent.operation.rawValue)"))\(t("common.listSeparator"))"
              + "\(t("control.commandStatus.PENDING"))")
        } else if let command = control.command {
          let tone: Tone = switch Commands.tone(command.status) {
          case .success: .success
          case .error: .error
          case .progress: .accent
          }
          StatusPill(tone: tone,
            label: "\(t("control.operation.\(command.operation.rawValue)"))\(t("common.listSeparator"))"
              + "\(t("control.commandStatus.\(command.status.rawValue)"))")
        }
        ErrorMessage(error: control.error ?? control.commandFailure)
        if control.canRetry {
          Copy(t("control.retryHint"))
          SecondaryButton(title: t("common.retry")) { Task { await control.retry() } }
        }
      }
    }
  }
}
