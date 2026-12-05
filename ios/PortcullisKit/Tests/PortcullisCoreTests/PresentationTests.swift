import PortcullisAPI
import Foundation
import Testing

@testable import PortcullisCore

private let calendar: Calendar = {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: "Europe/Zurich")!
  return calendar
}()

private func at(_ day: Int, _ hour: Int) -> Millis {
  calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour))!.millis
}

private let now = at(5, 12)

private func detection(_ className: String, _ confidence: Double, track: String, prey: String? = nil) -> Detection {
  Detection(className: className, confidence: confidence, box: [0, 0, 1, 1], trackId: track, preyAssociation: prey)
}

private let cat = detection("cat", 0.9, track: "t1")
private let mouse = detection("mouse", 0.94, track: "t2", prey: "t1")

private func frame(_ capturedAt: Millis, _ detections: [Detection], available: Bool = true) -> DetectionFrame {
  DetectionFrame(
    id: "f\(capturedAt)", cursor: "c", capturedAt: capturedAt, width: 240, height: 180, available: available,
    modelVersion: "m", rotate180: false, videoOffsetSeconds: nil,
    transform: .init(crop: [0, 0, 1, 1], modelWidth: 416, modelHeight: 416, scaleX: 1, scaleY: 1, padLeft: 0, padTop: 0),
    detections: detections
  )
}

@Suite("Event presentation")
struct EventPresentationTests {
  @Test func buildsFilterQueriesPerTheContract() {
    let all = EventFilter.all.query(cursor: nil)
    #expect(all.limit == 20 && all.prey == nil && all.direction == nil && all.cursor == nil)
    #expect(EventFilter.prey.query(cursor: nil).prey == true)
    let leaving = EventFilter.leaving.query(cursor: "abc/=", limit: 5)
    #expect(leaving.direction == .leaving && leaving.cursor == "abc/=" && leaving.limit == 5)
    let stats = EventsPresentation.todayStatsQuery(now: at(5, 9), calendar: calendar)
    #expect(stats.from == at(5, 0))
    #expect(stats.to == at(6, 0))
    #expect(stats.buckets == 6)
  }

  @Test func toleratesUnknownDirections() throws {
    #expect(EventsPresentation.directionKey(.approaching) == "approaching")
    #expect(EventsPresentation.directionKey(.unknown) == "unknown")
    // A direction this build does not know is decoded as unknown instead of failing the list.
    let sanitized = DisplayValues.sanitize(
      try JSONSerialization.data(withJSONObject: [
        "items": [Fixtures.event("a", startedAt: 1, overrides: ["direction": "sideways"])],
        "pageInfo": ["startCursor": NSNull(), "endCursor": NSNull(), "hasNextPage": false],
      ]),
      path: "/events?limit=20"
    )
    let page = try JSONDecoder().decode(EventPage.self, from: sanitized)
    #expect(page.items.first?.direction == .unknown)
  }

  @Test func neverTreatsPendingAnalysisAsAFinding() throws {
    #expect(PreyFinding(try Fixtures.decodeEvent("a", startedAt: 1, overrides: ["preyDetected": NSNull(), "preyConfidence": 0.9])) == .pending)
    #expect(PreyFinding(try Fixtures.decodeEvent("a", startedAt: 1, overrides: ["preyDetected": false])) == .none)
    #expect(PreyFinding(try Fixtures.decodeEvent("a", startedAt: 1, overrides: ["preyDetected": true, "preyConfidence": 0.8])) == .confidence(0.8))
    #expect(PreyFinding(try Fixtures.decodeEvent("a", startedAt: 1, overrides: ["preyDetected": true])) == .detected)
  }

  @Test func mapsKnownGapReasonsAndDurations() throws {
    #expect(EventsPresentation.gapReasonKey("retention") == "retention")
    #expect(EventsPresentation.gapReasonKey("cosmic_rays") == nil)
    #expect(EventsPresentation.durationSeconds(try Fixtures.decodeEvent("a", startedAt: 1000, overrides: ["endedAt": 6000])) == 5)
    #expect(EventsPresentation.durationSeconds(try Fixtures.decodeEvent("a", startedAt: 1000, overrides: ["endedAt": NSNull()])) == nil)
  }

