import Foundation

/// What the home card claims about protection. Only a validated physical actuator with fresh
/// vision, automatic mode and no override counts as protected; detection never implies a block.
public struct ProtectionPresentation: Equatable, Sendable {
  /// Key under `status.title`.
  public let title: String
  /// Key under `status.eyebrow`.
  public let eyebrow: String
  public let isProtected: Bool

  public init(_ status: Status) {
    let title = Self.physicalTitle(status)
    func result(_ eyebrow: String, _ isProtected: Bool = false) -> (String, Bool) { (eyebrow, isProtected) }
    let (eyebrow, isProtected): (String, Bool) = {
      guard let mode = status.actuatorMode else { return result("actuatorUnknown") }
      if mode == .logging { return result("logging") }
      if status.emergencyStopLatched { return result("emergencyStop") }
      if status.physicalState == .fault || status.physicalState == .unknown { return result("needsAttention") }
      if status.daemonStatus != .ready && status.daemonStatus != .degraded { return result("notReady") }
      if status.manualOverride == .forceUnlock { return result("manualUnlock") }
      if status.manualOverride == .forceLock { return result("manualLock", status.physicalState == .locked) }
      if status.camera != .online { return result("cameraNotReady") }
      if status.inference?.fresh != true { return result("visionStale") }
      if status.timing?.physicalTimingValidated != true { return result("timingNotValidated") }
      if status.automationMode != .automatic { return result("monitoring") }
      return result("protected", true)
    }()
    self.title = title
    self.eyebrow = eyebrow
    self.isProtected = isProtected
  }

  static func physicalTitle(_ status: Status) -> String {
    let simulated = status.actuatorMode == .logging
    switch status.physicalState {
    case .locked: return simulated ? "lockedSimulated" : "locked"
    case .unlocked: return simulated ? "unlockedSimulated" : "unlocked"
    case .locking: return simulated ? "lockingSimulated" : "locking"
    case .unlocking: return simulated ? "unlockingSimulated" : "unlocking"
    case .fault: return "fault"
    case .unknown: return "unknown"
    }
  }
}
