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
  private struct Entry: Decodable {
    let names: Names?
    init(from decoder: any Decoder) throws { names = try? Names(from: decoder) }
  }

  /// What ssh calls the computer.
  public var host: String
  /// A path there. May start with `~`.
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
    while root.count > 1, root.hasSuffix("/") { root.removeLast() }
    // Below the whole disk there is no folder that all teams have in common.
    // A name that cannot be read costs that name, not the others.
    names = ((try? values.decode([String: Entry].self, forKey: .names)) ?? [:]).compactMapValues(\.names)
    guard isHostName(host), root == "~" || root.hasPrefix("~/") || root.hasPrefix("/") && root != "/", !root.contains(where: \.isNewline) else {
      throw DecodingError.dataCorruptedError(forKey: .root, in: values, debugDescription: "Not a host and a folder")
    }
  }
}

/// What a piece of work came to, as far as it was said.
public enum WorkResult: Sendable, Equatable {
  /// In the words of whoever did it. Usually Markdown.
  case text(String)
  /// A workflow can ask for an answer in a shape of its own. These are its parts, those with the most to read first.
  case fields([Field])

  public struct Field: Sendable, Equatable {
    public enum Value: Sendable, Equatable {
      case text(String)
      case flag(Bool)
      case number(Double)
      /// How many entries a list has.
      case count(Int)
    }
    public let name: String
    public let value: Value
    public init(name: String, value: Value) {
      self.name = name
      self.value = value
    }
  }
}

/// What somebody in a team is doing.
public enum MemberState: Sendable, Equatable {
  case working
  /// At work, but nothing was written for a while. A long command looks like this, and so does one that hangs.
  case quiet(since: Date)
  /// It never ended, and the session that asked for it is gone or no longer waits for it. Or it failed, or was stopped.
  case broken(at: Date)
  case done(at: Date)
  case idle
  /// The records no longer say what they used to.
  case unknown
}

/// The teams of one computer, as they are or, when it stopped answering, as they were.
public struct ControlRoom: Sendable, Equatable {
  /// A picture that the owner has put in place, and when, because another one may take its name.
  public struct Portrait: Sendable, Hashable {
    public let url: URL
    public let modified: Date?
    public init(url: URL, modified: Date? = nil) {
      self.url = url
      self.modified = modified
    }
  }

  /// One piece of work, over or not.
  public struct Work: Sendable, Equatable, Identifiable {
    public let id: String
    /// What Claude calls whoever has it.
    public let type: String
    public let task: String?
    /// `.done` however long ago that was, and `.unknown` when it is more than a day old and nothing says that it ended.
    /// Never `.idle`.
    public let state: MemberState
    /// Who asked for it.
    public let session: SessionID
    /// The name of the folder that session was opened in, when that is not the team's own, where its head is.
    public let folder: String?
    /// Somebody else that the session had asked passed it on. Nothing says who that was.
    public let isPassedOn: Bool
    /// The part of a workflow that it belongs to.
    public let phase: String?
    public let startedAt: Date?
    public let movedAt: Date
    /// The last thing it did, such as "Edit Models.swift". Only while it is not over, and it can come a look later.
    public let action: String?
    /// Nil also while it is not known yet.
    public let result: WorkResult?
    public init(
      id: String, type: String, task: String? = nil, state: MemberState, session: SessionID, folder: String? = nil,
      isPassedOn: Bool = false, phase: String? = nil, startedAt: Date? = nil, movedAt: Date, action: String? = nil,
      result: WorkResult? = nil
    ) {
      self.id = id
      self.type = type
      self.task = task
      self.state = state
      self.session = session
      self.folder = folder
      self.isPassedOn = isPassedOn
      self.phase = phase
      self.startedAt = startedAt
      self.movedAt = movedAt
      self.action = action
      self.result = result
    }
  }

  public struct Member: Sendable, Equatable, Identifiable {
    /// What Claude calls it.
    public let id: String
    public let role: String?
    public let color: String?
    public let state: MemberState
    /// The work that the state is about.
    public let task: String?
    public let picture: Portrait?
    /// Of the last week. What goes on comes first, and then the newest.
    public let work: [Work]
    /// The last week has more than `work` tells, or may have.
    public let leavesOut: Bool
    public init(
      id: String, role: String? = nil, color: String? = nil, state: MemberState = .idle, task: String? = nil, picture: Portrait? = nil,
      work: [Work] = [], leavesOut: Bool = false
    ) {
      self.id = id
      self.role = role
      self.color = color
      self.state = state
      self.task = task
      self.picture = picture
      self.work = work
      self.leavesOut = leavesOut
    }
  }

