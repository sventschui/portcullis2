import Foundation
import Network

/// Bonjour discovery of `_portcullis._tcp` for the connect screen. Results carry the device ID
/// from the TXT record (`id=<uuid>`, no secrets) and the resolved host name and port. Nothing found
/// this way is trusted: the connection is checked by OPAQUE.
final class PortcullisBrowser: NSObject, NetServiceDelegate {
  var emit: ((String, [String: Any]) -> Void)?
  private var browser: NWBrowser?
  private var resolving: [String: NetService] = [:]
  private var deviceIds: [String: String] = [:]
  private let queue = DispatchQueue(label: "portcullis.browse")

  func start() throws {
    stop()
    let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_portcullis._tcp", domain: nil), using: .tcp)
    browser.browseResultsChangedHandler = { [weak self] _, changes in
      for change in changes {
        switch change {
        case .added(let result), .changed(old: _, new: let result, flags: _):
          self?.found(result)
        case .removed(let result):
          if case .service(let name, _, _, _) = result.endpoint {
            DispatchQueue.main.async { self?.forget(name) }
          }
        default:
          break
        }
      }
    }
    browser.start(queue: queue)
    self.browser = browser
  }

  func stop() {
    browser?.cancel()
    browser = nil
    DispatchQueue.main.async {
      self.resolving.values.forEach { $0.stop() }
      self.resolving = [:]
      self.deviceIds = [:]
    }
  }

  private func found(_ result: NWBrowser.Result) {
    guard case .service(let name, let type, let domain, _) = result.endpoint else { return }
    var deviceId = ""
    if case .bonjour(let txt) = result.metadata, let id = txt["id"] { deviceId = id.lowercased() }
    DispatchQueue.main.async {
      guard !deviceId.isEmpty else { return }
      self.deviceIds[name] = deviceId
      self.resolving[name]?.stop()
      let service = NetService(domain: domain, type: type, name: name)
      service.delegate = self
      self.resolving[name] = service
      service.resolve(withTimeout: 8)
    }
  }

  private func forget(_ name: String) {
    resolving[name]?.stop()
    resolving[name] = nil
    deviceIds[name] = nil
    emit?("onDeviceLost", ["name": name])
  }

  func netServiceDidResolveAddress(_ sender: NetService) {
    guard var host = sender.hostName, let deviceId = deviceIds[sender.name], sender.port > 0 else { return }
    if host.hasSuffix(".") { host.removeLast() }
    emit?("onDeviceDiscovered", ["deviceId": deviceId, "name": sender.name, "host": host.lowercased(), "port": sender.port])
  }

  func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
    resolving[sender.name] = nil
  }
}
