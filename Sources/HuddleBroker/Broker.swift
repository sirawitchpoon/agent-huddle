import Foundation
import HuddleCore

/// Holds every open request and the session list. The app calls `start()` once and `stop()` before it quits.
public actor Broker: HuddleBroker {
  public struct Options: Sendable {
    /// How long a new request refuses answers, so a click meant for something else cannot approve it.
    public var armDelay: TimeInterval = 0.5
    /// A little under the hook's own 3590 s, so the broker lets go first and never answers a hook that has left.
    public var deadline: TimeInterval = 3570
    /// Claude writes the tool call to its transcript up to about 0.1 s after it starts the hook.
    public var matchGrace: TimeInterval = 4
    /// How long a closed request stays in the snapshot.
    public var closedRetention: TimeInterval = 60
    public var busyPoll: TimeInterval = 10
    public var idlePoll: TimeInterval = 30
    /// How long the sessions of another computer stay after its last reply. A stale "working" is worse than none.
    public var hostRetention: TimeInterval = 60
    /// How soon a computer that failed is tried again while somebody looks at its control room.
    public var roomRetry: TimeInterval = 15
    /// How long one look at another computer may take.
    public var hostPatience: TimeInterval = 10
    public init() {}
  }

  private struct Entry {
    var request: PendingRequest
    let hook: HookInput
    let arrivedAt: Date
    /// False until a prompt that a person can see is known to exist. Until then nothing is shown.
    var placed = false
    var missedWaits = 0
    var closedAt: Date?
    /// The card appears a little before the hook reaches us. Results older than this belong to an earlier, equal call.
    var since: Date { arrivedAt.addingTimeInterval(-0.5) }
  }

  /// Another computer that is switched on, and what it last said.
  private struct Other {
    let poller: HostPoller
    let task: Task<Void, Never>?
    var contact = RemoteHost.Contact.never
    /// By a clock that goes on while this Mac sleeps and that nobody sets.
    var heardAt: ContinuousClock.Instant?
    var agents: [AgentEntry] = []
    var desktop: [SessionID: DesktopEntry] = [:]
    var transcripts: [SessionID: TranscriptState] = [:]
    /// From the last look that brought the teams.
    var room: ControlRoom?
    var roomAt = ContinuousClock.now
    var memory = RoomMemory()
    var unreadableRecords = 0
    var teamsAreMissing = false
  }

  private let paths: Paths
  private let options: Options
  private let server: HookSocketServer
  private let poller: AgentsPoller
  private let desktopIndex: DesktopSessionIndex
  /// An index of its own for the sessions of other computers. One that Desktop does not know makes it read hundreds of
  /// files once, and a request here must not wait for that.
  private let otherDesktopIndex: DesktopSessionIndex
  private let tailer: TranscriptTailer
  private let gate: GateLog?
  private var avatars: AvatarStore
  private var library: PictureLibrary

  private var entries: [RequestID: Entry] = [:]
  private var agents: [AgentEntry] = []
  private var desktop: [SessionID: DesktopEntry] = [:]
  private var transcripts: [SessionID: TranscriptState] = [:]
  /// By host name. Kept apart from the sessions of this Mac, which are the only ones that a request can be about.
  private var others: [String: Other] = [:]
  private var hostNames: [String] = []
  private var roomIsOpen = false
  private var usage: PlanUsage?
  private var usageModified: Date?
  private var snapshot = Snapshot.empty
  private var listeners: [UUID: AsyncStream<Snapshot>.Continuation] = [:]
  private var tasks: [Task<Void, Never>] = []
  private var nextPoll = Date.distantPast
  private var pollsStarted = 0
  private var lastPollApplied = 0
  /// When the last prompt of a session was answered. A list read before that still calls the session waiting.
  private var answeredAt: [SessionID: Date] = [:]

  public init(paths: Paths = Paths(), options: Options = Options()) {
    self.paths = paths
    self.options = options
    server = HookSocketServer(path: paths.socket.path)
    poller = AgentsPoller(paths: paths)
    desktopIndex = DesktopSessionIndex(folder: paths.desktopSessions)
    otherDesktopIndex = DesktopSessionIndex(folder: paths.desktopSessions)
    tailer = TranscriptTailer(claudeConfig: paths.claudeConfig)
    avatars = AvatarStore(paths: paths)
    gate = avatars.config.gateLog.map(GateLog.init)
    library = PictureLibrary(folder: paths.library)
    snapshot = Snapshot(look: avatars.look, defaultPicture: avatars.defaultPicture, library: library.pictures)
  }

  // MARK: Life cycle

  /// Opens the socket and starts watching. Throws `SocketError.alreadyRunning` when another copy is open.
  public func start() async throws {
    guard tasks.isEmpty else { return }
    try createPrivateFolder(paths.socket.deletingLastPathComponent())
    try server.start()
    // Made here, so that the owner finds it in Finder before the first picture is in it.
    try? library.create()
    if avatars.config.controlRoom != nil { try? createPrivateFolder(paths.people) }
    tasks = [
      Task { [events = server.events] in
        for await event in events { self.handle(event) }
      },
      Task {
        while !Task.isCancelled {
          await self.tick()
          try? await Task.sleep(for: .seconds(1))
        }
      },
    ]
    watchHosts()
  }

  /// Lets go of every open request, so Claude's own prompts stay in charge, and removes the socket.
  public func stop() async {
    for id in entries.keys { apply(.brokerStopping, to: id) }
    server.stop()
    tasks.forEach { $0.cancel() }
    tasks = []
    others.values.forEach { $0.task?.cancel() }
    others = [:]
    publish()
    listeners.values.forEach { $0.finish() }
    listeners = [:]
  }

  /// One look at the sessions without opening the socket.
  public func list() async -> [Session] {
    for name in avatars.config.hosts { others[name] = Other(poller: poller(for: name), task: nil) }
    await withTaskGroup { group in
      for (name, other) in others {
        group.addTask {
          // The first look finds the sessions, the second one reads what they do.
          if await self.look(at: name, with: other.poller, teams: false), await other.poller.missesTranscripts {
            _ = await self.look(at: name, with: other.poller, teams: false)
          }
        }
      }
    }
    await poll()
    await readTranscripts()
    publish()
    return snapshot.sessions
  }

  /// The teams without opening the socket. Nil when the owner has set up no control room. The first look finds the work
  /// and the second one reads what came of all of it. There are no more, because the app may be looking as well, and some
  /// servers turn away whoever comes too often.
  public func teams(withResults: Bool = true) async -> (room: ControlRoom, unreadable: Int)? {
    guard let host = avatars.config.controlRoom?.host else { return room().map { ($0, 0) } }
    let poller = poller(for: host)
    others[host] = Other(poller: poller, task: nil)
    func found() -> (room: ControlRoom, unreadable: Int)? { room().map { ($0, others[host]?.unreadableRecords ?? 0) } }
    _ = await look(at: host, with: poller)
    let first = found()
    guard withResults, first?.room.trouble == nil, await poller.missesDetails else { return first }
    _ = await look(at: host, with: poller, most: .max)
    let second = found()
    // What the first one has brought must not be lost with this one.
    return second?.room.trouble == nil ? second : first
  }

  /// How well each source can be read. Counts only: the sources hold private work.
  public struct Diagnosis: Sendable {
    /// Nil when `claude agents --json` gave nothing usable.
    public let sessions: Int?
    public let desktopFiles, desktopMatches, transcripts, transcriptsWithCalls: Int
    public let brokerRunning: Bool
    /// Nil without a gate log in the settings, false when it cannot be read.
    public let gateLogReadable: Bool?
    /// The computers that are switched on. A count is nil when one does not answer or has no `claude`.
    public let hosts: [(name: String, sessions: Int?)]
  }

  public func diagnose() async -> Diagnosis {
    let listed = await poller.poll()
    let ids = (listed ?? []).map(\.id)
    let states = await tailer.read(ids)
    var hosts: [(name: String, sessions: Int?)] = []
    for name in avatars.config.hosts {
      hosts.append((name, await poller(for: name).look()?.agents.count))
    }
    return Diagnosis(
      sessions: listed?.count, desktopFiles: await desktopIndex.fileCount(),
      desktopMatches: await desktopIndex.find(Set(ids)).count, transcripts: states.count,
      transcriptsWithCalls: states.values.count { $0.hasToolCalls }, brokerRunning: connectsTo(paths.socket.path),
      gateLogReadable: gate.map { FileManager.default.isReadableFile(atPath: $0.file.path) }
        ?? (avatars.config.gateLogIsUnusable ? false : nil),
      hosts: hosts)
  }

  // MARK: HuddleBroker

  public nonisolated func snapshots() -> AsyncStream<Snapshot> {
    let (stream, continuation) = AsyncStream<Snapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let key = UUID()
    continuation.onTermination = { _ in Task { await self.removeListener(key) } }
    Task { await self.addListener(key, continuation) }
    return stream
  }

  public func answer(_ id: RequestID, _ decision: Decision, seenDigest: String) async -> AnswerResult {
    guard let entry = entries[id], entry.placed else { return .notAnswerable }
    // Claude's own prompt may have been answered a moment ago. Look once more before writing.
    if entry.request.phase == .open { await readTranscript(for: id) }
    let result = apply(.answer(decision, digest: seenDigest), to: id) ?? .notAnswerable
    publish()
    return result
  }

  public func dismiss(_ id: RequestID) async {
    apply(.dismiss, to: id)
    publish()
  }

  public func setAvatar(_ picture: Picture?, for owner: PictureOwner) async throws {
    let desktopID = if case .session(let session) = owner { room(of: session)?.localID } else { String?.none }
    try avatars.set(picture, for: owner, desktopID: desktopID)
    publish()
  }

  public func setLook(_ look: AppLook) async throws {
    try avatars.set(look)
    publish()
  }

  public func addToLibrary(_ image: URL) async throws -> URL {
    let copy = try library.add(image)
    publish()
    return copy
  }

  public func removeFromLibrary(_ picture: URL) async throws {
    // Also when it fails, because then the owner may have moved the file in Finder.
    defer { publish() }
    try library.remove(picture)
  }

  public func setHost(_ name: String, on: Bool) async throws {
    try avatars.setHost(name, on: on)
    if !tasks.isEmpty { watchHosts() }
    publish()
  }

  public func setRoomOpen(_ open: Bool) async { roomIsOpen = open }

  // MARK: Requests

  private func handle(_ event: HookSocketServer.Event) {
    switch event {
    case .closed(let id):
      apply(.peerClosed, to: id)
      publish()
    case .request(let id, let data):
      guard let hook = HookCodec.decode(data) else { return server.close(id) }
      let now = Date()
      let warning = gate?.reason(for: hook, at: now)
      entries[id] = Entry(
        request: HookCodec.request(from: hook, id: id, receivedAt: now, warning: warning), hook: hook, arrivedAt: now)
      Task { await place(id) }
    }
  }

  /// Shows the request if a person is being asked, and lets go of it otherwise. An unattended `claude -p` run is
  /// denied by Claude itself as soon as the hook leaves, and would hang for an hour if the hook stayed.
  private func place(_ id: RequestID) async {
    guard let session = entries[id]?.hook.session else { return }
    // A Desktop session nearly always has a card, so its request shows at once and is checked while it is on screen.
    let known = desktop[session] != nil
    if known { await show(id) }

    var attended = await isAttended(session)
    // Claude's status can trail the hook, more so on a busy Mac. The last look has to end before the hook's patience.
    // The first look can be what finds the Desktop file, so this asks again each time.
    let firstLook = Date()
    while !attended && Date().timeIntervalSince(firstLook) < (desktop[session] != nil ? 3 : 1) {
      try? await Task.sleep(for: .seconds(0.7))
      attended = await isAttended(session)
    }
    if attended {
      server.hold(id)
      if entries[id]?.placed == false { await show(id) }
    } else {
      apply(.unattended, to: id)
    }
    publish()
  }

  private func show(_ id: RequestID) async {
    guard var entry = entries[id], !entry.request.phase.isClosed else { return }
    entry.placed = true
    entry.request.receivedAt = Date()
    entries[id] = entry
    await readTranscript(for: id)
    publish()
  }

  private func isAttended(_ session: SessionID) async -> Bool {
    let listed = await poll()
    if listed, let agent = agents.first(where: { $0.id == session }) {
      return agent.jobID != nil || agent.status == "waiting"
    }
    return desktop[session] != nil
  }

  /// The only place that changes a request or writes to a hook.
  @discardableResult
  private func apply(_ event: RequestEvent, to id: RequestID) -> AnswerResult? {
    guard var entry = entries[id] else { return nil }
    let (request, effect, result) = step(entry.request, event, now: Date(), armDelay: options.armDelay)
    entry.request = request
    if request.phase.isClosed && entry.closedAt == nil {
      entry.closedAt = Date()
      switch request.phase {
      case .sent, .resolvedElsewhere:
        answeredAt[request.session] = Date()
        // Look again soon, so the session does not stay marked as waiting.
        nextPoll = min(nextPoll, Date().addingTimeInterval(settling))
      default: break
      }
    }
    entries[id] = entry
    switch effect {
    case .none:
      return result
    case .close:
      server.close(id)
      return result
    case .write(let bytes):
      return apply(server.reply(id, bytes) ? .writeOK : .writeFailed, to: id) ?? result
    }
  }

  // MARK: Watching

  /// How long Claude may take to report that it went on after an answer.
  private let settling: TimeInterval = 1

  private func tick() async {
    let now = Date()
    if now >= nextPoll {
      await poll(scheduled: true)
      let busy = agents.contains { $0.status == "busy" } || entries.values.contains { !$0.request.phase.isClosed }
      // A list that keeps failing must not keep us in this fast rhythm.
      let justAnswered = answeredAt.values.contains { now.timeIntervalSince($0) < 3 * settling }
      nextPoll = now.addingTimeInterval(justAnswered ? settling : busy ? options.busyPoll : options.idlePoll)
    }
    readUsage()
    readHostNames()
    // The list can also change with any other save, when the owner has edited the file by hand.
    if Set(others.keys) != Set(watchedHosts) { watchHosts() }
    library.refresh()
    await readTranscripts()
    for (id, entry) in entries {
      if let closedAt = entry.closedAt {
        if Date().timeIntervalSince(closedAt) > options.closedRetention { entries[id] = nil }
      } else if Date().timeIntervalSince(entry.arrivedAt) > options.deadline {
        apply(.deadline, to: id)
      }
    }
    publish()
  }

  /// False when `claude agents` gave nothing usable, in which case the last list stays.
  @discardableResult
  private func poll(scheduled: Bool = false) async -> Bool {
    pollsStarted += 1
    let number = pollsStarted
    let startedAt = Date()
    let listed = await poller.poll()
    let asking = entries.values.filter { !$0.request.phase.isClosed }.map(\.hook.session)
    let files = await desktopIndex.find(Set((listed ?? agents).map(\.id) + asking))
    // Polls can overlap when requests arrive, and an older answer must not replace a newer one.
    guard number > lastPollApplied else { return listed != nil }
    lastPollApplied = number
    desktop = files
    try? avatars.adopt(files.mapValues(\.localID))
    guard let listed else { return false }
    agents = listed
    answeredAt = answeredAt.filter { startedAt.timeIntervalSince($0.value) < settling }

    for (id, entry) in entries where entry.placed && entry.arrivedAt < startedAt {
      guard let agent = agents.first(where: { $0.id == entry.hook.session }) else { continue }
      if agent.jobID != nil && scheduled {
        entries[id]?.missedWaits = agent.status == "waiting" ? 0 : entry.missedWaits + 1
        if entry.missedWaits >= 1 && agent.status != "waiting" { apply(.notWaiting, to: id) }
      }
      // Inside the grace period the transcript may just not show the call yet.
      let unknown = entry.request.matchedToolUseID == nil && startedAt.timeIntervalSince(entry.arrivedAt) > options.matchGrace
      if unknown && agent.status == "idle" { apply(.turnEnded, to: id) }
    }
    return true
  }

  // MARK: Other computers

  /// The computer with the teams is read even when its sessions are not to be shown among the others.
  private var watchedHosts: [String] {
    (avatars.config.hosts + [avatars.config.controlRoom?.host].compactMap(\.self)).withoutRepeats
  }

  private func poller(for host: String) -> HostPoller {
    HostPoller(host: host, ssh: paths.ssh, patience: options.hostPatience)
  }

  /// Brings what is watched in line with the settings. A computer that was switched off is forgotten at once.
  private func watchHosts() {
    let wanted = watchedHosts
    for (name, other) in others where !wanted.contains(name) {
      other.task?.cancel()
      others[name] = nil
    }
    for name in wanted where others[name] == nil {
      let poller = poller(for: name)
      others[name] = Other(poller: poller, task: Task { await watch(name, with: poller) })
    }
  }

  /// Every computer has a task of its own, so one that sleeps or hangs holds up nothing else.
  private func watch(_ name: String, with poller: HostPoller) async {
    var failures = 0
    var isFirst = true
    while !Task.isCancelled {
      failures = await look(at: name, with: poller) ? 0 : failures + 1
      if failures == 0, isFirst {
        isFirst = false
        // The first look finds the sessions and the work, the second one reads what they do. Nobody should wait 10 s for
        // that. There is no third one, because some computers turn away whoever comes too often.
        if await poller.isBehind {
          try? await Task.sleep(for: .seconds(min(1, options.busyPoll)))
          continue
        }
      }
      // In short steps, because opening the control room makes the pause shorter while it lasts.
      let looked = ContinuousClock.now
      while !Task.isCancelled {
        let left = .seconds(pause(after: failures, at: name)) - (ContinuousClock.now - looked)
        if left <= .zero { break }
        try? await Task.sleep(for: min(.seconds(1), left))
      }
    }
  }

  private func pause(after failures: Int, at name: String) -> TimeInterval {
    let isWatched = roomIsOpen && name == avatars.config.controlRoom?.host
    let busy = isWatched || others[name]?.agents.contains(where: \.isActive) ?? false
    let usual = switch failures {
    case 0: busy ? options.busyPoll : options.idlePoll
    case 1: options.idlePoll
    case 2: options.idlePoll * 2
    default: options.idlePoll * 4
    }
    return isWatched && failures > 0 ? min(usual, options.roomRetry) : usual
  }

  /// False when the computer did not answer. It can be switched off, and on again, while this waits. What was asked for
  /// before that no longer counts.
  private func look(at name: String, with poller: HostPoller, teams: Bool = true, most: Int? = nil) async -> Bool {
    func update(_ change: (inout Other) -> Void) -> Bool {
      guard var other = others[name], other.poller === poller else { return false }
      change(&other)
      others[name] = other
      publish()
      return true
    }
    let settings = avatars.config.controlRoom
    let root = teams && settings?.host == name ? settings?.root : nil
    guard let found = await poller.look(teamsIn: root, most: most) else {
      _ = update { if case .unreachable = $0.contact {} else { $0.contact = .unreachable(since: Date()) } }
      return false
    }
    let files = await otherDesktopIndex.find(Set(found.agents.map(\.id)))
    try? avatars.adopt(files.mapValues(\.localID))
    var built: (room: ControlRoom, memory: RoomMemory)?
    if let settings, let teams = found.teams, !teams.isForeign {
      built = await Self.build(settings, teams, found, files, others[name]?.memory ?? RoomMemory(), people: paths.people)
    }
    return update {
      ($0.contact, $0.heardAt) = (.ok, .now)
      ($0.agents, $0.desktop, $0.transcripts) = (found.agents, files, found.transcripts)
      if let built { ($0.room, $0.memory, $0.roomAt) = (built.room, built.memory, .now) }
      $0.unreadableRecords = found.teams?.unreadable ?? 0
      $0.teamsAreMissing = root != nil && built == nil
    }
  }

  /// Away from the broker, because another computer decides how much there is to do, and a request must not wait for that.
  @concurrent private static func build(
    _ settings: ControlRoomSettings, _ teams: TeamReport, _ look: HostPoller.Look, _ desktop: [SessionID: DesktopEntry],
    _ memory: RoomMemory, people: URL
  ) async -> (room: ControlRoom, memory: RoomMemory) {
    let sessions = mergeSessions(
      agents: [], remote: look.agents, desktop: desktop, transcripts: look.transcripts, requests: [], requestCwds: [:]
    ) { _, _, _ in (.initials(""), nil) }
    var memory = memory
    let room = controlRoom(settings, teams, agents: look.agents, sessions: sessions, memory: &memory, now: Date()) {
      personPicture($0, in: people)
    }
    return (room, memory)
  }

  /// The teams as the last look that brought them left them. After a look that failed nothing in them moves on.
  private func room() -> ControlRoom? {
    func empty(_ host: String, _ trouble: ControlRoom.Trouble? = nil) -> ControlRoom {
      ControlRoom(host: host, readAt: nil, trouble: trouble, center: ControlRoom.Team(id: ".", name: ""), teams: [])
    }
    guard let settings = avatars.config.controlRoom else {
      // Nobody would find out why the pictures and the control room are gone.
      return avatars.isUnreadable ? empty("", .file) : avatars.config.controlRoomIsUnusable ? empty("", .settings) : nil
    }
    let other = others[settings.host]
    var room = other?.room ?? empty(settings.host)
    // After this Mac has slept no look has failed yet, and what is here can be hours old.
    let isOld = other.map { room.readAt != nil && $0.roomAt.duration(to: .now) > .seconds(options.idlePoll + options.hostPatience + 5) } ?? false
    room.trouble = if case .unreachable = other?.contact { .unreachable }
      else { other?.teamsAreMissing == true ? .unreadable : isOld ? .unreachable : nil }
    return room
  }

  /// The name comes from another computer, and only a plain one may become part of a path.
  private static func personPicture(_ name: String, in people: URL) -> ControlRoom.Portrait? {
    let kinds = ["png", "jpg", "jpeg", "heic", "webp"]
    // The owner may have written the whole name of the file into the settings.
    let plain = kinds.first { name.lowercased().hasSuffix("." + $0) }.map { String(name.dropLast($0.count + 1)) } ?? name
    guard plain.wholeMatch(of: /[\p{L}\p{M}\p{N}_-]{1,64}/) != nil else { return nil }
    return kinds.lazy.map { people.appending(path: "\(plain).\($0)") }.compactMap { file in
      (try? FileManager.default.attributesOfItem(atPath: file.path))
        .map { ControlRoom.Portrait(url: file, modified: $0[.modificationDate] as? Date) }
    }.first
  }

  private func room(of session: SessionID) -> DesktopEntry? {
    desktop[session] ?? others.values.lazy.compactMap { $0.desktop[session] }.first
  }

  private func readHostNames() {
    hostNames = (try? String(contentsOf: paths.sshConfig, encoding: .utf8)).map(sshHostNames) ?? []
  }

  /// A file that is being written reads as nothing, and then the last figures stay.
  private func readUsage() {
    let modified = (try? FileManager.default.attributesOfItem(atPath: paths.usage.path))?[.modificationDate] as? Date
    guard let modified, modified != usageModified else { return }
    if let read = (try? Data(contentsOf: paths.usage)).flatMap(PlanUsage.parse) { (usage, usageModified) = (read, modified) }
  }

  private func readTranscripts() async {
    transcripts = await tailer.read(agents.map(\.id))
    for (id, entry) in entries where !entry.request.phase.isClosed { await readTranscript(for: id) }
  }

  /// Finds the tool call this request is about, and sees whether Claude's own prompt has settled it.
  private func readTranscript(for id: RequestID) async {
    guard let hook = entries[id]?.hook, let file = transcriptFile(hook), let state = await tailer.read(file),
      let entry = entries[id], !entry.request.phase.isClosed
    else { return }

    if entry.request.matchedToolUseID == nil {
      let taken = Set(entries.values.compactMap(\.request.matchedToolUseID))
      let late = Date().timeIntervalSince(entry.arrivedAt) > options.matchGrace
      func call(byNameOnly: Bool) -> String? {
        state.call(
          tool: hook.toolName, input: hook.inputJSON, since: entry.since, excluding: taken, byNameOnly: byNameOnly)
      }
      if let match = call(byNameOnly: false) ?? (late ? call(byNameOnly: true) : nil) {
        apply(.matched(toolUseID: match), to: id)
      } else if late && state.hasToolCalls && entry.request.phase == .open {
        apply(.unmatched, to: id)
      }
    }
    if let call = entries[id]?.request.matchedToolUseID, let ran = state.outcome(of: call, since: entry.since) {
      apply(.transcriptResult(toolUseID: call, ran: ran), to: id)
    }
  }

  /// A subagent has a transcript of its own next to its parent's.
  private func transcriptFile(_ hook: HookInput) -> URL? {
    guard let path = hook.transcriptPath else { return nil }
    let parent = URL(filePath: path)
    guard let agent = hook.agentID else { return parent }
    return parent.deletingPathExtension().appending(path: "subagents/agent-\(agent).jsonl")
  }

  // MARK: Snapshots

  private func publish() {
    let requests = entries.values.filter(\.placed).map(\.request).sorted { $0.receivedAt < $1.receivedAt }
    let cwds = Dictionary(entries.values.map { ($0.hook.session, $0.hook.cwd) }, uniquingKeysWith: { first, _ in first })
    let hosts = avatars.config.hosts
    let heard = hosts.compactMap { others[$0] }.filter { $0.heardAt.map { $0.duration(to: .now) < .seconds(options.hostRetention) } ?? false }
    // Another computer can name a session of this Mac, and must have no say in how that one is shown.
    let here = Set(agents.map(\.id) + requests.map(\.session))
    func add<Value>(_ found: [SessionID: Value], to known: inout [SessionID: Value]) {
      known.merge(found.filter { !here.contains($0.key) }) { first, _ in first }
    }
    let sessions = mergeSessions(
      agents: agents.map { answeredAt[$0.id] == nil ? $0 : $0.resumed }, remote: heard.flatMap(\.agents),
      desktop: heard.reduce(into: desktop) { add($1.desktop, to: &$0) },
      transcripts: heard.reduce(into: transcripts) { add($1.transcripts, to: &$0) },
      requests: requests, requestCwds: cwds, picture: avatars.shown)
    var next = Snapshot(
      revision: snapshot.revision, sessions: sessions, requests: requests, look: avatars.look,
      defaultPicture: avatars.defaultPicture, library: library.pictures, usage: usage?.current(at: Date()),
      hosts: (hostNames + hosts).withoutRepeats.map {
        RemoteHost(name: $0, isOn: hosts.contains($0), contact: hosts.contains($0) ? others[$0]?.contact ?? .never : .never)
      }, controlRoom: room())
    if next == snapshot { return }
    next.revision += 1
    snapshot = next
    listeners.values.forEach { $0.yield(snapshot) }
  }

  private func addListener(_ key: UUID, _ continuation: AsyncStream<Snapshot>.Continuation) {
    listeners[key] = continuation
    continuation.yield(snapshot)
  }

  private func removeListener(_ key: UUID) { listeners[key] = nil }
}
