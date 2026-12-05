import Dependencies
import Foundation
import PortcullisAPI
import Testing

@testable import PortcullisCore

private func user(_ id: String, _ name: String, mustChange: Bool = true) -> [String: Any] {
  ["id": id, "username": name, "mustChangePassword": mustChange]
}

private func created(_ id: String, _ name: String, password: String = "one-time") -> [String: Any] {
  ["user": user(id, name), "initialPassword": password]
}

private func decodeUser(_ id: String, _ name: String) throws -> User {
  try JSONDecoder().decode(User.self, from: JSONSerialization.data(withJSONObject: user(id, name)))
}

/// An unanswered route throws `URLError`, like a lost response.
@Suite("Adding accounts")
@MainActor
struct AccountCreationTests {
  let exchange = FakeExchange()
  let queries = withDependencies {
    $0.date = .constant(Date(timeIntervalSince1970: 1))
  } operation: {
    QueryClient()
  }

  private func model(typing name: String) -> AccountCreation {
    let model = AccountCreation(api: exchange.client(), queries: queries)
    model.username = name
    return model
  }

  private var posts: Int { exchange.routes.filter { $0 == "POST /users" }.count }

  private func password(_ id: String, _ name: String, _ secret: String = "one-time") -> AccountNotice {
    .created(AccountPassword(userId: id, username: name, password: secret))
  }

  private let notAdded = AccountNotAdded(username: "mia", reason: LocalizedText("users.notAddedBody"))

  @Test func showsThePasswordAndClearsTheField() async {
    exchange.answer("POST /users", 201, created("u1", "mia"))
    let model = model(typing: " mia ")
    await model.add()
    #expect(model.notices == [password("u1", "mia")])
    #expect(model.username.isEmpty)
    #expect(model.notAdded == nil)
    #expect(model.activity == nil)
    #expect(model.announcement?.title.key == "users.initialTitle")
    // The password itself is never spoken.
    #expect(model.announcement?.message.values == ["username": "mia"])
  }

  @Test func keepsTheNameAfterADefiniteRejection() async {
    exchange.answer("POST /users", 409, ["code": "USER_LIMIT_REACHED"])
    let model = model(typing: "mia")
    await model.add()
    #expect(model.username == "mia")
    #expect(model.notices.isEmpty)
    #expect(model.notAdded == AccountNotAdded(username: "mia", reason: LocalizedText("errors.codeUserLimitReached")))
    #expect(model.announcement?.title.key == "users.notAddedTitle")
    #expect(exchange.routes == ["POST /users"])
  }

  @Test func saysNotAddedWhenTheListShowsNoAccountAfterALostResponse() async {
    exchange.answer("GET /users", 200, [Any]())
    let model = model(typing: "mia")
    await model.add()
    #expect(model.username == "mia")
    #expect(model.notices.isEmpty)
    #expect(model.notAdded == notAdded)
  }

  @Test func reportsALostPasswordWithoutReadingTheListAgain() async throws {
    // Only the first list request succeeds: the outcome must not depend on a second one.
    exchange.answer("GET /users", 200, [user("u1", "mia")])
    exchange.answer("GET /users", 503)
    let model = model(typing: "mia")
    await model.add()
    #expect(model.notices == [.lost(try decodeUser("u1", "mia"))])
    #expect(model.username.isEmpty)
    #expect(model.announcement?.title.key == "users.createdUnknownTitle")
  }

  @Test func saysTheOutcomeIsUnknownWhenTheListCannotBeReadEither() async {
    let model = model(typing: "mia")
    await model.add()
    #expect(model.notices == [.unknown(username: "mia")])
    #expect(model.username == "mia")
    #expect(model.notAdded == nil)
    #expect(model.announcement?.title.key == "users.unknownTitle")
  }

  @Test func saysWhyCheckingAgainFailedAndRepeatsTheAnnouncement() async {
    let model = model(typing: "mia")
    await model.add()
    let first = model.announcement?.id
    await model.checkAgain("mia")
    #expect(model.notices == [.unknown(username: "mia", failure: LocalizedText("errors.network"))])
    #expect(model.announcement?.id != first)
    #expect(posts == 1)
  }

