import AVFoundation
import Observation
import PortcullisCore
import PortcullisMedia
import SwiftUI

/// An AVPlayerLayer as a view (no system controls; the screens draw their own).
struct PlayerLayerView: UIViewRepresentable {
  let player: AVPlayer
  var gravity: AVLayerVideoGravity = .resizeAspectFill

  func makeUIView(context: Context) -> PlayerUIView {
    let view = PlayerUIView()
    view.playerLayer.player = player
    view.playerLayer.videoGravity = gravity
    return view
  }

  func updateUIView(_ view: PlayerUIView, context: Context) {
    view.playerLayer.player = player
    view.playerLayer.videoGravity = gravity
  }

  final class PlayerUIView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    // The layer is always an `AVPlayerLayer`, see `layerClass`.
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer } // swiftlint:disable:this force_cast
  }
}

/// Playback state of one recording, observed by the scrubber.
@MainActor
@Observable
final class Playback {
  let player = AVPlayer()
  private(set) var playing = false
  private(set) var started = false
  private(set) var time: Double = 0
  private(set) var duration: Double = 0
  private(set) var failed = false
  @ObservationIgnored private var observers: [NSKeyValueObservation] = []
  @ObservationIgnored private var timeObserver: Any?

  func load(_ item: AVPlayerItem) {
    observers = [
      item.observe(\.status) { [weak self] item, _ in
        let failed = item.status == .failed
        let duration = item.duration.seconds
        Task { @MainActor in
          self?.failed = failed
          if duration.isFinite { self?.duration = duration }
        }
      },
      player.observe(\.timeControlStatus) { [weak self] player, _ in
        let playing = player.timeControlStatus == .playing
        Task { @MainActor in
          self?.playing = playing
          if playing { self?.started = true }
        }
      },
    ]
    timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
      MainActor.assumeIsolated { self?.time = time.seconds }
    }
    player.replaceCurrentItem(with: item)
  }

  func toggle() {
    if playing { player.pause() } else { player.play() }
  }

  func seek(to seconds: Double) {
    player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
    player.play()
  }

  func stop() {
    player.pause()
    if let timeObserver { player.removeTimeObserver(timeObserver) }
    timeObserver = nil
    observers = []
    player.replaceCurrentItem(with: nil)
  }
}

/// Full-bleed recording of a visit (Figma "Media/Media player"): the thumbnail with a play button
/// until playback starts, then the HLS recording with a scrubber that marks the first prey frame.
struct EventPlayer: View {
  @Environment(\.l10n) private var t
  @Environment(\.media) private var media
  let eventId: String
  /// False when the server has no recording; only the thumbnail is shown.
  let available: Bool
  /// Fallback clip length until the player knows the real duration.
  let lengthSeconds: Double
  let preyAtSeconds: Double?
  var controlsInset: CGFloat = 0
  @State private var playback = Playback()
  @State private var loadError: Error?
  @State private var loaded = false

  var body: some View {
    ZStack {
      // The thumbnail is an overlay so that filling the player cannot widen it: a `scaledToFill`
      // image reports its overflowing size to the layout, which pushed the whole page off screen.
      Color.media
        .overlay {
          LazyImage(request: media?.image("/events/\(eventId.urlPathEncoded)/thumbnail")) { state in
            state.image?.resizable().scaledToFill()
          }
          .pipeline(media?.pipeline ?? .shared)
          .opacity(playback.started ? 0 : 1)
        }
        .clipped()
        .allowsHitTesting(false)
      if available && loadError == nil && !playback.failed {
        PlayerLayerView(player: playback.player).opacity(playback.started ? 1 : 0)
        scrim
        Button { playback.toggle() } label: {
          Color.clear.overlay {
            if !playback.playing {
              Image(systemName: "play.fill")
                .font(.system(size: 30))
                .foregroundStyle(Color.onMedia)
                .frame(width: 72, height: 72)
                .background(Color.mediaGlass, in: Circle())
            }
          }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t(playback.playing ? "event.pause" : "event.play"))
        VStack {
          Spacer()
          scrubber.padding(.horizontal, Space.m).padding(.bottom, controlsInset + Space.m)
        }
        if !loaded { ProgressView().tint(.onMedia) }
      } else {
        scrim
        MediaBadge(icon: "video.slash", label: t("event.videoUnavailable"))
      }
    }
    .clipped()
    .task(id: eventId) {
      guard available, let media else { return }
      do {
        playback.load(try await media.playerItem("/events/\(eventId.urlPathEncoded)/video.m3u8"))
        loaded = true
      } catch {
        loadError = error
      }
    }
    .onDisappear { playback.stop() }
  }

