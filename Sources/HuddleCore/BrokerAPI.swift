import Foundation

public struct Snapshot: Sendable, Equatable {
  public var revision: UInt64
  public var sessions: [Session]
  /// Live requests, plus closed ones for a short while so a row can say how it ended.
  public var requests: [PendingRequest]
  public var look: AppLook
  /// Shown for projects without a picture of their own. Nil means their initials.
  public var defaultPicture: AvatarRef?
  public var usage: PlanUsage?

  public init(
    revision: UInt64 = 0, sessions: [Session] = [], requests: [PendingRequest] = [], look: AppLook = AppLook(),
    defaultPicture: AvatarRef? = nil, usage: PlanUsage? = nil
  ) {
    self.revision = revision
    self.sessions = sessions
    self.requests = requests
    self.look = look
    self.defaultPicture = defaultPicture
    self.usage = usage
  }

  public static let empty = Snapshot()
}

public enum AnswerResult: Sendable, Equatable {
  /// The decision was handed to the hook. Claude still ignores it if its own prompt was answered first.
  case sent
  case alreadyClosed(PendingRequest.Phase)
  case digestMismatch
  case tooSoon
  case notAnswerable
}

/// What a user interface may do. The Mac app uses it now, a phone gateway could later.
public protocol HuddleBroker: Sendable {
  /// Full state each time. A slow reader sees only the latest.
  func snapshots() -> AsyncStream<Snapshot>
  func answer(_ id: RequestID, _ decision: Decision, seenDigest: String) async -> AnswerResult
  /// Lets go of the request. Claude's own prompt stays.
  func dismiss(_ id: RequestID) async
  /// A nil image clears the picture. A nil folder means projects without a picture of their own.
  func setAvatar(_ image: URL?, crop: AvatarCrop, forFolder folder: String?) async throws
  func setLook(_ look: AppLook) async throws
}
