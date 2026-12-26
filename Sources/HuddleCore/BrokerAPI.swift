import Foundation

public struct Snapshot: Sendable, Equatable {
  public var revision: UInt64
  public var sessions: [Session]
  /// Live requests, plus closed ones for a short while so a row can say how it ended.
  public var requests: [PendingRequest]
  public var look: AppLook
  /// Shown for projects without a picture of their own. Nil means their initials.
  public var defaultPicture: Picture?
  /// By name, in the order Finder has.
  public var library: [LibraryPicture]
  public var usage: PlanUsage?
  /// The other computers that can be switched on, and those that are.
  public var hosts: [RemoteHost]
  /// Nil when the owner has set none up.
  public var controlRoom: ControlRoom?

  public init(
    revision: UInt64 = 0, sessions: [Session] = [], requests: [PendingRequest] = [], look: AppLook = AppLook(),
    defaultPicture: Picture? = nil, library: [LibraryPicture] = [], usage: PlanUsage? = nil,
    hosts: [RemoteHost] = [], controlRoom: ControlRoom? = nil
  ) {
    self.revision = revision
    self.sessions = sessions
    self.requests = requests
    self.look = look
    self.defaultPicture = defaultPicture
    self.library = library
    self.usage = usage
    self.hosts = hosts
    self.controlRoom = controlRoom
  }

  public static let empty = Snapshot()
}

/// A picture the owner keeps at hand to choose from.
public struct LibraryPicture: Sendable, Equatable, Identifiable {
  /// The file name without its extension.
  public let name: String
  public let url: URL
  public var id: URL { url }
  public init(name: String, url: URL) {
    self.name = name
    self.url = url
  }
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
  /// Nil takes the picture away from its owner.
  func setAvatar(_ picture: Picture?, for owner: PictureOwner) async throws
  func setLook(_ look: AppLook) async throws
  /// Copies the image into the library and gives its place there, which is the one it had if it was in there already.
  func addToLibrary(_ image: URL) async throws -> URL
  /// Moves it to the Trash. Sessions that show it keep their picture.
  func removeFromLibrary(_ picture: URL) async throws
  /// Shows the sessions of another computer as well, or no longer.
  func setHost(_ name: String, on: Bool) async throws
  /// Somebody looks at the control room now, or no longer. It is read more often meanwhile.
  func setRoomOpen(_ open: Bool) async
}
