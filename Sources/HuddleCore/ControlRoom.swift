import Foundation

/// Which folder of which computer holds the teams. Set by hand in `config.json`, because the names are the owner's own.
public struct ControlRoomSettings: Codable, Sendable, Equatable {
  public struct Names: Codable, Sendable, Equatable {
    public var team: String?
    /// Who leads it.
    public var head: String?
    /// The name of a picture in the folder `people`, without its extension.
    public var picture: String?
    public init(team: String? = nil, head: String? = nil, picture: String? = nil) {
      self.team = team
      self.head = head
      self.picture = picture
    }
  }
  /// What ssh calls the computer.
  public var host: String
  /// A path there. May start with `~/`.
  public var root: String
  /// Nicer names, by the folder below the root. `.` stands for the root. A team without any goes by its folder.
  public var names: [String: Names]

  public init(host: String, root: String, names: [String: Names] = [:]) {
    self.host = host
    self.root = root
    self.names = names
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    host = try values.decode(String.self, forKey: .host)
    root = try values.decode(String.self, forKey: .root)
    names = (try? values.decode([String: Names].self, forKey: .names)) ?? [:]
    guard isHostName(host), root.hasPrefix("/") || root.hasPrefix("~/"), !root.contains(where: \.isNewline) else {
      throw DecodingError.dataCorruptedError(forKey: .root, in: values, debugDescription: "Not a host and a folder")
    }
  }
}

/// What somebody in a team is doing.
public enum MemberState: Sendable, Equatable {
  case working
  /// At work, but nothing was written for a while. A long command looks like this, and so does one that hangs.
  case quiet(since: Date)
  /// It never ended, and the session that asked for it is gone or no longer waits for it.
  case broken(at: Date)
  case done(at: Date)
  case idle
  /// The records no longer say what they used to.
  case unknown
}

/// The teams of one computer, as they are or, when it stopped answering, as they were.
public struct ControlRoom: Sendable, Equatable {
  public struct Member: Sendable, Equatable, Identifiable {
    /// What Claude calls it.
    public let id: String
    public let role: String?
    public let color: String?
    public let state: MemberState
    /// The work that the state is about.
    public let task: String?
    public let picture: URL?
    public init(
      id: String, role: String? = nil, color: String? = nil, state: MemberState = .idle, task: String? = nil, picture: URL? = nil
    ) {
      self.id = id
      self.role = role
      self.color = color
      self.state = state
      self.task = task
      self.picture = picture
    }
  }

  public struct Team: Sendable, Equatable, Identifiable {
    /// The folder below the root, or `.` for the centre.
    public let id: String
    public let name: String
    /// Nil when the owner gave none.
    public let headName: String?
    public let headPicture: URL?
    /// The session that leads the team: the one that waits, or works, before one that rests. Nil when none is open.
    public let head: Session?
    /// How many more sessions are open in the same folder.
    public let moreSessions: Int
    /// When a head that rests now last wrote something. It may have ended its turn with a question.
    public let turnEndedAt: Date?
    public let members: [Member]
    /// Helpers at work that are no members.
    public let helpers: Int
    public init(
      id: String, name: String, headName: String? = nil, headPicture: URL? = nil, head: Session? = nil,
      moreSessions: Int = 0, turnEndedAt: Date? = nil, members: [Member] = [], helpers: Int = 0
    ) {
      self.id = id
      self.name = name
      self.headName = headName
      self.headPicture = headPicture
      self.head = head
      self.moreSessions = moreSessions
      self.turnEndedAt = turnEndedAt
      self.members = members
      self.helpers = helpers
    }
  }

  public enum Trouble: Sendable, Equatable {
    /// The computer does not answer.
    case unreachable
    /// It answers, but says nothing about the teams that can be read.
    case unreadable
  }

  public let host: String
  /// When this was true. Nil before the first reply.
  public let readAt: Date?
  /// Set when the last look failed. Everything here is then about `readAt`, not about now.
  public let trouble: Trouble?
  public let center: Team
  /// In the order of their folders, so that each keeps its place whatever happens in it.
  public let teams: [Team]

  public init(host: String, readAt: Date?, trouble: Trouble? = nil, center: Team, teams: [Team]) {
    self.host = host
    self.readAt = readAt
    self.trouble = trouble
    self.center = center
    self.teams = teams
  }
}

