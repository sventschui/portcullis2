import Foundation
import PortcullisAPI

public enum EventFilter: String, CaseIterable, Sendable {
  case all, prey, approaching, leaving

  /// Filters offered in the visits list; direction filters remain available to the query.
  public static let offered: [EventFilter] = [.all, .prey]

  /// `GET /events` query; cursors are bound to the filters, so both are sent.
  public func query(cursor: String?, limit: Int = 20) -> Operations.ListEvents.Input.Query {
    var query = Operations.ListEvents.Input.Query(cursor: cursor, limit: limit)
    switch self {
    case .prey: query.prey = true
    case .approaching: query.direction = .approaching
    case .leaving: query.direction = .leaving
    case .all: break
    }
    return query
  }
}

public enum PreyFinding: Equatable, Sendable {
  case pending, none, detected
  case confidence(Double)

  /// `nil` analysis is still pending; detection never implies a physical block.
  public init(_ event: EventSummary) {
    guard let detected = event.preyDetected else {
      self = .pending
      return
    }
    guard detected else {
      self = .none
      return
    }
    self = event.preyConfidence.map(PreyFinding.confidence) ?? .detected
  }

  /// Key under `events.prey`.
  public var key: String {
    switch self {
    case .pending: return "pending"
    case .none: return "none"
    case .detected: return "detected"
    case .confidence: return "confidence"
    }
  }
}

/// What a visit says in a list. The direction is left out, and the title of a prey visit already
/// says that prey was detected, so its finding only adds the confidence, if there is one.
public struct VisitRowText: Equatable, Sendable {
  public let isPrey: Bool
  public let title: LocalizedText
  /// The prey finding beside the title, or nil when the title says it all.
  public let finding: LocalizedText?

  /// `locale` formats the confidence.
  public init(_ event: EventSummary, locale: Locale) {
    let prey = PreyFinding(event)
    isPrey = event.preyDetected == true
    title = LocalizedText(isPrey ? "events.prey.detected" : "events.direction.unknown")
    switch prey {
    case .detected: finding = nil
    case .confidence(let value): finding = LocalizedText("events.prey.confidenceOnly", ["confidence": Format.percent(value, locale)])
    case .pending, .none: finding = LocalizedText("events.prey.\(prey.key)")
    }
  }

  /// The row as read aloud: every fact once, in reading order, without the visual separator.
  public static func spoken(title: String, duration: String, finding: String?, time: String) -> String {
    [title, duration, finding, time].compactMap { $0 }.joined(separator: ", ")
  }
}

public enum FrameFinding: Equatable, Sendable {
  case prey, cat, none
}

/// A stretch of the clip as fractions of its length.
public struct TrackSegment: Equatable, Sendable {
  public var start: Double
  public var end: Double
  public let finding: FrameFinding

  public init(start: Double, end: Double, finding: FrameFinding) {
    self.start = start
    self.end = end
    self.finding = finding
  }
}

public struct DayGroup<T>: Identifiable {
  public let day: Int
  public var items: [T]
  public var id: String { "\(day)" }
}

/// A detection ready to draw: its box, normalized and inside the image, and whether it shows prey.
public struct DisplayBox: Equatable, Sendable {
  public let detection: Detection
  public let rect: CGRect
  public let prey: Bool
}

public struct TodayStats: Equatable, Sendable {
  public let visits: Int
  public let prey: Int
  /// Visits and prey visits per four-hour slot of today, oldest first.
  public let visitTrend: [Int]
  public let preyTrend: [Int]

  public init(_ stats: EventStats) {
    visits = stats.visits
    prey = stats.prey
    visitTrend = stats.buckets.map(\.visits)
    preyTrend = stats.buckets.map(\.prey)
  }
}

public enum EventsPresentation {
  /// Key under `events.direction`.
  public static func directionKey(_ direction: Components.Schemas.Direction) -> String {
    direction == .approaching || direction == .leaving ? direction.rawValue : "unknown"
  }

  static let gapReasons: Set<String> = ["storage_pressure", "persistence_failure", "retention", "missing_keyframe"]

  /// Key under `event.gapReason`, or nil to show the raw reason.
  public static func gapReasonKey(_ reason: String) -> String? { gapReasons.contains(reason) ? reason : nil }

