import Foundation

/// One entry of `claude agents --json`.
public struct AgentEntry: Sendable, Equatable {
  public let id: SessionID
  /// The computer that listed it, or nil for this Mac.
  public let host: String?
  /// Set for background sessions only.
  public let jobID: String?
  public let cwd: String
  public let name: String?
  /// `busy`, `waiting` or `idle` while the process is alive.
  public let status: String?
  /// `working`, `blocked`, `done`, `failed` or `stopped`, for background sessions.
  public let state: String?
  public let waitingFor: String?
  /// When its process started, by the clock of that computer.
  public var startedAt: Date? = nil
  /// False for a background session that Claude still lists although it has ended.
  public var hasProcess = true

  /// The same session just after its prompt was answered, for a list that was read before the answer.
  public var resumed: AgentEntry {
    guard status == "waiting" || state == "blocked" else { return self }
    return AgentEntry(
      id: id, host: host, jobID: jobID, cwd: cwd, name: name, status: "busy", state: jobID == nil ? state : "working",
      waitingFor: nil, startedAt: startedAt, hasProcess: hasProcess)
  }

  /// It works or waits for somebody.
  public var isActive: Bool { HuddleCore.state(of: self).isActive }

  /// Another computer may be broken or worse. The broker goes through all rows for every snapshot, and must not be kept
  /// from the requests here by that.
  static let mostRemote = 200
  private static let longestRemoteText = 1000

  /// Nil when the output is not a JSON array, which means the poll failed. An empty list is a real answer.
  public static func parseList(_ data: Data, host: String? = nil) -> [AgentEntry]? {
    guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return nil }
    let entries = rows.compactMap { $0 as? JSONObject }.compactMap { row -> AgentEntry? in
      // Two computers can have the same process id.
      let process = (row["pid"] as? Int).map { "pid-\($0)" + (host.map { "@" + $0 } ?? "") }
      func text(_ key: String) -> String? {
        row.string(key).map { host == nil ? $0 : String($0.prefix(longestRemoteText)) }
      }
      guard let id = text("sessionId") ?? process else { return nil }
      return AgentEntry(
        id: SessionID(raw: id), host: host, jobID: text("kind") == "background" ? text("id") : nil,
        cwd: text("cwd") ?? "", name: text("name"), status: text("status"), state: text("state"),
        waitingFor: text("waitingFor"),
        startedAt: (row["startedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) },
        hasProcess: row["pid"] != nil || row["status"] != nil)
    }
    return host == nil ? entries : oneForEach(entries)
  }

  /// The same session can be open twice, or once more after its background job has ended, and then Claude lists it twice.
  /// One with a process counts before one without, which can be left over from the job, and then the row that needs the
  /// owner most. When there are too many, those that rest go first, and of
  /// them the oldest, which Claude lists first.
  private static func oneForEach(_ entries: [AgentEntry]) -> [AgentEntry] {
    func weight(_ entry: AgentEntry) -> Int {
      if case .waiting = HuddleCore.state(of: entry) { return 3 }
      return entry.isActive ? 2 : entry.hasProcess ? 1 : 0
    }
    func rank(_ entry: AgentEntry) -> (Int, Int) { (entry.hasProcess ? 1 : 0, weight(entry)) }
    var best: [SessionID: Int] = [:]
    for (index, entry) in entries.enumerated() where best[entry.id].map({ rank(entry) >= rank(entries[$0]) }) ?? true {
      best[entry.id] = index
    }
    let kept = best.values.sorted { (weight(entries[$0]), $0) > (weight(entries[$1]), $1) }.prefix(mostRemote)
    return kept.sorted().map { entries[$0] }
  }
}

/// The parts of a Claude Desktop session file that the widget uses.
public struct DesktopEntry: Sendable, Equatable {
  public let localID: String
  public let session: SessionID
  public let title: String?
  public let originCwd: String?

