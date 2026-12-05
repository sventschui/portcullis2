import AVFoundation
import Clocks
import Foundation
import PortcullisCore
import Testing

@testable import PortcullisMedia

/// A scripted connection: yields `messages`, then fails as a closed socket with `reason`.
final class ScriptedConnection: @unchecked Sendable {
  private let lock = NSLock()
  private var messages: [LiveVideoMessage]
  private let reason: String?
  private let httpStatus: Int?
  private var closedFlag = false
  private var sentMessages: [String] = []
  var sent: [String] { lock.withLock { sentMessages } }
  /// Keep the socket open (silent) after the script instead of closing it.
  let hangs: Bool

  init(_ messages: [LiveVideoMessage], reason: String? = nil, httpStatus: Int? = nil, hangs: Bool = false) {
    self.messages = messages
    self.reason = reason
    self.httpStatus = httpStatus
    self.hangs = hangs
  }

  var closed: Bool { lock.withLock { closedFlag } }

  var connection: LiveVideoConnection {
    LiveVideoConnection(
      receive: { [self] in
        while true {
          let next: LiveVideoMessage? = lock.withLock { closedFlag || messages.isEmpty ? nil : messages.removeFirst() }
          if let next { return next }
          if !hangs || closed { throw URLError(.networkConnectionLost) }
          try await Task.sleep(for: .milliseconds(10))
        }
      },
      send: { [self] text in lock.withLock { sentMessages.append(text) } },
      close: { [self] in lock.withLock { closedFlag = true } },
      closeReason: { [reason] in reason },
      httpStatus: { [httpStatus] in httpStatus }
    )
  }
}

@MainActor
final class FakeRenderer: LiveVideoRendering {
  var enqueued: [CMSampleBuffer] = []
  var flushes = 0
  var needsFlush = false

  func enqueue(_ sample: CMSampleBuffer) { enqueued.append(sample) }

  func flush() {
    flushes += 1
    needsFlush = false
  }
}