  /// Duration in seconds, or nil while the event is still open.
  public static func durationSeconds(_ event: EventSummary) -> Double? {
    event.endedAt.map { max(0, Double($0 - event.startedAt) / 1000) }
  }

  /// Splits newest-first events into consecutive local calendar days; `day` is the number of days
  /// before `now` (0 = today). Order within and across groups is preserved.
  public static func groupByDay(_ events: [EventSummary], now: Millis, calendar: Calendar = .current) -> [DayGroup<EventSummary>] {
    var groups: [DayGroup<EventSummary>] = []
    for event in events {
      let day = Format.calendarDaysAgo(event.startedAt, now: now, calendar: calendar)
      if groups.last?.day == day {
        groups[groups.count - 1].items.append(event)
      } else {
        groups.append(DayGroup(day: day, items: [event]))
      }
    }
    return groups
  }

  /// Visits today among newest-first `events`. `complete` is false while every loaded event is
  /// from today and more pages exist, so the true count may be higher.
  public static func todayCount(_ events: [EventSummary], hasMore: Bool, now: Millis, calendar: Calendar = .current)
    -> (count: Int, complete: Bool)
  {
    let count = events.filter { Format.calendarDaysAgo($0.startedAt, now: now, calendar: calendar) == 0 }.count
    return (count, !hasMore || count < events.count)
  }

  /// Number of bars in the home stat sparklines: one per four hours of the day.
  public static let trendBuckets = 6

  /// `GET /events/stats` for the local day containing `now`. The next midnight is found from noon
  /// so DST days still fit.
  public static func todayStatsQuery(now: Millis, calendar: Calendar = .current) -> Operations.GetEventStats.Input.Query {
    let from = Format.startOfDay(now, calendar: calendar)
    let to = Format.startOfDay(from + 36 * 3_600_000, calendar: calendar)
    return .init(from: from, to: to, buckets: trendBuckets)
  }

  static let detectionClasses: Set<String> = [
    "cat_with_mouse", "cat_with_worm", "cat_without_prey", "catface_with_mouse", "catface_with_worm",
  ]

  /// Key under `event.className`, or nil for classes this app does not know.
  public static func detectionClassKey(_ className: String) -> String? {
    detectionClasses.contains(className) ? className : nil
  }

  /// Per detection, whether it belongs to a prey finding: the prey itself (it names the cat track
  /// it was associated with) or the cat carrying it.
  public static func preyHighlights(_ detections: [Detection]) -> [Bool] {
    let carriers = Set(detections.compactMap(\.preyAssociation))
    return detections.map { $0.preyAssociation != nil || ($0.trackId.map(carriers.contains) ?? false) }
  }

  public static func finding(_ frame: DetectionFrame) -> FrameFinding {
    if frame.detections.isEmpty { return .none }
    return frame.detections.contains { $0.preyAssociation != nil } ? .prey : .cat
  }

  /// The detection that best describes a frame: the most confident prey-related one, else any.
  public static func primaryDetection(_ frame: DetectionFrame) -> (detection: Detection, prey: Bool)? {
    let highlights = preyHighlights(frame.detections)
    var best: (detection: Detection, prey: Bool)?
    for (index, detection) in frame.detections.enumerated() {
      let prey = highlights[index]
      if let current = best {
        if (prey && !current.prey) || (prey == current.prey && detection.confidence > current.detection.confidence) {
          best = (detection, prey)
        }
      } else {
        best = (detection, prey)
      }
    }
    return best
  }

  /// Index of the frame that summarizes a visit: the most confident prey frame, else the most
  /// confident detection, else the first frame with an image. nil without a usable frame.
  public static func heroFrameIndex(_ frames: [DetectionFrame]) -> Int? {
    var best: (index: Int, prey: Bool, confidence: Double)?
    for (index, frame) in frames.enumerated() where frame.available {
      let primary = primaryDetection(frame)
      let prey = primary?.prey ?? false
      let confidence = primary?.detection.confidence ?? -1
      if let current = best {
        if (prey && !current.prey) || (prey == current.prey && confidence > current.confidence) {
          best = (index, prey, confidence)
        }
      } else {
        best = (index, prey, confidence)
      }
    }
    return best?.index
  }

