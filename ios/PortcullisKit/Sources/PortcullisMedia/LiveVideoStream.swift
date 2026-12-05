import AVFoundation
import Foundation
import Observation
import PortcullisCore

/// One message of the live video socket.
public enum LiveVideoMessage: Sendable, Equatable {
  case text(String)
  case data(Data)
}

/// The transport of one live video connection; `URLSessionWebSocketTask` in production.
public struct LiveVideoConnection: Sendable {
  public var receive: @Sendable () async throws -> LiveVideoMessage
  /// Sends a text message without waiting for it to be written.
  public var send: @Sendable (String) -> Void
  public var close: @Sendable () -> Void
  /// The server's close reason (`api/live-video-v1.md`), once the socket closed.
  public var closeReason: @Sendable () -> String?
  /// The handshake's HTTP status, e.g. 403 for a rejected session.
  public var httpStatus: @Sendable () -> Int?

  public init(
    receive: @escaping @Sendable () async throws -> LiveVideoMessage,
    send: @escaping @Sendable (String) -> Void = { _ in },
    close: @escaping @Sendable () -> Void,
    closeReason: @escaping @Sendable () -> String? = { nil },
    httpStatus: @escaping @Sendable () -> Int? = { nil }
  ) {
    self.receive = receive
    self.send = send
    self.close = close
    self.closeReason = closeReason
    self.httpStatus = httpStatus
  }

  /// Wraps (and starts) a WebSocket task.
  public init(task: URLSessionWebSocketTask) {
    task.maximumMessageSize = 4 * 1024 * 1024
    task.resume()
    self.init(
      receive: {
        switch try await task.receive() {
        case .string(let text): return .text(text)
        case .data(let data): return .data(data)
        @unknown default: return .text("")
        }
      },
      send: { task.send(.string($0)) { _ in } },
      close: { task.cancel(with: .normalClosure, reason: nil) },
      closeReason: { task.closeReason.map { String(decoding: $0, as: UTF8.self) } },
      httpStatus: { (task.response as? HTTPURLResponse)?.statusCode }
    )
  }
}

/// Decodes and shows samples; the display layer's video renderer in production.
@MainActor
public protocol LiveVideoRendering: AnyObject {
  func enqueue(_ sample: CMSampleBuffer)
  func flush()
  /// The decoder failed or was invalidated (e.g. in the background) and must be flushed.
  var needsFlush: Bool { get }
}

@MainActor
final class LayerRenderer: LiveVideoRendering {
  let layer: AVSampleBufferDisplayLayer

  init(layer: AVSampleBufferDisplayLayer) {
    self.layer = layer
  }

  func enqueue(_ sample: CMSampleBuffer) {
    layer.sampleBufferRenderer.enqueue(sample)
  }

  func flush() {
    layer.sampleBufferRenderer.flush()
  }

  var needsFlush: Bool {
    layer.sampleBufferRenderer.status == .failed || layer.sampleBufferRenderer.requiresFlushToResumeDecoding
  }
}

/// Live camera view over `WS /camera/live` (`api/live-video-v1.md`).
///
/// `run(open:)` connects, feeds each frame to the renderer as soon as it arrives and reconnects
/// with backoff after a dropped connection or a silent one (no frame or ping for 3 s). It
/// returns when its task is cancelled or on a failure the user has to see (`onFailure`).
@MainActor
@Observable
public final class LiveVideoStream {
  public enum State: Equatable, Sendable {
    case idle, connecting, live, reconnecting
  }

  /// Why one connection ended.
  enum Outcome: Equatable {
    case cancelled
    case ended(receivedFrames: Bool)
    case busy, unauthorized, superseded, cameraUnavailable, unsupported
  }

  public private(set) var state: State = .idle

  @ObservationIgnored public let displayLayer: AVSampleBufferDisplayLayer
  @ObservationIgnored private let renderer: any LiveVideoRendering
  @ObservationIgnored private let clock: any Clock<Duration>
  @ObservationIgnored private var framer = H264Framer()
  @ObservationIgnored private var lastMessage = ContinuousClock.now

  /// No frame or ping for this long: the connection is dead (the server pings every 2 s).
  @ObservationIgnored var silenceTimeout: Duration = .seconds(3)
  /// Camera unavailable this many times in a row (about 7 s of retries) is reported.
  static let cameraAttempts = 4

  public convenience init() {
    let layer = AVSampleBufferDisplayLayer()
    layer.videoGravity = .resizeAspect
    self.init(layer: layer, renderer: LayerRenderer(layer: layer), clock: ContinuousClock())
  }