  @Test func groupsNewestFirstVisitsByLocalCalendarDay() throws {
    let events = try [("a", at(5, 9)), ("b", at(5, 7)), ("c", at(4, 21)), ("d", at(3, 23))].map { try Fixtures.decodeEvent($0.0, startedAt: $0.1) }
    let groups = EventsPresentation.groupByDay(events, now: now, calendar: calendar)
    #expect(groups.map { "\($0.day):\($0.items.map(\.id).joined())" } == ["0:ab", "1:c", "2:d"])
  }

  @Test func countsTodaysVisitsAndFlagsAPossiblyTruncatedCount() throws {
    let today = try [at(5, 9), at(5, 7)].map { try Fixtures.decodeEvent("x", startedAt: $0) }
    #expect(EventsPresentation.todayCount(today, hasMore: true, now: now, calendar: calendar) == (2, false))
    #expect(EventsPresentation.todayCount(today, hasMore: false, now: now, calendar: calendar) == (2, true))
    let more = today + [try Fixtures.decodeEvent("y", startedAt: at(4, 9))]
    #expect(EventsPresentation.todayCount(more, hasMore: true, now: now, calendar: calendar) == (2, true))
  }

  @Test func mapsTodaysStatsBucketsToSparklineTrends() {
    let bucket = { (visits: Int, prey: Int) in Components.Schemas.EventStatsBucket(startedAt: 0, visits: visits, prey: prey) }
    let stats = TodayStats(EventStats(from: 0, to: 6, visits: 3, prey: 1, buckets: [bucket(1, 0), bucket(0, 0), bucket(2, 1)]))
    #expect(stats == TodayStats(EventStats(from: 0, to: 6, visits: 3, prey: 1, buckets: [bucket(1, 0), bucket(0, 0), bucket(2, 1)])))
    #expect(stats.visitTrend == [1, 0, 2])
    #expect(stats.preyTrend == [0, 0, 1])
  }

  @Test func highlightsPreyAndTheCatCarryingIt() {
    let other = detection("cat", 0.99, track: "t3")
    #expect(EventsPresentation.preyHighlights([cat, mouse, other]) == [true, true, false])
    let primary = EventsPresentation.primaryDetection(frame(0, [other, cat, mouse]))
    #expect(primary?.detection == mouse)
    #expect(primary?.prey == true)
    #expect(EventsPresentation.primaryDetection(frame(0, [])) == nil)
  }

  @Test func classifiesFrames() {
    #expect(EventsPresentation.finding(frame(0, [])) == .none)
    #expect(EventsPresentation.finding(frame(0, [cat])) == .cat)
    #expect(EventsPresentation.finding(frame(0, [cat, mouse])) == .prey)
  }

  @Test func picksTheMostTellingFrame() {
    let frames = [
      frame(0, []),
      frame(500, [detection("cat", 0.99, track: "t1")]),
      frame(1000, [cat, mouse]),
      frame(1500, [cat, detection("mouse", 0.99, track: "t2", prey: "t1")], available: false),
    ]
    #expect(EventsPresentation.heroFrameIndex(frames) == 2)
    #expect(EventsPresentation.heroFrameIndex(Array(frames.prefix(2))) == 1)
    #expect(EventsPresentation.heroFrameIndex([frame(0, [], available: false)]) == nil)
    #expect(EventsPresentation.firstPreyAt(frames) == 1000)
    #expect(EventsPresentation.firstPreyAt(Array(frames.prefix(2))) == nil)
  }

  @Test func splitsTheClipIntoDetectionStretches() {
    let frames = [frame(1000, []), frame(2000, [cat]), frame(3000, [cat]), frame(4000, [cat, mouse])]
    let track = EventsPresentation.detectionTrack(frames, startedAt: 0, lengthMs: 10_000)
    #expect(track == [TrackSegment(start: 0.2, end: 0.4, finding: .cat), TrackSegment(start: 0.4, end: 0.6, finding: .prey)])
    #expect(EventsPresentation.detectionTrack(frames, startedAt: 0, lengthMs: 0).isEmpty)
  }