  /// One piece of work that broke off, with whoever had it. Somebody can lose two at once.
  public struct BrokenWork: Sendable, Equatable, Identifiable {
    public let id: String
    /// As it was then, with only this work. A helper has no role, colour or picture.
    public let member: Member
    public let isHelper: Bool
    public let at: Date
    public init(id: String, member: Member, isHelper: Bool = false, at: Date) {
      self.id = id
      self.member = member
      self.isHelper = isHelper
      self.at = at
    }
  }

  /// Since when a session has waited.
  public struct Wait: Sendable, Equatable {
    public let since: Date
    /// False when it waited already the first time anybody looked. Then it is at least that long.
    public let isExact: Bool
    public init(since: Date, isExact: Bool = true) {
      self.since = since
      self.isExact = isExact
    }
  }

  public struct Team: Sendable, Equatable, Identifiable {
    /// The folder below the root, or `.` for the centre.
    public let id: String
    public let name: String
    /// Nil when the owner gave none.
    public let headName: String?
    public let headPicture: Portrait?
    /// The session that leads the team: one in its own folder, and of several the one that waits, or works, before one
    /// that rests. Nil when none is open.
    public let head: Session?
    /// Every open session in the folder and below it, the head included, and background sessions that ended a short while
    /// ago. The centre also has those that are in no team, so that nobody who waits is left out.
    public let sessions: [Session]
    /// When something was last said in each of them.
    public let movedAt: [SessionID: Date]
    /// Those of them that wait.
    public let waits: [SessionID: Wait]
    public let members: [Member]
    /// What the helpers that are no members do, one entry for each that is not done. Broken ones are only in `broken`.
    public let helpers: [Work]
    /// The newest first. Whoever has finished something since is not in it.
    public let broken: [BrokenWork]
    public init(
      id: String, name: String, headName: String? = nil, headPicture: Portrait? = nil, head: Session? = nil,
      sessions: [Session] = [], movedAt: [SessionID: Date] = [:], waits: [SessionID: Wait] = [:], members: [Member] = [],
      helpers: [Work] = [], broken: [BrokenWork] = []
    ) {
      self.id = id
      self.name = name
      self.headName = headName
      self.headPicture = headPicture
      self.head = head
      self.sessions = sessions
      self.movedAt = movedAt
      self.waits = waits
      self.members = members
      self.helpers = helpers
      self.broken = broken
    }
  }

  public enum Trouble: Sendable, Equatable {
    /// The computer does not answer.
    case unreachable
    /// It answers, but says nothing about the teams that can be read.
    case unreadable
    /// What the owner wrote about the control room into `config.json` cannot be used.
    case settings
    /// Nothing in `config.json` can be read.
    case file
  }

  public let host: String
  /// When this was true. Nil before the first reply.
  public let readAt: Date?
  /// Set when the last look failed. Everything here is then about `readAt`, not about now.
  public var trouble: Trouble?
  public let center: Team
  /// In the order of their folders.
  public let teams: [Team]

  public init(host: String, readAt: Date?, trouble: Trouble? = nil, center: Team, teams: [Team]) {
    self.host = host
    self.readAt = readAt
    self.trouble = trouble
    self.center = center
    self.teams = teams
  }
}

/// How long one may write nothing before it counts as quiet, and how long what has ended is news.
private let quietAfter: TimeInterval = 600
private let newsFor: TimeInterval = 3600
/// How much of the work that is over is told about each member, and the last that was finished when none of it was.
private let mostThatIsOver = 8
/// Two looks further apart than this have not seen everything between them. This Mac slept, or the computer was away.
private let mostBetweenLooks: TimeInterval = 90
/// How far our idea of the other clock can be off. It counts the time that the reply took.
private let clockError: TimeInterval = 10
/// The mark that work has ended can come a moment after its session is free again.
private let settling: TimeInterval = 20