  @Test func checkingAgainFindsTheAccount() async throws {
    let model = model(typing: "mia")
    await model.add()
    exchange.answer("GET /users", 200, [user("u1", "mia")])
    await model.checkAgain("mia")
    #expect(model.notices == [.lost(try decodeUser("u1", "mia"))])
    #expect(model.username.isEmpty)
    #expect(posts == 1)
  }

  @Test func checkingAgainFindsNoAccount() async {
    let model = model(typing: "mia")
    await model.add()
    exchange.answer("GET /users", 200, [Any]())
    await model.checkAgain("mia")
    #expect(model.notices.isEmpty)
    #expect(model.notAdded == notAdded)
    #expect(model.username == "mia")
  }

  @Test func checkingAgainKeepsAnotherTypedName() async {
    let model = model(typing: "mia")
    await model.add()
    model.username = "sam"
    exchange.answer("GET /users", 200, [user("u1", "mia")])
    await model.checkAgain("mia")
    #expect(model.username == "sam")
  }

  @Test func addingAgainWhileUnknownChecksBeforeSending() async {
    let model = model(typing: "mia")
    await model.add()
    await model.add()
    #expect(posts == 1)
    #expect(model.notices == [.unknown(username: "mia", failure: LocalizedText("errors.network"))])
  }

  @Test func addingAgainWhileUnknownShowsAnAccountThatExistsInsteadOfSending() async throws {
    let model = model(typing: "mia")
    await model.add()
    exchange.answer("GET /users", 200, [user("u1", "mia")])
    await model.add()
    #expect(posts == 1)
    #expect(model.notices == [.lost(try decodeUser("u1", "mia"))])
  }

  @Test func addingAgainWhileUnknownSendsOnceTheAccountIsKnownToBeMissing() async {
    let model = model(typing: "mia")
    await model.add()
    exchange.answer("GET /users", 200, [Any]())
    exchange.answer("POST /users", 201, created("u1", "mia"))
    await model.add()
    #expect(posts == 2)
    #expect(model.notices == [password("u1", "mia")])
    #expect(model.notAdded == nil)
  }

  @Test func treatsTakenAfterAnUnansweredRequestAsALostPassword() async throws {
    // The first request goes through only after the list was read.
    exchange.answer("GET /users", 200, [Any]())
    exchange.answer("GET /users", 200, [user("u1", "mia")])
    let model = model(typing: "mia")
    await model.add()
    #expect(model.notAdded == notAdded)
    exchange.answer("POST /users", 409, ["code": "USERNAME_TAKEN"])
    await model.add()
    #expect(model.notices == [.lost(try decodeUser("u1", "mia"))])
    #expect(model.notAdded == nil)
  }

  @Test func callsAnAccountThatWasListedBeforeTaken() async throws {
    queries.setData(AccountCreation.queryKey, [try decodeUser("u1", "mia")])
    exchange.answer("GET /users", 200, [user("u1", "mia")])
    let model = model(typing: "mia")
    await model.add()
    #expect(model.notices.isEmpty)
    #expect(model.notAdded?.reason.key == "errors.codeUsernameTaken")
    #expect(model.username == "mia")
  }

  @Test func aLoadedListSettlesAnUnknownOutcome() async throws {
    let model = model(typing: "mia")
    await model.add()
    model.accountsLoaded([])
    #expect(model.notices == [.unknown(username: "mia")])
    let mia = try decodeUser("u1", "mia")
    model.accountsLoaded([mia])
    #expect(model.notices == [.lost(mia)])
  }

  @Test func aLaterSuccessKeepsEarlierPasswords() async {
    exchange.answer("POST /users", 201, created("u1", "mia", password: "first"))
    exchange.answer("POST /users", 201, created("u2", "sam", password: "second"))
    let model = model(typing: "mia")
    await model.add()
    model.username = "sam"
    await model.add()
    #expect(model.notices == [password("u2", "sam", "second"), password("u1", "mia", "first")])
    model.dismissPassword(userId: "u2")
    #expect(model.notices == [password("u1", "mia", "first")])
  }

