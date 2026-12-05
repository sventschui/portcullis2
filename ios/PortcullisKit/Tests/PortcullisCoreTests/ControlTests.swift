import Clocks
import Dependencies
import Foundation
import Testing

@testable import PortcullisCore

private let key = "01951c4c-0000-7000-8000-000000000001"
private let status = (bootId: Fixtures.bootId, revision: 42)

@Suite("Control requests")
struct ControlIntentTests {
  @Test func bindsFlapActionsToTheObservedRevision() {
    let intent = ControlIntent(.lock, .duration(.hour1), key: key, status: status)
    #expect(intent.method == "POST")
    #expect(intent.path == "/control/lock")
    #expect(
      intent.body == [
        "idempotencyKey": .string(key), "expectedBootId": .string(Fixtures.bootId), "expectedRevision": .int(42),
        "durationSeconds": .int(3600),
      ])
  }

  @Test func sendsAnExplicitNullForAnIndefiniteOverrideAndDefaultsTo15Minutes() {
    #expect(ControlIntent(.unlock, .duration(.indefinite), key: key, status: status).body["durationSeconds"] == .null)
    #expect(ControlIntent(.lock, .none, key: key, status: status).body["durationSeconds"] == .int(900))
    // The null survives into the JSON body.
    let json = ControlIntent(.unlock, .duration(.indefinite), key: key, status: status).jsonBody
    #expect(json.keys.contains("durationSeconds"))
    #expect(json["durationSeconds"]! == nil)
  }

  @Test func usesDELETEWithABodyToClearAnOverride() {
    let intent = ControlIntent(.clearOverride, .none, key: key, status: status)
    #expect(intent.method == "DELETE")
    #expect(intent.path == "/control/override")
    #expect(intent.body["durationSeconds"] == nil)
  }

  @Test func doesNotBindSettingsToTheFlapRevision() {
    let automation = ControlIntent(.setAutomation, .enabled(false), key: key, status: status)
    #expect(automation.method == "PATCH")
    #expect(automation.path == "/settings/automation")
    #expect(automation.body == ["idempotencyKey": .string(key), "enabled": .bool(false)])
    #expect(ControlIntent(.setCamera, .rotate180(true), key: key, status: nil).body == ["idempotencyKey": .string(key), "rotate180": .bool(true)])
  }

  @Test func omitsTheRevisionPairWhenStatusIsUnknown() {
    let body = ControlIntent(.resetPreyBlock, .none, key: key, status: nil).body
    #expect(body["expectedBootId"] == nil)
    #expect(body["expectedRevision"] == nil)
  }
}

@Suite("Command progress")
struct CommandProgressTests {
  @Test func recognisesTerminalStates() {
    #expect(!Commands.isTerminal(.actuating))
    #expect(!Commands.isTerminal(.waitingForClear))
    #expect(Commands.isTerminal(.confirmed))
    #expect(Commands.tone(.confirmed) == .success)
    #expect(Commands.tone(.expired) == .error)
    #expect(Commands.tone(.pending) == .progress)
  }