  public static func parse(_ data: Data) -> DesktopEntry? {
    guard let file = parseObject(data), let local = file.string("sessionId"),
      let session = file.string("cliSessionId")
    else { return nil }
    return DesktopEntry(
      localID: local, session: SessionID(raw: session), title: file.string("title"),
      originCwd: file.string("originCwd"))
  }

  /// Desktop accepts this link for `local_` ids only and then shows that session.
  var link: URL? {
    guard localID.wholeMatch(of: /local_[A-Za-z0-9-]{1,64}/) != nil else { return nil }
    return URL(string: "claude://claude.ai/epitaxy/\(localID)")
  }
}

/// Joins the sources into rows, in the order Claude lists them. `requestCwds` gives a session that asks something
/// a row even when Claude's list is missing it. `picture` gets the Desktop room id too, for a session that has one.
///
/// `remote` is what other computers list. A session that is known here as well is one of this Mac, and no request can be
/// about any of the others.
public func mergeSessions(
  agents: [AgentEntry], remote: [AgentEntry] = [], desktop: [SessionID: DesktopEntry],
  transcripts: [SessionID: TranscriptState],
  requests: [PendingRequest], requestCwds: [SessionID: String],
  picture: (_ session: SessionID, _ desktopID: String?, _ projectRoot: String) -> (avatar: AvatarRef, owner: PictureOwner?)
) -> [Session] {
  let openCounts = Dictionary(grouping: requests.filter { $0.phase == .open }, by: \.session).mapValues(\.count)
  var seen: Set<SessionID> = []

  func row(_ id: SessionID, cwd: String, name: String?, agent: AgentEntry?) -> Session? {
    guard seen.insert(id).inserted else { return nil }
    let file = desktop[id]
    let transcript = transcripts[id] ?? TranscriptState()
    let root = projectRoot(of: file?.originCwd ?? cwd)
    let state = openCounts[id].map { .needsAnswer($0) } ?? agent.map(state(of:)) ?? .gone
    let active = state.isActive
    let steps = active ? transcript.steps : transcript.steps.finishedWhenIdle
    let current = steps.steps.first { $0.status == .inProgress }?.text ?? transcript.lastAction

    let kind: SessionKind
    let open: OpenTarget
    if let file {
      kind = .desktop(localID: file.localID)
      open = file.link.map { .deepLink($0) } ?? .none
    } else if let job = agent?.jobID {
      kind = .background(jobID: job)
      // A job of another computer cannot be attached to from here.
      open = agent?.host == nil ? .terminalAttach(jobID: job) : .none
    } else {
      kind = .terminal
      open = .none
    }
    let folder = (root as NSString).lastPathComponent
    let title = [file?.title, name, folder].compactMap(\.self).first { !$0.isEmpty } ?? id.raw
    let shown = picture(id, file?.localID, root)
    return Session(
      id: id, kind: kind, title: title, cwd: cwd, projectRoot: root, state: state,
      nowDoing: active ? current : nil, lastCommand: transcript.lastCommand, steps: steps,
      avatar: shown.avatar, pictureOwner: shown.owner, open: open, host: agent?.host)
  }

  func rows(_ agents: [AgentEntry]) -> [Session] {
    agents.compactMap { row($0.id, cwd: $0.cwd, name: $0.name, agent: $0) }
  }
  let listed = rows(agents)
  let unlisted = requests.filter { !$0.phase.isClosed }.compactMap { request in
    row(request.session, cwd: requestCwds[request.session] ?? "", name: nil, agent: nil)
  }
  return listed + unlisted + rows(remote)
}

private func state(of agent: AgentEntry) -> SessionState {
  switch (agent.status, agent.state) {
  case ("waiting", _): .waiting(agent.waitingFor ?? "input needed")
  case ("busy", _): .working
  // The turn of a background session is over, although nobody has said that its job is.
  case ("idle", "working"): .idle
  case (_, "working"): .working
  case (_, "blocked"): .waiting(agent.waitingFor ?? "input needed")
  case (_, "done"): .done
  case (_, "failed"): .failed
  case (_, "stopped"): .gone
  default: .idle
  }
}