  @Test func keepsBoxesInsideTheImage() {
    #expect(EventsPresentation.clampedBox([0.25, 0.5, 0.5, 0.25]) == CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25))
    // Both edges are cut, so a box starting outside keeps only what is visible.
    #expect(EventsPresentation.clampedBox([-0.25, 0.5, 0.5, 1]) == CGRect(x: 0, y: 0.5, width: 0.25, height: 0.5))
    #expect(EventsPresentation.clampedBox([0.75, -1, 5, 5]) == CGRect(x: 0.75, y: 0, width: 0.25, height: 1))
  }

  @Test(arguments: [
    [], [0, 0, 1], [0, 0, 1, 1, 1], [1.5, 0, 0.5, 0.5], [0, 0, 0, 0.5], [0.5, 0.5, -0.2, 0.2],
    [Double.nan, 0, 1, 1], [0, 0, Double.infinity, 1],
  ])
  func dropsMalformedOrInvisibleBoxes(_ box: [Double]) {
    #expect(EventsPresentation.clampedBox(box) == nil)
  }

  @Test func drawsPreyBoxesOnTop() {
    let other = detection("cat", 0.99, track: "t3")
    let broken = Detection(className: "cat", confidence: 0.5, box: [2, 2, 1, 1], trackId: "t4", preyAssociation: nil)
    let boxes = EventsPresentation.displayBoxes([cat, broken, other, mouse])
    #expect(boxes.map(\.detection) == [other, cat, mouse])
    #expect(boxes.map(\.prey) == [false, true, true])
    #expect(boxes.allSatisfy { $0.rect == CGRect(x: 0, y: 0, width: 1, height: 1) })
    #expect(EventsPresentation.displayBoxes([]).isEmpty)
  }

  @Test func keepsBoxLabelsInsideTheImage() {
    let image = CGSize(width: 300, height: 200)
    let label = CGSize(width: 120, height: 18)
    let origin = { (x: Double, y: Double) in
      EventsPresentation.labelOrigin(box: CGRect(x: x, y: y, width: 40, height: 40), label: label, image: image)
    }
    #expect(origin(50, 60) == CGPoint(x: 50, y: 42))
    // No room above: inside the box. No room to the right: moved left.
    #expect(origin(260, 4) == CGPoint(x: 180, y: 4))
    #expect(origin(0, 195) == CGPoint(x: 0, y: 177))
    let wide = EventsPresentation.labelOrigin(box: CGRect(x: 20, y: 0, width: 10, height: 10), label: CGSize(width: 400, height: 18), image: image)
    #expect(wide == CGPoint(x: 0, y: 0))
  }

  @Test func labelsFramesWithTheirOffsetInTheVisit() {
    let en = Locale(identifier: "en_GB")
    #expect(EventsPresentation.frameOffset(frame(1_000, []), startedAt: 1_000, en) == "0:00.0")
    #expect(EventsPresentation.frameOffset(frame(4_000, []), startedAt: 1_000, en) == "0:03.0")
    #expect(EventsPresentation.frameOffset(frame(66_460, []), startedAt: 1_000, Locale(identifier: "de")) == "1:05,5")
    // A frame stamped before the visit began never counts backwards.
    #expect(EventsPresentation.frameOffset(frame(500, []), startedAt: 1_000, en) == "0:00.0")
  }

  @Test func dimsOnlyUnselectedFramesWithoutDetections() {
    #expect(EventsPresentation.isDimmed(frame(0, []), selected: false))
    #expect(!EventsPresentation.isDimmed(frame(0, []), selected: true))
    #expect(!EventsPresentation.isDimmed(frame(0, [cat]), selected: false))
  }

  @Test func readsFrameFactsWithoutDoubledPunctuation() {
    #expect(EventsPresentation.spokenList(["Prey on this frame", "Cat · 90% confidence"]) == "Prey on this frame, Cat · 90% confidence")
    #expect(EventsPresentation.spokenList(["No predictions on this frame.", "", "Frame image unavailable."])
      == "No predictions on this frame, Frame image unavailable")
  }

  @Test func namesKnownClasses() {
    #expect(EventsPresentation.detectionClassKey("cat_with_mouse") == "cat_with_mouse")
    #expect(EventsPresentation.detectionClassKey("dog") == nil)
  }
}