  init(layer: AVSampleBufferDisplayLayer, renderer: any LiveVideoRendering, clock: any Clock<Duration>) {
    displayLayer = layer
    self.renderer = renderer
    self.clock = clock
  }

  static func backoff(_ attempt: Int) -> Duration {
    .milliseconds(500 * (1 << min(max(attempt - 1, 0), 3)))  // 0.5, 1, 2, 4 s
  }

  /// Streams until cancelled or until a failure is reported through `onFailure`.
  public func run(open: @escaping @MainActor () throws -> LiveVideoConnection, onFailure: @escaping (Error) -> Void) async {
    var attempt = 0
    var cameraFailures = 0
    defer { state = .idle }
    while !Task.isCancelled {
      state = attempt == 0 ? .connecting : .reconnecting
      let outcome: Outcome
      do {
        outcome = await session(try open())
      } catch {
        outcome = .ended(receivedFrames: false)
      }
      switch outcome {
      case .cancelled, .superseded:
        return
      case .busy:
        return onFailure(ApiError(status: 503, code: "LIVE_VIEW_BUSY", retryable: true))
      case .unauthorized:
        return onFailure(ApiError(status: 401))
      case .unsupported:
        return onFailure(LocalizedFailure(.liveStopped))
      case .cameraUnavailable:
        cameraFailures += 1
        if cameraFailures >= Self.cameraAttempts {
          return onFailure(ApiError(status: 503, code: "CAMERA_UNAVAILABLE", retryable: true))
        }
      case .ended(let receivedFrames):
        if receivedFrames {
          attempt = 0
          cameraFailures = 0
        }
      }
      attempt += 1
      guard (try? await clock.sleep(for: Self.backoff(attempt))) != nil else { return }
    }
  }

  /// One connection, until it ends.
  func session(_ connection: LiveVideoConnection) async -> Outcome {
    // A new connection starts from a keyframe; the decoder may also have been invalidated.
    renderer.flush()
    framer.reset()
    lastMessage = .now
    var described = false
    var receivedFrames = false
    let watchdog = Task { [weak self] in
      while !Task.isCancelled {
        guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
        guard let self, ContinuousClock.now - self.lastMessage < self.silenceTimeout else {
          connection.close()
          return
        }
      }
    }
    defer {
      watchdog.cancel()
      connection.close()
    }
    do {
      while true {
        let message = try await connection.receive()
        try Task.checkCancellation()
        lastMessage = .now
        switch message {
        case .text(let text):
          switch Self.textType(text) {
          case .stream(let supported):
            guard supported else { return .unsupported }
            described = true
          case .ping, .other:
            break
          }
        case .data(let data):
          guard described, let frame = LiveVideoFrame(message: data) else { continue }
          // Every frame is acknowledged on arrival: the server stops sending when the oldest
          // unacknowledged frame is more than 0.5 s old, so buffers on the way cannot build up.
          connection.send(#"{"type":"ack","pts":\#(frame.ptsMicroseconds)}"#)
          if frame.discontinuity || renderer.needsFlush {
            renderer.flush()
            framer.reset()
          }
          guard let sample = try? framer.sample(for: frame) else { continue }
          renderer.enqueue(sample)
          if !receivedFrames {
            receivedFrames = true
            state = .live
          }
        }
      }
    } catch {
      if Task.isCancelled { return .cancelled }
      return Self.outcome(reason: connection.closeReason(), httpStatus: connection.httpStatus(), receivedFrames: receivedFrames)
    }
  }

  static func outcome(reason: String?, httpStatus: Int?, receivedFrames: Bool) -> Outcome {
    switch reason {
    case "LIVE_VIEW_BUSY": return .busy
    case "UNAUTHORIZED": return .unauthorized
    case "SUPERSEDED": return .superseded
    case "CAMERA_UNAVAILABLE": return .cameraUnavailable
    default: break
    }
    if let httpStatus, httpStatus == 401 || httpStatus == 403 { return .unauthorized }
    return .ended(receivedFrames: receivedFrames)
  }

  enum TextType: Equatable {
    case stream(supported: Bool)
    case ping, other
  }

  static func textType(_ text: String) -> TextType {
    guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return .other }
    switch object["type"] as? String {
    case "stream": return .stream(supported: object["v"] as? Int == 1 && object["codec"] as? String == "h264")
    case "ping": return .ping
    default: return .other
    }
  }
}