  @Test func addingTheSameNameAgainKeepsItsPassword() async {
    exchange.answer("POST /users", 201, created("u1", "mia"))
    exchange.answer("POST /users", 409, ["code": "USERNAME_TAKEN"])
    let model = model(typing: "mia")
    await model.add()
    model.username = "mia"
    await model.add()
    #expect(model.notices == [password("u1", "mia")])
    #expect(model.notAdded?.reason.key == "errors.codeUsernameTaken")
  }

  @Test func aLaterSuccessSettlesWhatWasUnknown() async {
    let model = model(typing: "mia")
    await model.add()
    exchange.answer("POST /users", 201, created("u2", "sam"))
    exchange.answer("GET /users", 200, [user("u2", "sam")])
    model.username = "sam"
    await model.add()
    #expect(model.notices == [password("u2", "sam")])
    #expect(model.notAdded == notAdded)
    #expect(model.announcement?.title.key == "users.initialTitle")
  }

  @Test func editingTheNameAndALaterSuccessDismissAFailure() async {
    exchange.answer("POST /users", 503)
    exchange.answer("POST /users", 201, created("u1", "mia"))
    let model = model(typing: "mia")
    await model.add()
    #expect(model.notAdded?.reason.key == "errors.unavailable")
    model.username = "mi"
    #expect(model.notAdded == nil)
    model.username = "mia"
    await model.add()
    #expect(model.notAdded == nil)
  }

  @Test func aRepeatTapWhileAddingSendsOnce() async {
    exchange.answer("POST /users", 201, created("u1", "mia"))
    let model = model(typing: "mia")
    async let first: Void = model.add()
    async let second: Void = model.add()
    _ = await (first, second)
    #expect(posts == 1)
    #expect(model.notices == [password("u1", "mia")])
  }

  @Test func replacesAnAccountWhosePasswordWasLost() async throws {
    exchange.answer("DELETE /users/u1", 204)
    exchange.answer("POST /users", 201, created("u2", "mia"))
    let model = model(typing: "")
    await model.recreate(try decodeUser("u1", "mia"))
    #expect(model.notices == [password("u2", "mia")])
    #expect(exchange.routes == ["DELETE /users/u1", "POST /users"])
  }

  @Test func keepsTheLostNoticeWhenDeletingFails() async throws {
    let mia = try decodeUser("u1", "mia")
    let model = model(typing: "")
    await model.recreate(mia)
    #expect(model.notices == [.lost(mia, failure: LocalizedText("errors.network"))])
    #expect(posts == 0)
  }

  @Test func carriesOnWhenTheAccountIsAlreadyDeleted() async throws {
    exchange.answer("DELETE /users/u1", 404)
    exchange.answer("POST /users", 201, created("u2", "mia"))
    let model = model(typing: "")
    await model.recreate(try decodeUser("u1", "mia"))
    #expect(model.notices == [password("u2", "mia")])
  }

  @Test func offersTheNameAgainWhenReplacingDeletedButDidNotCreate() async throws {
    exchange.answer("DELETE /users/u1", 204)
    exchange.answer("POST /users", 503)
    let model = model(typing: "")
    await model.recreate(try decodeUser("u1", "mia"))
    #expect(model.notices.isEmpty)
    #expect(model.username == "mia")
    #expect(model.notAdded?.reason.key == "errors.unavailable")
  }

  @Test func saysUnknownWhenReplacingLosesTheAnswer() async throws {
    exchange.answer("DELETE /users/u1", 204)
    let model = model(typing: "")
    await model.recreate(try decodeUser("u1", "mia"))
    #expect(model.notices == [.unknown(username: "mia")])
  }

  @Test func deletingAnAccountEndsItsNotices() async throws {
    exchange.answer("GET /users", 200, [user("u1", "mia")])
    let model = model(typing: "mia")
    await model.add()
    model.accountDeleted(try decodeUser("u1", "mia"))
    #expect(model.notices.isEmpty)
  }
}