@Suite("Visit rows")
struct VisitRowTextTests {
  private let locale = Locale(identifier: "en_GB")

  private func row(_ overrides: [String: Any]) throws -> VisitRowText {
    VisitRowText(try Fixtures.decodeEvent("a", startedAt: 1, overrides: overrides), locale: locale)
  }

  @Test func titlesAPreyVisitAndAddsOnlyItsConfidence() throws {
    let text = try row(["preyDetected": true, "preyConfidence": 0.87])
    #expect(text.isPrey)
    #expect(text.title == LocalizedText("events.prey.detected"))
    #expect(text.finding == LocalizedText("events.prey.confidenceOnly", ["confidence": "87%"]))
  }

  @Test func saysNothingMoreAboutPreyWithoutAConfidence() throws {
    let text = try row(["preyDetected": true])
    #expect(text.title == LocalizedText("events.prey.detected"))
    #expect(text.finding == nil)
  }

  @Test(arguments: ["approaching", "leaving", "unknown"])
  func titlesOtherVisitsNeutrallyWhateverTheirDirection(_ direction: String) throws {
    let none = try row(["direction": direction, "preyDetected": false])
    #expect(!none.isPrey)
    #expect(none.title == LocalizedText("events.direction.unknown"))
    #expect(none.finding == LocalizedText("events.prey.none"))
    let pending = try row(["direction": direction, "preyDetected": NSNull(), "preyConfidence": 0.9])
    #expect(!pending.isPrey)
    #expect(pending.title == LocalizedText("events.direction.unknown"))
    #expect(pending.finding == LocalizedText("events.prey.pending"))
  }

  @Test func readsEveryFactOnceInOrder() {
    #expect(VisitRowText.spoken(title: "Cat visit", duration: "24 sec", finding: "No prey detected", time: "21:35")
      == "Cat visit, 24 sec, No prey detected, 21:35")
    #expect(VisitRowText.spoken(title: "Prey detected", duration: "24 sec", finding: nil, time: "21:35") == "Prey detected, 24 sec, 21:35")
  }

  @Test(arguments: ["en", "de"])
  func neverRepeatsTheTitleInTheFinding(_ language: String) throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../Portcullis/Resources/Localizable.xcstrings")
    let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    let strings = try #require(catalog?["strings"] as? [String: Any])
    func resolve(_ text: LocalizedText) throws -> String {
      let entry = strings[text.key] as? [String: Any]
      let localization = (entry?["localizations"] as? [String: Any])?[language] as? [String: Any]
      var value = try #require((localization?["stringUnit"] as? [String: Any])?["value"] as? String, "\(language) is missing \(text.key)")
      for (name, replacement) in text.values { value = value.replacingOccurrences(of: "{{\(name)}}", with: replacement) }
      return value
    }
    let cases: [[String: Any]] = [
      ["preyDetected": true, "preyConfidence": 0.87], ["preyDetected": true], ["preyDetected": false], ["preyDetected": NSNull()],
    ]
    for overrides in cases {
      let text = try row(overrides)
      let title = try resolve(text.title)
      guard let finding = try text.finding.map(resolve) else { continue }
      #expect(!finding.localizedCaseInsensitiveContains(title))
      #expect(!finding.contains("{{"))
      if overrides["preyConfidence"] != nil { #expect(finding.contains("87%")) }
    }
  }
}

@Suite("Protection presentation")
struct ProtectionPresentationTests {
  @Test func neverPresentsAFaultAsFreeToComeHome() throws {
    let presentation = ProtectionPresentation(try Fixtures.decodeStatus(["physicalState": "fault"]))
    #expect(presentation.title == "fault")
    #expect(!presentation.isProtected)
  }

  @Test func makesTheLoggingActuatorExplicitlyNonPhysical() throws {
    let presentation = ProtectionPresentation(try Fixtures.decodeStatus(["actuatorMode": "logging", "physicalState": "locked"]))
    #expect(presentation.title == "lockedSimulated")
    #expect(!presentation.isProtected)
  }