  @Test func explainsFailures() throws {
    #expect(Commands.failure(try Fixtures.decodeCommand(["status": "CONFIRMED"])) == nil)
    #expect(
      Commands.failure(try Fixtures.decodeCommand(["status": "FAILED", "failureReason": "superseded"]))
        == LocalizedFailure(.commandFailed, ["reason": "superseded"]))
    #expect(Commands.failure(try Fixtures.decodeCommand(["status": "FAILED"]))?.key == .commandFailedNoReason)
    #expect(Commands.failure(try Fixtures.decodeCommand(["status": "EXPIRED"]))?.key == .commandExpired)
    #expect(Commands.failure(try Fixtures.decodeCommand(["status": "CANCELLED"]))?.key == .commandCancelled)
  }

  @Test func retainsTheRetryKeyOnlyWhenTheOutcomeIsUnknown() {
    #expect(Commands.outcomeUnknown(ApiError(status: 503)))
    #expect(Commands.outcomeUnknown(ApiError(status: 429)))
    #expect(Commands.outcomeUnknown(URLError(.networkConnectionLost)))
    #expect(!Commands.outcomeUnknown(ApiError(status: 409)))
    #expect(!Commands.outcomeUnknown(ApiError(status: 422)))
    #expect(!Commands.outcomeUnknown(LocalizedFailure(.commandPending)))
  }

  @Test func blocksOtherActionsWhileASubmissionOrItsCommandIsInFlight() throws {
    #expect(Commands.isBusy(submitting: true, command: nil, progressUnreadable: false))
    #expect(Commands.isBusy(submitting: false, command: try Fixtures.decodeCommand(["status": "PENDING"]), progressUnreadable: false))
    #expect(Commands.isBusy(submitting: false, command: try Fixtures.decodeCommand(["status": "ACTUATING"]), progressUnreadable: false))
    #expect(Commands.isBusy(submitting: false, command: try Fixtures.decodeCommand(["status": "WAITING_FOR_CLEAR"]), progressUnreadable: false))
  }

  @Test func freesTheScreenOnceTheCommandFinishedOrWhenItsProgressCannotBeRead() throws {
    #expect(!Commands.isBusy(submitting: false, command: nil, progressUnreadable: false))
    #expect(!Commands.isBusy(submitting: false, command: try Fixtures.decodeCommand(["status": "CONFIRMED"]), progressUnreadable: false))
    #expect(!Commands.isBusy(submitting: false, command: try Fixtures.decodeCommand(["status": "FAILED"]), progressUnreadable: false))
    #expect(!Commands.isBusy(submitting: false, command: try Fixtures.decodeCommand(["status": "PENDING"]), progressUnreadable: true))
  }
}

@MainActor
@Suite("Following an admitted command")
struct ControlCommandTests {
  @Test func submitsFollowsAndRefetchesStatusAndSettingsWhenTheCommandFinishes() async throws {
    let exchange = FakeExchange()
    exchange.answer("POST /control/lock", 202, Fixtures.command())
    exchange.answer("GET /control/commands/c1", 200, Fixtures.command(["status": "ACTUATING"]))
    exchange.answer("GET /control/commands/c1", 200, Fixtures.command(["status": "CONFIRMED"]))
    let control = withDependencies {
      $0.continuousClock = ImmediateClock()
      $0.idempotencyKeys = .incrementing
      $0.date = .constant(Date(timeIntervalSince1970: 1))
    } operation: {
      ControlCommand(api: exchange.client(), queries: QueryClient())
    }
    await control.submit(.lock, .duration(.indefinite), status: try Fixtures.decodeStatus())
    #expect(control.busy)
    await control.follower?.value
    #expect(control.command?.status == .confirmed)
    #expect(!control.busy)
    #expect(exchange.routes == ["POST /control/lock", "GET /control/commands/c1", "GET /control/commands/c1"])
    let body = try #require(exchange.recorded.first?.body)
    #expect(body["idempotencyKey"] as? String == "00000000-0000-7000-8000-000000000001")
    #expect(body["durationSeconds"] is NSNull)
    #expect(body["expectedRevision"] as? Int == 42)
    #expect(exchange.recorded.first?.headers["X-Portcullis-Client"] == "ios")
  }

  @Test func keepsTheSameKeyForARetryWhenTheOutcomeIsUnknown() async throws {
    let exchange = FakeExchange()
    exchange.answer("POST /control/unlock", 503, ["detail": "x"])
    let control = withDependencies {
      $0.continuousClock = ImmediateClock()
      $0.idempotencyKeys = .incrementing
      $0.date = .constant(Date(timeIntervalSince1970: 1))
    } operation: {
      ControlCommand(api: exchange.client(), queries: QueryClient())
    }
    await control.submit(.unlock, .duration(.minutes15), status: nil)
    #expect(control.canRetry)
    await control.retry()
    let keys = exchange.recorded.map { $0.body?["idempotencyKey"] as? String }
    #expect(keys.count == 2)
    #expect(keys[0] == keys[1])
  }

  @Test func dropsTheIntentAfterADefiniteRejection() async throws {
    let exchange = FakeExchange()
    exchange.answer("POST /control/lock", 409, ["detail": "x", "code": "REVISION_CONFLICT"])
    let control = withDependencies {
      $0.idempotencyKeys = .incrementing
      $0.date = .constant(Date(timeIntervalSince1970: 1))
    } operation: {
      ControlCommand(api: exchange.client(), queries: QueryClient())
    }
    await control.submit(.lock, status: nil)
    #expect(!control.canRetry)
    #expect((control.error as? ApiError)?.code == "REVISION_CONFLICT")
  }
}