/// How long one may write nothing before it counts as quiet, and how long finished work is news.
private let quietAfter: TimeInterval = 600
private let newsFor: TimeInterval = 3600
/// The mark that work has ended can come a moment after its session is free again.
private let settling: TimeInterval = 20

/// Puts a report and the sessions of the same look together. `sessions` holds a row for each of `agents`. `picture` finds
/// the owner's picture of somebody by its name.
public func controlRoom(
  _ settings: ControlRoomSettings, _ report: TeamReport?, agents: [AgentEntry], sessions: [Session], readAt: Date?,
  trouble: ControlRoom.Trouble?, now: Date, picture: (String) -> URL?
) -> ControlRoom {
  let listed = Dictionary(agents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
  /// Its session still waits for it, as far as the list goes.
  func isExpected(_ record: TeamReport.Record) -> Bool {
    guard let agent = listed[record.session], agent.isActive else { return false }
    // Work does not survive the process that started it, and the same session can be open again in a new one.
    return agent.startedAt.map { $0.addingTimeInterval(report?.clockOffset ?? 0) <= record.movedAt } ?? true
  }

  // Nobody promises that the marks of finished work stay as they are. When not one of several that must be over has one,
  // the marks have changed, and to call all of them broken would be a false alarm.
  let over = report?.folders.flatMap(\.records).filter { !isExpected($0) } ?? []
  let unmarked = Set([true, false].filter { kind in
    let same = over.filter { $0.inWorkflow == kind }
    return same.count >= 3 && !same.contains(where: \.isFinished)
  })

  func state(_ record: TeamReport.Record) -> MemberState {
    let silence = now.timeIntervalSince(record.movedAt)
    if record.isFinished { return silence < newsFor ? .done(at: record.movedAt) : .idle }
    if unmarked.contains(record.inWorkflow) { return .unknown }
    if isExpected(record) { return silence < quietAfter ? .working : .quiet(since: record.movedAt) }
    return silence < settling ? .working : .broken(at: record.movedAt)
  }

  func team(_ folder: TeamReport.Folder, root: String) -> ControlRoom.Team {
    let isCenter = folder.path == "."
    let names = settings.names[folder.path]
    let path = isCenter ? root : root + "/" + folder.path
    // A session in a worktree of the team belongs to the team.
    let open = sessions.filter { projectRoot(of: listed[$0.id]?.cwd ?? $0.cwd) == path && $0.state != .gone }
    func rank(_ session: Session) -> Int {
      switch session.state {
      case .needsAnswer, .waiting: 0
      case .working: 1
      case .idle, .done, .failed, .gone: 2
      }
    }
    let head = open.min { (rank($0), folder.lastMoved($1)) < (rank($1), folder.lastMoved($0)) }
    let byType = Dictionary(grouping: folder.records.map { ($0, state($0)) }, by: \.0.type)
    let members = folder.members.map { member in
      // One at work wins over the others. Otherwise the last thing it did counts.
      let latest = byType[member.name]?.max { ($0.1 == .working ? 1 : 0, $0.0.movedAt) < ($1.1 == .working ? 1 : 0, $1.0.movedAt) }
      return ControlRoom.Member(
        id: member.name, role: member.role, color: member.color, state: latest?.1 ?? .idle, task: latest?.0.task,
        picture: picture(member.name))
    }
    let known = Set(folder.members.map(\.name))
    return ControlRoom.Team(
      id: folder.path, name: names?.team ?? (path as NSString).lastPathComponent, headName: names?.head,
      headPicture: names?.picture.flatMap(picture), head: head, moreSessions: max(0, open.count - 1),
      turnEndedAt: head.flatMap { $0.state.isActive ? nil : folder.movedAt[$0.id] }, members: members,
      helpers: byType.filter { !known.contains($0.key) }.values.joined().count { $0.1 == .working })
  }

  let root = report?.root ?? settings.root
  let center = report?.folders.first { $0.path == "." } ?? TeamReport.Folder(path: ".")
  return ControlRoom(
    host: settings.host, readAt: readAt, trouble: trouble, center: team(center, root: root),
    teams: report?.folders.filter { $0.path != "." }.map { team($0, root: root) } ?? [])
}

extension TeamReport.Folder {
  fileprivate func lastMoved(_ session: Session) -> Date { movedAt[session.id] ?? .distantPast }
}