  /// A box ([x, y, width, height], normalized) cut to the image; nil when it is malformed or
  /// nothing of it lies inside.
  public static func clampedBox(_ box: [Double]) -> CGRect? {
    guard box.count == 4, box.allSatisfy(\.isFinite) else { return nil }
    let unit = { (value: Double) in min(1, max(0, value)) }
    let (left, top) = (unit(box[0]), unit(box[1]))
    let (right, bottom) = (unit(box[0] + box[2]), unit(box[1] + box[3]))
    guard right > left, bottom > top else { return nil }
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }

  /// The boxes of a frame, cut to the image. Prey comes last, so that it is drawn on top.
  public static func displayBoxes(_ detections: [Detection]) -> [DisplayBox] {
    let boxes = zip(detections, preyHighlights(detections)).compactMap { detection, prey in
      clampedBox(detection.box).map { DisplayBox(detection: detection, rect: $0, prey: prey) }
    }
    return boxes.filter { !$0.prey } + boxes.filter(\.prey)
  }

  /// Top left corner of a box's label, all in the image's points: above the box, or just inside
  /// its top edge where there is no room above, and never past the image's edges.
  public static func labelOrigin(box: CGRect, label: CGSize, image: CGSize) -> CGPoint {
    let above = box.minY - label.height
    return CGPoint(
      x: max(0, min(box.minX, image.width - label.width)),
      y: max(0, min(above >= 0 ? above : box.minY, image.height - label.height)))
  }

  /// A frame's position from the start of the visit, such as "0:03.0".
  public static func frameOffset(_ frame: DetectionFrame, startedAt: Millis, _ locale: Locale) -> String {
    Format.clipOffset(Double(frame.capturedAt - startedAt) / 1000, locale)
  }

  /// Frames without detections recede in the filmstrip; the selected one never does.
  public static func isDimmed(_ frame: DetectionFrame, selected: Bool) -> Bool {
    !selected && frame.detections.isEmpty
  }

  /// Facts as read aloud, one after another: a sentence's full stop does not run into the comma.
  public static func spokenList(_ facts: [String]) -> String {
    facts.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
  }

  /// Capture time of the first frame showing prey, or nil if no loaded frame does.
  public static func firstPreyAt(_ frames: [DetectionFrame]) -> Millis? {
    frames.first { finding($0) == .prey }?.capturedAt
  }

  /// Seconds into the recording at which prey first shows, for the scrubber marker.
  public static func preyOffsetSeconds(_ event: EventSummary, _ frames: [DetectionFrame]) -> Double? {
    guard let frame = frames.first(where: { finding($0) == .prey }) else { return nil }
    return frame.videoOffsetSeconds ?? Double(frame.capturedAt - event.startedAt) / 1000
  }

  /// A frame stands for the clip until the next frame, but never for longer than this.
  static let maxFrameSpan: Millis = 2000

  /// Splits a clip of `lengthMs` starting at `startedAt` into detection stretches, one per run of
  /// frames (oldest first) with the same finding. Stretches without detections are left out.
  public static func detectionTrack(_ frames: [DetectionFrame], startedAt: Millis, lengthMs: Millis) -> [TrackSegment] {
    guard lengthMs > 0 else { return [] }
    let fraction = { (ms: Millis) in min(1, max(0, Double(ms - startedAt) / Double(lengthMs))) }
    var segments: [TrackSegment] = []
    for (index, frame) in frames.enumerated() {
      let finding = finding(frame)
      guard finding != .none else { continue }
      let next = index + 1 < frames.count ? frames[index + 1].capturedAt : startedAt + lengthMs
      let start = fraction(frame.capturedAt)
      let end = fraction(min(next, frame.capturedAt + maxFrameSpan))
      if let last = segments.last, last.finding == finding, last.end >= start {
        segments[segments.count - 1].end = max(last.end, end)
      } else if end > start {
        segments.append(TrackSegment(start: start, end: end, finding: finding))
      }
    }
    return segments
  }

  /// Length of the recorded clip: the visit's duration, or up to its newest frame while open.
  public static func clipLengthMs(_ event: EventSummary, _ frames: [DetectionFrame]) -> Millis {
    let end = event.endedAt ?? frames.last?.capturedAt ?? event.startedAt
    return max(0, end - event.startedAt)
  }
}