  @Test func showsAutomaticProtectionOnlyWhenSafetyInputsAreReady() throws {
    #expect(ProtectionPresentation(try Fixtures.decodeStatus()).isProtected)
    #expect(!ProtectionPresentation(try Fixtures.decodeStatus(["camera": "offline"])).isProtected)
  }

  @Test func parsesTheHailoStatusFixture() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../api/fixtures/status/hailo.json")
    let data = DisplayValues.sanitize(try Data(contentsOf: url), path: "/status")
    let status = try JSONDecoder().decode(Status.self, from: data)
    #expect(status.hailo == .online)
    #expect(status.inference?.backend == .hailo)
    #expect(status.timing?.fingerprint == "abc123")
  }

  @Test func fallsBackToUnknownForDisplayOnlyValuesThisBuildDoesNotKnow() throws {
    var raw = Fixtures.status(["hailo": "overheated", "recordingStatus": "archiving"])
    raw["storage"] = ["freeBytes": 1, "mediaBytes": 0, "pressure": "extreme"]
    raw["inference"] = ["backend": "npu", "fresh": true, "framesPerSecond": 1, "droppedFrames": 0]
    let data = DisplayValues.sanitize(try JSONSerialization.data(withJSONObject: raw), path: "/status")
    let status = try JSONDecoder().decode(Status.self, from: data)
    #expect(status.hailo == .unknown)
    #expect(status.recordingStatus == .unknown)
    #expect(status.inference?.backend == nil)
    #expect(status.storage.pressure == .unknown)
  }

  @Test func stillRejectsUnknownValuesThatDriveControlLogic() throws {
    let data = DisplayValues.sanitize(try JSONSerialization.data(withJSONObject: Fixtures.status(["automationMode": "turbo"])), path: "/status")
    #expect(throws: (any Error).self) { try JSONDecoder().decode(Status.self, from: data) }
  }
}

@Suite("Error descriptions")
struct ErrorDescriptionTests {
  @Test func prefersAStableCodeOverTheStatus() {
    #expect(ErrorDescription.describe(ApiError(status: 409, code: "USERNAME_TAKEN")).key == "errors.codeUsernameTaken")
    #expect(ErrorDescription.describe(ApiError(status: 409)).key == "errors.conflict")
  }

  @Test func mapsTheControlAndAccountCodesTheServerSends() {
    #expect(ErrorDescription.describe(ApiError(status: 409, code: "LAST_USER")).key == "errors.lastUser")
    #expect(ErrorDescription.describe(ApiError(status: 409, code: "REVISION_CONFLICT")).key == "errors.conflict")
    #expect(ErrorDescription.describe(ApiError(status: 409, code: "IDEMPOTENCY_CONFLICT")).key == "errors.conflict")
    #expect(ErrorDescription.describe(ApiError(status: 410, code: "KEY_EXPIRED")).key == "errors.expired")
    #expect(ErrorDescription.describe(ApiError(status: 503, code: "CONTROL_UNAVAILABLE")).key == "errors.codeControlUnavailable")
  }

  @Test func mapsStatusCodesAndUnknownServerErrors() {
    #expect(ErrorDescription.describe(ApiError(status: 401)).key == "errors.sessionExpired")
    #expect(ErrorDescription.describe(ApiError(status: 410)).key == "errors.expired")
    #expect(ErrorDescription.describe(ApiError(status: 502)).key == "errors.unavailable")
    #expect(ErrorDescription.describe(ApiError(status: 418)) == LocalizedText("errors.requestFailed", ["status": "418"]))
  }

  @Test func neverShowsRawMessagesOfUnknownErrors() {
    struct Secret: Error {}
    #expect(ErrorDescription.describe(Secret()).key == "errors.generic")
    #expect(ErrorDescription.describe(URLError(.notConnectedToInternet)).key == "errors.network")
    #expect(ErrorDescription.describe(URLError(.timedOut)).key == "errors.timeout")
  }

  @Test func explainsInvalidServerResponses() {
    #expect(ErrorDescription.describe(UnexpectedResponse()).key == "errors.unexpectedResponse")
  }