@MainActor
struct LiveVideoStreamTests {
  static let description = LiveVideoMessage.text(#"{"type":"stream","v":1,"codec":"h264","width":64,"height":48,"fps":12}"#)
  let renderer = FakeRenderer()

  func makeStream() -> LiveVideoStream {
    LiveVideoStream(layer: AVSampleBufferDisplayLayer(), renderer: renderer, clock: ImmediateClock())
  }

  var frames: [LiveVideoMessage] { LiveFixture.messages.map { .data(Data($0)) } }

  /// Runs the stream over `connections` in order (the last one repeats) and returns the failure.
  func run(_ stream: LiveVideoStream, _ connections: [ScriptedConnection]) async -> Error? {
    var index = 0
    var failure: Error?
    await stream.run(
      open: {
        defer { index += 1 }
        return connections[min(index, connections.count - 1)].connection
      },
      onFailure: { failure = $0 })
    return failure
  }

  @Test func framesAreShownAndBusyIsReported() async {
    let stream = makeStream()
    let connection = ScriptedConnection([Self.description] + frames, reason: "LIVE_VIEW_BUSY")
    let failure = await run(stream, [connection])
    // Every frame is acknowledged with its presentation time.
    #expect(connection.sent == LiveFixture.frames.map { #"{"type":"ack","pts":\#($0.ptsMicroseconds)}"# })
    #expect(renderer.enqueued.count == 4)
    #expect((failure as? ApiError)?.code == "LIVE_VIEW_BUSY")
    #expect(stream.state == .idle)
  }

  @Test func framesBeforeTheDescriptionAreIgnored() async {
    let stream = makeStream()
    _ = await run(stream, [ScriptedConnection(frames + [Self.description], reason: "LIVE_VIEW_BUSY")])
    #expect(renderer.enqueued.isEmpty)
  }

  @Test func aDroppedConnectionReconnects() async {
    let stream = makeStream()
    let first = ScriptedConnection([Self.description] + frames)  // closes without a reason
    let second = ScriptedConnection([Self.description] + frames, reason: "SUPERSEDED")
    let failure = await run(stream, [first, second])
    #expect(failure == nil)  // superseded: another view took over, nothing to report
    #expect(renderer.enqueued.count == 8)
    #expect(first.closed && second.closed)
    // Each connection starts with a flushed decoder.
    #expect(renderer.flushes >= 2)
  }

  @Test func theCameraIsReportedAfterRepeatedFailures() async {
    let stream = makeStream()
    let failure = await run(stream, [ScriptedConnection([Self.description], reason: "CAMERA_UNAVAILABLE")])
    #expect((failure as? ApiError)?.code == "CAMERA_UNAVAILABLE")
  }

  @Test func aRejectedHandshakeIsUnauthorized() async {
    let stream = makeStream()
    let failure = await run(stream, [ScriptedConnection([], httpStatus: 403)])
    #expect((failure as? ApiError)?.status == 401)
  }

  @Test func anUnknownProtocolVersionStops() async {
    let stream = makeStream()
    let failure = await run(stream, [ScriptedConnection([.text(#"{"type":"stream","v":2,"codec":"h264"}"#)] + frames)])
    #expect((failure as? LocalizedFailure)?.key == .liveStopped)
    #expect(renderer.enqueued.isEmpty)
  }

  @Test func aDiscontinuityFlushes() async {
    let stream = makeStream()
    let connection = ScriptedConnection([Self.description] + frames + [frames[0]], reason: "SUPERSEDED")
    _ = await run(stream, [connection])
    // At connect, then for each keyframe that carries the discontinuity flag (the first one and
    // the repeated one).
    #expect(renderer.flushes == 3)
    #expect(renderer.enqueued.count == 5)
  }

  @Test func aSilentConnectionIsClosedByTheWatchdog() async {
    let stream = makeStream()
    stream.silenceTimeout = .milliseconds(300)
    let silent = ScriptedConnection([Self.description] + frames, hangs: true)
    let last = ScriptedConnection([Self.description], reason: "SUPERSEDED")
    _ = await run(stream, [silent, last])
    #expect(silent.closed)
  }

  @Test func cancellingStopsWithoutAFailure() async {
    let stream = makeStream()
    let connection = ScriptedConnection([Self.description] + frames, hangs: true)
    var failure: Error?
    let task = Task { await stream.run(open: { connection.connection }, onFailure: { failure = $0 }) }
    while stream.state != .live { await Task.yield() }
    task.cancel()
    await task.value
    #expect(failure == nil)
    #expect(stream.state == .idle)
  }

  @Test func outcomesFollowTheCloseReason() {
    #expect(LiveVideoStream.outcome(reason: "UNAUTHORIZED", httpStatus: nil, receivedFrames: true) == .unauthorized)
    #expect(LiveVideoStream.outcome(reason: nil, httpStatus: 101, receivedFrames: true) == .ended(receivedFrames: true))
    #expect(LiveVideoStream.backoff(1) == .milliseconds(500))
    #expect(LiveVideoStream.backoff(9) == .seconds(4))
  }
}

extension LiveVideoStreamTests {
  @Test func aFailedDecoderIsFlushedBeforeTheNextFrame() async {
    let stream = makeStream()
    let afterFirst = ScriptedConnection([Self.description, frames[0]], hangs: true)
    let task = Task { await stream.run(open: { afterFirst.connection }, onFailure: { _ in }) }
    while renderer.enqueued.isEmpty { await Task.yield() }
    let before = renderer.flushes
    renderer.needsFlush = true  // e.g. the app went to the background
    task.cancel()
    await task.value
    let resumed = ScriptedConnection([Self.description, frames[1], frames[3]], reason: "SUPERSEDED")
    _ = await run(stream, [resumed])
    #expect(renderer.flushes > before)
    // The P-frame cannot follow a flushed decoder; the next keyframe can.
    #expect(renderer.enqueued.count == 2)
  }
}
