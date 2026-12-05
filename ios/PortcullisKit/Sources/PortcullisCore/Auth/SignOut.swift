import Foundation

public enum SignOut {
  /// Signs out of the server, then of this phone. Removing the push registration is best effort:
  /// it must never keep the user signed in. A 401 from logout means the server already ended the
  /// session, which is the goal. Only a network failure or 5xx is thrown, so the caller can offer
  /// "sign out on this phone only".
  @MainActor
  public static func perform(
    mustChangePassword: Bool,
    unregister: () async throws -> Void,
    markUnregisterPending: () -> Void,
    logout: () async throws -> Void,
    endLocalSession: () async -> Void
  ) async throws {
    // A restricted (must-change-password) session has no device registration to remove.
    if !mustChangePassword {
      do {
        try await unregister()
      } catch {
        markUnregisterPending()
      }
    }
    do {
      try await logout()
    } catch let error as ApiError where error.status == 401 {
      // Already signed out on the server.
    }
    await endLocalSession()
  }
}