  @Test func readsOnlyTheStableCodeFromAnErrorBody() {
    let error = ApiError.from(status: 409, body: Data(#"{"detail":"secret stack","code":"LAST_USER","retryable":true}"#.utf8))
    #expect(error == ApiError(status: 409, code: "LAST_USER", retryable: true))
    #expect(ApiError.from(status: 400, body: Data(#"{"code":"not a code"}"#.utf8)).code == nil)
    #expect(ApiError.from(status: 500, body: Data("<html>".utf8)).code == nil)
  }
}

@Suite("Users")
struct CreateOutcomeTests {
  let user = try! JSONDecoder().decode(User.self, from: Data(#"{"id":"u1","username":"Sam","mustChangePassword":true}"#.utf8))

  @Test func reportsATakenUsernameOn409() {
    #expect(CreateOutcome(error: ApiError(status: 409, code: "USERNAME_TAKEN"), usersAfter: nil, username: "sam") == .taken)
    #expect(CreateOutcome(error: ApiError(status: 409), usersAfter: nil, username: "sam") == .taken)
  }

  @Test func doesNotCallOther409sATakenUsername() {
    #expect(CreateOutcome(error: ApiError(status: 409, code: "USER_LIMIT_REACHED"), usersAfter: nil, username: "sam") == .failed)
  }

  @Test func detectsAnAccountCreatedWhoseResponseWasLost() {
    #expect(CreateOutcome(error: URLError(.timedOut), usersAfter: [user], username: " sam ") == .lost(user))
  }

  @Test func allowsCreatingAgainWhenTheAccountDoesNotExist() {
    #expect(CreateOutcome(error: URLError(.timedOut), usersAfter: [], username: "sam") == .retry)
  }

  @Test func doesNotGuessWhenTheListIsUnavailable() {
    #expect(CreateOutcome(error: URLError(.timedOut), usersAfter: nil, username: "sam") == .unknown)
  }

  @Test func neverOffersAnOlderOrSignedInAccountAsTheLostOne() throws {
    #expect(CreateOutcome(error: URLError(.timedOut), usersAfter: [user], username: "sam", knownBefore: ["u1"]) == .taken)
    let active = try JSONDecoder().decode(User.self, from: Data(#"{"id":"u2","username":"Sam","mustChangePassword":false}"#.utf8))
    #expect(CreateOutcome(error: URLError(.timedOut), usersAfter: [active], username: "sam") == .taken)
  }

  @Test func treatsAFailureBeforeSendingAsDefinite() {
    #expect(CreateOutcome(error: LocalizedFailure(.noServer), usersAfter: nil, username: "sam") == .failed)
  }

  @Test func limitsUsernamesTo128CodePoints() {
    #expect(Username.limited(String(repeating: "a", count: 130)).count == 128)
    #expect(Username.limited(String(repeating: "e\u{301}", count: 70)).unicodeScalars.count == 128)
    #expect(Username.limited("sam") == "sam")
    #expect(Username.key(" ＳＡＭ ") == "sam")
  }
}

@Suite("Notifications")
struct NotificationTests {
  @Test func sendsTheNativeTokenAsLowercaseHex() {
    let body = NotificationRegistration.registration(token: Data([0xAB, 0x01, 0xff]), environment: "sandbox", bundleId: "com.example")
    #expect(body?.token == "ab01ff")
    #expect(body?.environment == .sandbox)
  }

  @Test func rejectsMissingTokensOrUnknownEnvironments() {
    #expect(NotificationRegistration.registration(token: Data(), environment: "sandbox", bundleId: "b") == nil)
    #expect(NotificationRegistration.registration(token: Data([1]), environment: "staging", bundleId: "b") == nil)
  }

  @Test func opensPreyEventsAndStorageStatusOnly() {
    #expect(NotificationTarget(userInfo: ["eventId": "01951c4c-0000-7000"]) == .event("01951c4c-0000-7000"))
    #expect(NotificationTarget(userInfo: ["type": "storage_cleanup"]) == .storage)
    #expect(NotificationTarget(userInfo: ["eventId": "../../etc"]) == nil)
    #expect(NotificationTarget(userInfo: ["type": "other"]) == nil)
  }
}
