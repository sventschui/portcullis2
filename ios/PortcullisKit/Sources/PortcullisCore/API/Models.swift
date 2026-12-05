import Foundation
import PortcullisAPI

// Short names for the generated contract types the app uses everywhere.
public typealias AuthInfo = Components.Schemas.AuthInfo
public typealias Session = Components.Schemas.Session
public typealias Status = Components.Schemas.Status
public typealias Command = Components.Schemas.Command
public typealias Settings = Components.Schemas.Settings
public typealias EventSummary = Components.Schemas.Event
public typealias EventDetail = Components.Schemas.EventDetail
public typealias EventPage = Components.Schemas.EventPage
public typealias EventStats = Components.Schemas.EventStats
public typealias DetectionFrame = Components.Schemas.DetectionFrame
public typealias FramePage = Components.Schemas.FramePage
public typealias Detection = Components.Schemas.Detection
public typealias RecordingGap = Components.Schemas.RecordingGap
public typealias User = Components.Schemas.User
public typealias Invite = Components.Schemas.Invite
public typealias InviteInfo = Components.Schemas.InviteInfo

extension AuthInfo {
  /// The caller's session, or nil when signed out.
  public var currentSession: Session? { session?.value1 }
}

extension Status {
  public var currentCommand: Command? { activeCommand?.value1 }
}

extension User: Identifiable {
  public var id: String { value1.id }
  public var username: String { value1.username }
  public var mustChangePassword: Bool { value2.mustChangePassword }
  public var createdAt: Millis? { value2.createdAt }
}

extension Session {
  public var userId: String { user.id }
  public var username: String { user.username }
}

extension EventDetail {
  /// The summary fields every event has.
  public var summary: EventSummary { value1 }
  public var savedFrameCount: Int { value2.savedFrameCount }
  public var detailPruned: Bool { value2.detailPruned }
  public var recordingGaps: [RecordingGap] { value2.recordingGaps }
}

extension EventSummary: Identifiable {}
extension DetectionFrame: Identifiable {}
extension Invite: Identifiable {}
