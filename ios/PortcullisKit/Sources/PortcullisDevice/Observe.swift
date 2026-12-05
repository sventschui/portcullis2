import CryptoKit
import Foundation
import Security

/// The CA at the end of a certificate chain a Portcullis presented.
struct ObservedCA: Equatable {
  let der: Data
  /// SHA-256 of the CA's SubjectPublicKeyInfo, lowercase hex.
  let fingerprint: String
}

enum ObserveError: Error {
  /// The presented chain does not lead from the leaf to a self-issued CA for this host.
  case untrusted
  case missingChain
}

/// Evaluates a presented chain without any prior trust: the last certificate must be a
/// self-issued CA, and the leaf must validate against that CA alone, for this very host. This
/// proves the server holds a certificate issued by the CA it presents (a copy of the public CA
/// certificate next to a self-made leaf fails), not that the CA is the right one: that is what
/// the invite link's fingerprint, or OPAQUE, establishes.
enum ChainObserver {
  static func observe(_ trust: SecTrust, host: String) throws -> ObservedCA {
    guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], chain.count >= 2,
      let root = chain.last
    else { throw ObserveError.missingChain }
    guard SecCertificateCopyNormalizedSubjectSequence(root) as Data?
      == SecCertificateCopyNormalizedIssuerSequence(root) as Data?
    else { throw ObserveError.untrusted }
    guard TrustEvaluator.evaluate(trust, host: host, anchor: root) else { throw ObserveError.untrusted }
    let der = SecCertificateCopyData(root) as Data
    return ObservedCA(der: der, fingerprint: try TrustRecord.spkiSha256(der))
  }
}

/// One HTTPS request to a Portcullis that is not trusted yet. A new `URLSession` per request, so
/// every request does its own handshake and reports the CA it actually saw.
final class ObservedRequest: NSObject, URLSessionDataDelegate {
  private let lock = NSLock()
  private var observed: ObservedCA?
  private var failure: Error?

  static func perform(_ original: URLRequest, cookies: CookieJar) async throws -> (Data, HTTPURLResponse, ObservedCA) {
    guard let url = original.url, url.scheme == "https", url.user == nil, url.password == nil else {
      throw TrustedHTTPError.forbiddenURL
    }
    let handler = ObservedRequest()
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.httpCookieAcceptPolicy = .never
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.waitsForConnectivity = false
    let session = URLSession(configuration: configuration, delegate: handler, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    var request = original
    request.httpShouldHandleCookies = false
    request.setValue(cookies.header(for: url), forHTTPHeaderField: "Cookie")
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: request)
    } catch {
      throw handler.recordedFailure ?? error
    }
    guard let http = response as? HTTPURLResponse else { throw TrustedHTTPError.invalidResponse }
    guard let ca = handler.recordedCA else { throw ObserveError.missingChain }
    cookies.store(from: http, url: http.url ?? url)
    return (data, http, ca)
  }

  private var recordedCA: ObservedCA? {
    lock.lock()
    defer { lock.unlock() }
    return observed
  }

  private var recordedFailure: Error? {
    lock.lock()
    defer { lock.unlock() }
    return failure
  }

  func urlSession(
    _ session: URLSession,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = challenge.protectionSpace.serverTrust
    else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    do {
      let ca = try ChainObserver.observe(trust, host: challenge.protectionSpace.host)
      lock.lock()
      observed = ca
      lock.unlock()
      completionHandler(.useCredential, URLCredential(trust: trust))
    } catch {
      lock.lock()
      failure = error
      lock.unlock()
      completionHandler(.cancelAuthenticationChallenge, nil)
    }
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)  // never follow redirects before anything is trusted
  }
}

/// CAs seen per origin and the transient cookie jar of that origin, until one is adopted.
final class ObservedStore {
  static let shared = ObservedStore()
  private let lock = NSLock()
  private var cas: [String: ObservedCA] = [:]
  private var jars: [String: CookieJar] = [:]

  func jar(for origin: String) -> CookieJar {
    lock.lock()
    defer { lock.unlock() }
    if let jar = jars[origin] { return jar }
    let jar = CookieJar(deviceId: "observed:\(origin)", persistent: false)
    jars[origin] = jar
    return jar
  }

  func remember(_ ca: ObservedCA, origin: String) {
    lock.lock()
    cas[origin] = ca
    lock.unlock()
  }

  func ca(origin: String, fingerprint: String) -> ObservedCA? {
    lock.lock()
    defer { lock.unlock() }
    guard let ca = cas[origin], ca.fingerprint == fingerprint.lowercased() else { return nil }
    return ca
  }

  func forget(origin: String) {
    lock.lock()
    cas[origin] = nil
    jars[origin] = nil
    lock.unlock()
  }
}

func originOf(_ url: URL) -> String? {
  guard let scheme = url.scheme, let host = url.host else { return nil }
  let hostPart = host.contains(":") ? "[\(host)]" : host
  return "\(scheme)://\(hostPart):\(url.port ?? 443)"
}

/// Resolves a hostname to its first IPv4 address, for the LAN fallback in invite links.
func resolveIPv4(_ hostname: String) -> String? {
  var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
  var result: UnsafeMutablePointer<addrinfo>?
  guard getaddrinfo(hostname, nil, &hints, &result) == 0, let info = result else { return nil }
  defer { freeaddrinfo(result) }
  var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
  guard let address = info.pointee.ai_addr else { return nil }
  return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
    var sinAddr = pointer.pointee.sin_addr
    return inet_ntop(AF_INET, &sinAddr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil ? String(cString: buffer) : nil
  }
}
