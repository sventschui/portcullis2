import Dependencies
import Foundation
import Observation

/// Submits ordinary control/settings commands and follows the admitted command until it is
/// terminal. A submission whose outcome is unknown keeps its intent (key + body) so "Try again"
/// resends exactly the same request; any new action creates a new intent and key.
@MainActor
@Observable
public final class ControlCommand {
  /// The operation being sent, or kept for an identical retry.
  public private(set) var intent: ControlIntent?
  /// The intent behind the admitted command, so screens can show the requested value while the
  /// server is still applying it. Replaced by the next submission.
  public private(set) var requested: ControlIntent?
  public private(set) var pending = false
  /// Submission error (admission rejected, network failure, conflict).
  public private(set) var error: Error?
  /// The latest admitted command and its progress.
  public private(set) var command: Command?
  public private(set) var commandError: Error?

  @ObservationIgnored private let api: APIClient
  @ObservationIgnored private let queries: QueryClient
  @ObservationIgnored @Dependency(\.idempotencyKeys) private var keys
  @ObservationIgnored @Dependency(\.continuousClock) private var clock
  @ObservationIgnored var follower: Task<Void, Never>?

  static let pollInterval: Duration = .seconds(1)

  public init(api: APIClient, queries: QueryClient) {
    self.api = api
    self.queries = queries
  }

  isolated deinit { follower?.cancel() }

  /// True while a submission or its admitted command is still in flight.
  public var busy: Bool { Commands.isBusy(submitting: pending, command: command, progressUnreadable: commandError != nil) }
  public var canRetry: Bool { intent != nil && error != nil && !pending }
  public var commandFailure: LocalizedFailure? { command.flatMap(Commands.failure) }

  public func submit(_ operation: ControlOperation, _ options: ControlOptions = .none, status: Status?) async {
    let bound = status.map { (bootId: $0.controlBootId, revision: $0.controlRevision) }
    await send(ControlIntent(operation, options, key: keys(), status: bound))
  }

  public func retry() async {
    if let intent { await send(intent) }
  }

  private func send(_ next: ControlIntent) async {
    intent = next
    // Never show the previous command's progress next to this intent or its error.
    follower?.cancel()
    command = nil
    commandError = nil
    requested = next
    pending = true
    error = nil
    do {
      let admitted = try await api.json(next.method, next.path, body: next.jsonBody, as: Command.self)
      pending = false
      intent = nil
      command = admitted
      queries.setData(QueryKey("command", admitted.id), admitted)
      invalidate()
      follow(admitted)
    } catch {
      pending = false
      self.error = error
      if !Commands.outcomeUnknown(error) { intent = nil }
      invalidate()
    }
  }

  /// Polls an admitted command. The first time it is seen finished, status and settings are
  /// refetched: a settings command (such as the camera rotation) only takes effect after
  /// admission, so the screens showing it would otherwise keep the old value.
  private func follow(_ admitted: Command) {
    follower = Task { [weak self, api, clock] in
      var current = admitted
      while !Commands.isTerminal(current.status), !Task.isCancelled {
        do {
          try await clock.sleep(for: Self.pollInterval)
          let id = current.id
          let next = try await api.call { try await $0.getCommand(path: .init(commandId: id)).ok.body.json }
          guard let self, !Task.isCancelled else { return }
          self.commandError = nil
          self.command = next
          self.queries.setData(QueryKey("command", next.id), next)
          if Commands.isTerminal(next.status) { self.invalidate() }
          current = next
        } catch is CancellationError {
          return
        } catch {
          self?.commandError = error
        }
      }
    }
  }

  private func invalidate() {
    queries.invalidate(QueryKey("status"))
    queries.invalidate(QueryKey("settings"))
  }
}