/// What a look has to know about the ones before it.
public struct RoomMemory: Sendable, Equatable {
  /// Work whose session was seen without it, by its id, with the stamp it had. It stays over when that session turns to
  /// something else, until it moves again.
  var over: [String: String] = [:]
  var waits: [SessionID: ControlRoom.Wait] = [:]
  /// When that look was. Nil before the first one.
  var lookedAt: Date?
  public init() {}
}

/// Puts a report and the sessions of the same look together, as they are at `now`. `sessions` holds a row for each of
/// `agents`. `picture` finds the owner's picture of somebody by its name.
///
/// It takes time with everything another computer may send, so nothing that a request waits for may wait for this.
public func controlRoom(
  _ settings: ControlRoomSettings, _ report: TeamReport, agents: [AgentEntry], sessions: [Session], memory: inout RoomMemory,
  now: Date, picture: (String) -> ControlRoom.Portrait?
) -> ControlRoom {
  let listed = Dictionary(agents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
  let before = memory
  memory = RoomMemory()
  memory.lookedAt = now
  let isUnbroken = before.lookedAt.map { (0...mostBetweenLooks).contains(now.timeIntervalSince($0)) } ?? false

  /// Its session still waits for it, as far as the list goes.
  func isExpected(_ record: TeamReport.Record) -> Bool {
    guard before.over[record.id] != record.stamp, let agent = listed[record.session], agent.isActive else { return false }
    // Work does not survive the process that started it, and the same session can be open again in a new one.
    return agent.startedAt.map { $0.addingTimeInterval(report.clockOffset) <= record.movedAt } ?? true
  }

  // Nobody promises that the marks of finished work stay as they are. When several must be over and not one has a mark,
  // the marks have changed, and to call all of them broken would be a false alarm.
  let records = report.center.records + report.folders.flatMap(\.records)
  let unmarked = Set([true, false].filter { kind in
    let same = records.filter { $0.inWorkflow == kind }
    return !same.contains { $0.end != nil } && same.count { !isExpected($0) } >= 3
  })

  func state(_ record: TeamReport.Record) -> MemberState {
    let silence = now.timeIntervalSince(record.movedAt)
    switch record.end {
    case .finished: return silence < newsFor ? .done(at: record.movedAt) : .idle
    case .failed, .stopped: return .broken(at: record.movedAt)
    case nil: break
    }
    let isExpected = isExpected(record)
    if !isExpected { memory.over[record.id] = record.stamp }
    if unmarked.contains(record.inWorkflow) { return isExpected && silence < 60 ? .working : .unknown }
    if isExpected { return silence < quietAfter ? .working : .quiet(since: record.movedAt) }
    return silence < settling ? .working : .broken(at: record.movedAt)
  }

  /// What moved more than a day ago tells only about itself.
  func past(_ record: TeamReport.Record) -> MemberState {
    switch record.end {
    case .finished: .done(at: record.movedAt)
    case .failed, .stopped: .broken(at: record.movedAt)
    case nil: .unknown
    }
  }

  let paths = report.folders.map { report.root + "/" + $0.path }
  let worked = Dictionary(records.map { ($0.session, $0.movedAt) }, uniquingKeysWith: max)
  // The deepest folder around it, or the centre for one that is in no team. A session in a worktree of a team belongs to
  // the team.
  var rooms: [Int?: [Session]] = [:]
  var own: Set<SessionID> = []
  for session in sessions where session.state != .gone {
    guard let agent = listed[session.id] else { continue }
    let place = projectRoot(of: agent.cwd)
    guard place == report.root || place.hasPrefix(report.root + "/") else { continue }
    let waits = if case .waiting = session.state { true } else { false }
    let movedAt = report.movedAt[session.id] ?? .distantPast
    // Background sessions that have ended stay in Claude's list for good. One that waits has not ended, though Claude
    // stops its process after a while and it has none when its computer was started again.
    if !agent.hasProcess, !waits, now.timeIntervalSince(movedAt) > newsFor { continue }
    let folder = deepest(paths, around: place)
    rooms[folder, default: []].append(session)
    if agent.hasProcess, place == folder.map({ paths[$0] }) ?? report.root { own.insert(session.id) }
    if waits {
      // After a gap it is the same wait only when neither the session nor its work has moved on. The owner can have
      // answered meanwhile, and this is the next question.
      let last = max(movedAt, worked[session.id] ?? .distantPast)
      let isSame = isUnbroken || before.lookedAt.map { last <= $0 + clockError } ?? false
      memory.waits[session.id] = (isSame ? before.waits[session.id] : nil) ?? ControlRoom.Wait(since: now, isExact: isUnbroken)
    }
  }

  func team(_ folder: TeamReport.Folder, _ open: [Session]) -> ControlRoom.Team {
    let names = settings.names[folder.path]
    func rank(_ session: Session) -> (Int, TimeInterval) {
      let order = switch session.state {
      case .needsAnswer, .waiting: 0
      case .working: 1
      case .idle, .done, .failed, .gone: 2
      }
      return (order, -(report.movedAt[session.id]?.timeIntervalSince1970 ?? 0))
    }
    let head = open.filter { own.contains($0.id) }.min { rank($0) < rank($1) }

    let records = folder.records.map { (record: $0, state: state($0)) }
    let byType = Dictionary(grouping: records, by: \.record.type)
    let older = Dictionary(grouping: folder.older.map { (record: $0, state: past($0)) }, by: \.record.type)
    /// Whoever is at work counts as that, whatever else it did. Otherwise the last thing it did counts.
    func order(_ state: MemberState) -> Int {
      switch state {
      case .working: 2
      case .quiet: 1
      case .broken, .done, .idle, .unknown: 0
      }
    }
    func work(_ record: TeamReport.Record, _ state: MemberState) -> ControlRoom.Work {
      ControlRoom.Work(
        id: record.id, type: record.type, task: record.task, state: state == .idle ? .done(at: record.movedAt) : state,
        session: record.session, folder: record.folder, isPassedOn: record.isPassedOn, phase: record.phase,
        startedAt: record.startedAt, movedAt: record.movedAt, action: order(state) > 0 ? record.action : nil,
        result: record.end == .finished ? record.result : nil)
    }
    let members = folder.members.map { member in
      let new = byType[member.name] ?? []
      let latest = new.max { (order($0.state), $0.record.movedAt) < (order($1.state), $1.record.movedAt) }
      let over = new.filter { order($0.state) == 0 } + (older[member.name] ?? [])
      let told = over.prefix(mostThatIsOver)
      let finished = told.contains { $0.record.end == .finished } ? nil : over.first { $0.record.end == .finished }
      return ControlRoom.Member(
        id: member.name, role: member.role, color: member.color, state: latest?.state ?? .idle, task: latest?.record.task,
        picture: picture(member.name), work: (new.filter { order($0.state) > 0 } + told + [finished].compactMap(\.self)).map(work),
        leavesOut: over.count > told.count || !report.isWholeWeek)
    }
    let known = Dictionary(members.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let finished = byType.mapValues { $0.filter { $0.record.end == .finished }.map(\.record.movedAt).max() ?? .distantPast }
    let broken = records.compactMap { record, state -> ControlRoom.BrokenWork? in
      guard case .broken(let at) = state, at > finished[record.type] ?? .distantPast else { return nil }
      let member = known[record.type]
      return ControlRoom.BrokenWork(
        id: record.id,
        member: ControlRoom.Member(
          id: record.type, role: member?.role, color: member?.color, state: state, task: record.task, picture: member?.picture,
          work: [work(record, state)]),
        isHelper: member == nil, at: at)
    }
    let helpers = records.filter { known[$0.record.type] == nil }.compactMap { record, state -> ControlRoom.Work? in
      switch state {
      case .working, .quiet, .unknown: work(record, state)
      case .broken, .done, .idle: nil
      }
    }
    let folderName = ((folder.path == "." ? report.root : folder.path) as NSString).lastPathComponent
    let ids = Set(open.map(\.id))
    return ControlRoom.Team(
      id: folder.path, name: names?.team ?? folderName, headName: names?.head,
      headPicture: names?.picture.flatMap(picture), head: head, sessions: open,
      movedAt: report.movedAt.filter { ids.contains($0.key) }, waits: memory.waits.filter { ids.contains($0.key) }, members: members,
      helpers: helpers, broken: broken)
  }

  let center = team(report.center, rooms[nil] ?? [])
  let teams = report.folders.enumerated().map { team($1, rooms[$0] ?? []) }
  return ControlRoom(host: settings.host, readAt: now, center: center, teams: teams)
}