  /// Darkens the top (status bar) and bottom (scrubber) edges so white controls stay legible.
  private var scrim: some View {
    LinearGradient(
      stops: [
        .init(color: Color.media.opacity(0.45), location: 0), .init(color: .clear, location: 0.3),
        .init(color: .clear, location: 0.65), .init(color: Color.media.opacity(0.6), location: 1),
      ],
      startPoint: .top, endPoint: .bottom
    )
    .allowsHitTesting(false)
  }

  private var scrubber: some View {
    let length = playback.duration > 0 ? playback.duration : lengthSeconds
    let progress = length > 0 ? min(1, playback.time / length) : 0
    return HStack(spacing: Space.s) {
      Text(Format.duration(playback.time, t.locale))
      GeometryReader { geometry in
        ZStack(alignment: .leading) {
          Capsule().fill(Color.mediaTrack).frame(height: 4)
          Capsule().fill(Color.onMedia).frame(width: progress * geometry.size.width, height: 4)
          if let preyAtSeconds, length > 0 {
            Circle().fill(Color.preySolid).frame(width: 10, height: 10)
              .offset(x: min(1, preyAtSeconds / length) * geometry.size.width - 5)
          }
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0).onEnded { value in
            guard length > 0 else { return }
            playback.seek(to: min(1, max(0, value.location.x / geometry.size.width)) * length)
          })
      }
      .frame(height: 32)
      .accessibilityElement()
      .accessibilityLabel(t("event.position"))
      .accessibilityValue(Format.duration(playback.time, t.locale))
      .accessibilityAdjustableAction { direction in
        let step = max(1, length / 20)
        playback.seek(to: min(length, max(0, playback.time + (direction == .increment ? step : -step))))
      }
      Text(Format.duration(length, t.locale))
    }
    .font(.caption.monospacedDigit().weight(.semibold))
    .foregroundStyle(Color.onMedia)
  }
}

/// Hosts the live stream's sample-buffer layer (Figma "Media/Live video").
struct SampleBufferView: UIViewRepresentable {
  let layer: AVSampleBufferDisplayLayer

  func makeUIView(context: Context) -> HostView {
    HostView(displayLayer: layer)
  }

  func updateUIView(_ view: HostView, context: Context) {}

  final class HostView: UIView {
    let displayLayer: AVSampleBufferDisplayLayer

    init(displayLayer: AVSampleBufferDisplayLayer) {
      self.displayLayer = displayLayer
      super.init(frame: .zero)
      layer.addSublayer(displayLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
      super.layoutSubviews()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      displayLayer.frame = bounds
      CATransaction.commit()
    }
  }
}

/// Live camera view over `WS /camera/live`: H.264 frames are decoded in hardware and shown as
/// they arrive (well under a second behind). The stream runs only while `active`, so it stops
/// as soon as the screen or the app is not in the foreground. Dropped or silent connections
/// reconnect on their own; only failures the user has to act on reach `onError`.
struct LiveVideo: View {
  @Environment(\.l10n) private var t
  @Environment(\.media) private var media
  let active: Bool
  let attempt: Int
  let onError: (Error) -> Void
  @State private var stream = LiveVideoStream()

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color.media
      SampleBufferView(layer: stream.displayLayer)
      if stream.state != .live {
        ProgressView().tint(.onMedia).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      HStack(spacing: 6) {
        Circle().fill(stream.state == .live ? Color.red : Color.onMedia.opacity(0.6)).frame(width: 8, height: 8)
        Text(t(stream.state == .live ? "common.liveBadge" : "common.connectingBadge"))
      }
      .font(.caption.weight(.bold))
      .foregroundStyle(Color.onMedia)
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(Color.mediaScrim, in: Capsule())
      .padding(Space.m)
    }
    .aspectRatio(4 / 3, contentMode: .fit)
    .clipShape(RoundedRectangle(cornerRadius: Radius.l, style: .continuous))
    .task(id: TaskKey(active: active, attempt: attempt)) {
      guard active, let media else { return }
      await stream.run(open: { try media.liveVideoConnection() }, onFailure: onError)
    }
  }

  private struct TaskKey: Equatable {
    let active: Bool
    let attempt: Int
  }
}
