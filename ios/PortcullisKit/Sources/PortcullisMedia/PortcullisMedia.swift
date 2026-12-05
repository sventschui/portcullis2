import AVFoundation
import Foundation
import PortcullisCore

// Screens use Nuke's pipeline and NukeUI's `LazyImage` with `MediaSources.pipeline`.
@_exported import Nuke
@_exported import NukeUI

/// Image and video sources for one server session. Paired devices load through their pinned-CA
/// session (images via a Nuke data loader, video via the loopback media proxy, because AVPlayer
/// cannot use a custom trust anchor); a manually entered address uses the system trust store and
/// Foundation's shared cookies. Session cookies never appear in URLs, logs or caches.
public final class MediaSources: Sendable {
  public let pipeline: ImagePipeline
  private let api: APIClient
  private let device: DeviceClient

  public init(api: APIClient, device: DeviceClient) {
    self.api = api
    self.device = device
    let loader: any DataLoading
    if let deviceId = api.deviceId {
      loader = PinnedDataLoader(deviceId: deviceId, device: device)
    } else {
      let configuration = URLSessionConfiguration.default
      configuration.httpCookieStorage = .shared
      loader = DataLoader(configuration: configuration)
    }
    pipeline = ImagePipeline {
      $0.dataLoader = loader
      // Frames and thumbnails are private: keep them in memory only, never on disk.
      $0.dataCache = nil
      $0.imageCache = ImageCache()
    }
  }

  /// The image request for an API path such as `/events/<id>/thumbnail`.
  public func image(_ path: String) -> ImageRequest? {
    (try? api.url(path)).map { ImageRequest(url: $0) }
  }

  /// An AVPlayer item for an API path such as `/events/<id>/video.m3u8`.
  public func playerItem(_ path: String) async throws -> AVPlayerItem {
    if let deviceId = api.deviceId {
      return AVPlayerItem(url: try await device.mediaURL(deviceId, "/api/v1\(path)"))
    }
    let url = try api.url(path)
    let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
    let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies])
    return AVPlayerItem(asset: asset)
  }
}

extension MediaSources {
  /// A connection to `WS /camera/live`: through the device's pinned session for a paired device,
  /// otherwise a system WebSocket that shares Foundation's cookie store.
  public func liveVideoConnection() throws -> LiveVideoConnection {
    guard var components = URLComponents(url: try api.url("/camera/live"), resolvingAgainstBaseURL: false) else {
      throw UnexpectedResponse()
    }
    components.scheme = "wss"
    guard let url = components.url else { throw UnexpectedResponse() }
    if let deviceId = api.deviceId {
      return LiveVideoConnection(task: try device.webSocketTask(deviceId, url))
    }
    var request = URLRequest(url: url)
    request.setValue("ios", forHTTPHeaderField: "X-Portcullis-Client")
    return LiveVideoConnection(task: URLSession.shared.webSocketTask(with: request))
  }
}

/// Loads image data through the device layer's pinned session for one device.
struct PinnedDataLoader: DataLoading {
  let deviceId: String
  let device: DeviceClient

  func loadData(
    with request: URLRequest,
    didReceiveData: @escaping @Sendable (Data, URLResponse) -> Void,
    completion: @escaping @Sendable (Error?) -> Void
  ) -> any Cancellable {
    let task = Task {
      do {
        let (data, response) = try await device.fetch(deviceId, request)
        guard (200..<300).contains(response.statusCode) else {
          throw ApiError(status: response.statusCode)
        }
        didReceiveData(data, response)
        completion(nil)
      } catch {
        if !Task.isCancelled { completion(error) }
      }
    }
    return TaskCancellable(task: task)
  }
}

struct TaskCancellable: Cancellable {
  let task: Task<Void, Never>
  func cancel() { task.cancel() }
}
