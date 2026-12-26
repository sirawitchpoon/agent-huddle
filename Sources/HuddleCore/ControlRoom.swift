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
    /// The session that leads the team: one in its own folder, and of several the one that waits, or works, before one
    /// that rests. Nil when none is open.
    public let head: Session?
    /// Every open session in the folder and below it, the head included. The centre also has those that are in no team,
    /// so that nobody who waits is left out.
    public let sessions: [Session]
    /// When something was last written about each of them.
    public let movedAt: [SessionID: Date]
    public let members: [Member]
    /// Helpers at work that are no members.
    public let helpers: Int
    public init(
      id: String, name: String, headName: String? = nil, headPicture: URL? = nil, head: Session? = nil,
      sessions: [Session] = [], movedAt: [SessionID: Date] = [:], members: [Member] = [], helpers: Int = 0
    ) {
      self.id = id
      self.name = name
      self.headName = headName
      self.headPicture = headPicture
      self.head = head
      self.sessions = sessions
      self.movedAt = movedAt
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

  let root = report?.root ?? settings.root
  let folders = (report?.folders ?? []).contains { $0.path == "." } ? report!.folders : [TeamReport.Folder(path: ".")]
  func path(_ folder: TeamReport.Folder) -> String { folder.path == "." ? root : root + "/" + folder.path }
  /// A session in a worktree of the team belongs to the team.
  func place(_ session: Session) -> String { projectRoot(of: listed[session.id]?.cwd ?? session.cwd) }
  let rooms = Dictionary(grouping: sessions.filter { $0.state != .gone }) { session in
    folders.filter { place(session) == path($0) || place(session).hasPrefix(path($0) + "/") }.max { path($0).count < path($1).count }?.path
  }

  func team(_ folder: TeamReport.Folder) -> ControlRoom.Team {
    let names = settings.names[folder.path]
    let open = rooms[folder.path] ?? []
    func rank(_ session: Session) -> Int {
      switch session.state {
      case .needsAnswer, .waiting: 0
      case .working: 1
      case .idle, .done, .failed, .gone: 2
      }
    }
    let head = open.filter { place($0) == path(folder) }
      .min { (rank($0), folder.lastMoved($1)) < (rank($1), folder.lastMoved($0)) }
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
      id: folder.path, name: names?.team ?? (path(folder) as NSString).lastPathComponent, headName: names?.head,
      headPicture: names?.picture.flatMap(picture), head: head, sessions: open,
      movedAt: folder.movedAt.filter { moved in open.contains { $0.id == moved.key } }, members: members,
      helpers: byType.filter { !known.contains($0.key) }.values.joined().count { $0.1 == .working })
  }

  let all = folders.map(team)
  return ControlRoom(
    host: settings.host, readAt: readAt, trouble: trouble, center: all.first { $0.id == "." }!, teams: all.filter { $0.id != "." })
}

extension TeamReport.Folder {
  fileprivate func lastMoved(_ session: Session) -> Date { movedAt[session.id] ?? .distantPast }
}
