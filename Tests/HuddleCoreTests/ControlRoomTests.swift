import Foundation
import Testing

@testable import HuddleCore

/// The rules that turn what was recorded into what somebody is doing.
@Suite struct ControlRoomTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let settings = ControlRoomSettings(host: "harbor", root: "~/work")

  private func iso(_ date: Date) -> String { date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }

  private func line(_ id: String, _ meta: String, by session: String, ago: TimeInterval, workflow: Bool, project: String, cwd: String) -> String {
    let moved = now.addingTimeInterval(-ago)
    return ["record", "\(Int(moved.timeIntervalSince1970))", iso(moved), iso(moved.addingTimeInterval(-60)), project, session, id,
      workflow ? "workflow" : "direct", cwd, meta].joined(separator: "\t")
  }

  private func record(
    _ id: String, by session: String = "h1", type: String = "tovan", ago: TimeInterval, workflow: Bool = false,
    project: String = "-work-map", cwd: String = "/work/map", meta: String = ""
  ) -> String {
    line(id, #"{"agentType":"\#(type)","description":"Chart \#(id)"\#(meta)}"#, by: session, ago: ago, workflow: workflow, project: project, cwd: cwd)
  }

  /// A record whose description makes no sense to us.
  private func odd(_ id: String, _ meta: String, ago: TimeInterval = 5) -> String {
    line(id, meta, by: "h1", ago: ago, workflow: false, project: "-work-map", cwd: "/work/map")
  }

  /// `clock` is how far ours is ahead of theirs, and `took` how long the look went on after they told their time.
  private func report(_ lines: [String], clock: TimeInterval = 0, took: TimeInterval = 0) throws -> TeamReport {
    let text = ["now\t\(Int(now.timeIntervalSince1970))", "root\t/work", "team\tmap",
      "member", "|name: tovan", "member", "|name: suri"] + lines + ["end", ""]
    return try #require(TeamReport.parse(Data(text.joined(separator: "\n").utf8), receivedAt: now.addingTimeInterval(clock + took)))
  }

  private static let busy = #"[{"sessionId":"h1","status":"busy","cwd":"/work/map"}]"#
  private static let idle = #"[{"sessionId":"h1","status":"idle","cwd":"/work/map"}]"#

  private func room(
    _ lines: [String], agents: String = busy, later: TimeInterval = 0, took: TimeInterval = 0, memory: inout RoomMemory
  ) throws -> ControlRoom {
    let list = try #require(AgentEntry.parseList(Data(agents.utf8), host: "harbor"))
    let rows = mergeSessions(
      agents: [], remote: list, desktop: [:], transcripts: [:], requests: [], requestCwds: [:]
    ) { _, _, _ in (.initials("M"), nil) }
    return controlRoom(
      settings, try report(lines, took: took), agents: list, sessions: rows, memory: &memory, now: now.addingTimeInterval(later)
    ) { _ in nil }
  }

  private func room(_ lines: [String], agents: String = busy, later: TimeInterval = 0) throws -> ControlRoom {
    var memory = RoomMemory()
    return try room(lines, agents: agents, later: later, memory: &memory)
  }

  private func tovan(_ lines: [String], agents: String = busy, later: TimeInterval = 0) throws -> MemberState {
    try #require(try room(lines, agents: agents, later: later).teams.first?.members.first { $0.id == "tovan" }).state
  }

  @Test func eachRowOfTheTable() throws {
    func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
    #expect(try tovan([]) == .idle)
    #expect(try tovan([record("a", ago: 30)]) == .working)
    #expect(try tovan([record("a", ago: 700)]) == .quiet(since: ago(700)))
    #expect(try tovan([record("a", ago: 700)], agents: Self.idle) == .broken(at: ago(700)))
    #expect(try tovan([record("a", ago: 700)], agents: "[]") == .broken(at: ago(700)))
    #expect(try tovan([record("a", ago: 700, meta: #","finished":true"#)]) == .done(at: ago(700)))
    #expect(try tovan([record("a", ago: 4000, meta: #","finished":true"#)]) == .idle)
    // Work inside a workflow has its mark in another file.
    #expect(try tovan([record("a", ago: 700, workflow: true), "finished\ta"]) == .done(at: ago(700)))
    // A head that asks the owner something still waits for its member.
    let asks = #"[{"sessionId":"h1","status":"waiting","waitingFor":"permission prompt","cwd":"/work/map"}]"#
    #expect(try tovan([record("a", ago: 30)], agents: asks) == .working)
  }

  /// The mark is written a moment after the session is free again.
  @Test func oneThatJustEndedIsNotBrokenYet() throws {
    #expect(try tovan([record("a", ago: 5)], agents: Self.idle) == .working)
    #expect(try tovan([record("a", ago: 5)], agents: Self.idle, later: 30) == .broken(at: now.addingTimeInterval(-5)))
  }

  /// The session was closed in the middle of the work and opened again since.
  @Test func workDoesNotSurviveTheProcessThatStartedIt() throws {
    let started = Int(now.addingTimeInterval(-60).timeIntervalSince1970 * 1000)
    let reopened = #"[{"sessionId":"h1","status":"busy","startedAt":\#(started),"cwd":"/work/map"}]"#
    #expect(try tovan([record("a", ago: 90)], agents: reopened) == .broken(at: now.addingTimeInterval(-90)))
    #expect(try tovan([record("a", ago: 30)], agents: reopened) == .working)
  }

  @Test func whoeverIsAtWorkCountsAsThatAndOtherwiseTheLastThingDone() throws {
    let done = record("b", ago: 5, meta: #","finished":true"#)
    #expect(try tovan([record("a", ago: 40), done]) == .working)
    // Nobody has said that the first one is over.
    #expect(try tovan([record("a", ago: 900), done]) == .quiet(since: now.addingTimeInterval(-900)))
    #expect(try tovan([record("a", ago: 900), done], agents: Self.idle) == .done(at: now.addingTimeInterval(-5)))
    let member = try #require(try room([record("a", ago: 40), done]).teams[0].members.first)
    #expect(member.task == "Chart a")
  }

  /// A project that was moved has its history twice, and one record is one piece of work.
  @Test func whatIsThereTwiceCountsOnce() throws {
    let helper = record("a", type: "general-purpose", ago: 10)
    #expect(try room([helper, helper]).teams[0].helpers == [.working])
    #expect(try report([helper, helper]).folders[0].records.count == 1)
  }

  @Test func helpersThatAreNoMembersAreCounted() throws {
    let team = try room([
      record("a", type: "workflow-subagent", ago: 10, workflow: true), record("b", type: "Explore", ago: 20),
      record("c", type: "Explore", ago: 20, meta: #","finished":true"#), record("d", type: "Explore", ago: 700),
    ]).teams[0]
    #expect(team.helpers == [.working, .working, .quiet(since: now.addingTimeInterval(-700))])
    #expect(team.members.allSatisfy { $0.state == .idle })
  }

  /// Claude may one day mark finished work in another way. Then nobody may be called broken for it.
  @Test func whenNoMarkIsLeftNobodyKnows() throws {
    let lost = ["a", "b", "c"].map { record($0, ago: 700) }
    #expect(try tovan(lost, agents: Self.idle) == .unknown)
    #expect(try tovan(lost + [record("d", ago: 800, meta: #","finished":true"#)], agents: Self.idle) == .broken(at: now.addingTimeInterval(-700)))
    // Marks of one kind say nothing about the other.
    #expect(try tovan(lost + [record("d", ago: 800, workflow: true), "finished\td"], agents: Self.idle) == .unknown)
  }

  @Test func aRecordThatMakesNoSenseCostsThatRecord() throws {
    let read = try report([odd("x", #"{"agentTy"#), record("a", ago: 30)])
    #expect(read.unreadable == 1 && read.folders[0].records.map(\.id) == ["a"])
  }

  /// Teams that are missing at the end would look as if they were gone.
  @Test func aReportWithoutItsEndIsNone() {
    let text = "now\t1800000000\nroot\t/work\nteam\tmap\n"
    #expect(TeamReport.parse(Data(text.utf8), receivedAt: now) == nil)
    #expect(TeamReport.parse(Data((text + "end\n").utf8), receivedAt: now)?.folders.map(\.path) == ["map"])
  }

  /// The clock of that computer is ten minutes behind, or ahead.
  @Test(arguments: [600.0, -600.0]) func anotherClockDoesNotAgeTheWork(ahead: TimeInterval) throws {
    let read = try report([record("a", ago: 30)], clock: ahead)
    #expect(read.folders[0].records[0].movedAt == now.addingTimeInterval(ahead - 30))
  }

  @Test func theHeadIsWhoeverNeedsTheOwnerFirst() throws {
    let list = #"""
      [{"sessionId":"h1","status":"idle","cwd":"/work/map"},{"sessionId":"h2","status":"busy","cwd":"/work/map/"},
       {"sessionId":"h3","status":"waiting","cwd":"/work/map/.claude/worktrees/x"},{"sessionId":"c1","status":"idle","cwd":"/work"},
       {"sessionId":"o","status":"busy","cwd":"/work/map-two"}]
      """#
    let shown = try room([], agents: list)
    #expect(shown.teams[0].head?.id.raw == "h3" && shown.teams[0].sessions.count == 3)
    #expect(shown.center.head?.id.raw == "c1" && shown.center.sessions.map(\.id.raw) == ["c1", "o"])
    let resting = #"[{"sessionId":"h1","status":"idle","cwd":"/work/map"},{"sessionId":"h2","status":"idle","cwd":"/work/map"}]"#
    let moved = ["session\t1799999000\t-\th1", "session\t1799999990\t\(iso(now.addingTimeInterval(-100)))\th2"]
    let team = try room(moved, agents: resting).teams[0]
    #expect(team.head?.id.raw == "h2" && team.movedAt[SessionID(raw: "h2")] == now.addingTimeInterval(-100))
    #expect(try room([], agents: "[]").teams[0].head == nil)
  }

  /// It waits in a folder below the team, or in one that is no team at all. Neither leads anybody.
  @Test func whoeverWaitsSomewhereBelowIsNotLeftOut() throws {
    let list = #"""
      [{"sessionId":"d","status":"waiting","cwd":"/work/map/docs"},{"sessionId":"n","status":"waiting","cwd":"/work/notes"},
       {"sessionId":"x","status":"waiting","cwd":"/workshop"}]
      """#
    let shown = try room([], agents: list)
    #expect(shown.teams[0].head == nil && shown.teams[0].sessions.map(\.id.raw) == ["d"])
    #expect(shown.center.head == nil && shown.center.sessions.map(\.id.raw) == ["n"])
  }

  /// The owner stopped somebody and went on talking to the head, which is busy again. No two looks take equally long.
  @Test func workThatBrokeOffStaysOverUntilItMovesAgain() throws {
    var memory = RoomMemory()
    let lost = record("a", ago: 300)
    #expect(try room([lost], agents: Self.idle, took: 0.213, memory: &memory).teams[0].members[0].state.isBroken)
    for took in [0.487, 6.1] {
      let team = try room([lost], took: took, memory: &memory).teams[0]
      #expect(team.members[0].state.isBroken && team.broken.map(\.id) == ["a"])
    }
    let resumed = try room([record("a", ago: 10)], memory: &memory).teams[0]
    #expect(resumed.members[0].state == .working && resumed.broken.isEmpty)
  }

  /// The next instruction came before the first twenty seconds were over.
  @Test func anInstructionRightAfterTheStopDoesNotBringItBack() throws {
    var memory = RoomMemory()
    let lost = record("a", ago: 5)
    #expect(try room([lost], agents: Self.idle, memory: &memory).teams[0].members[0].state == .working)
    #expect(try room([lost], later: 40, memory: &memory).teams[0].members[0].state.isBroken)
    #expect(try room([record("a", ago: 5, meta: #","finished":true"#)], later: 80, memory: &memory).teams[0].broken.isEmpty)
  }

  @Test func whatClaudeCallsStoppedOrFailedIsOverWhateverTheHeadDoes() throws {
    #expect(try tovan([record("a", ago: 5, meta: #","stoppedByUser":true"#)]).isBroken)
    #expect(try tovan([record("a", ago: 5, workflow: true), "failed\ta"]).isBroken)
    // Tried again, and then it worked.
    #expect(try tovan([record("a", ago: 5, workflow: true), "failed\ta", "finished\ta"]) == .done(at: now.addingTimeInterval(-5)))
    // A mark that says failed is a mark: the others have none and are lost.
    let others = ["b", "c", "d"].map { record($0, ago: 900, workflow: true) }
    #expect(try tovan(others + [record("a", type: "suri", ago: 950, workflow: true), "failed\ta"], agents: Self.idle).isBroken)
  }

  /// Two at once, and a helper. One that was done again since is no news.
  @Test func eachPieceOfWorkThatBrokeOffIsListed() throws {
    let team = try room([
      record("a", ago: 300), record("b", ago: 200), record("c", type: "Explore", ago: 100),
      record("d", type: "suri", ago: 900), record("e", type: "suri", ago: 50, meta: #","finished":true"#),
    ], agents: Self.idle).teams[0]
    #expect(team.broken.map(\.id) == ["c", "b", "a"] && team.broken.map(\.isHelper) == [true, false, false])
    #expect(team.broken[1].member.id == "tovan" && team.broken[1].member.task == "Chart b" && team.helpers.isEmpty)
  }

  /// A head died with three members at work. The next one is busy and has finished some work already.
  @Test func marksOfABusySessionCountAsMarks() throws {
    let lost = ["a", "b", "c"].map { record($0, by: "old", type: "suri", ago: 900) }
    let done = record("d", ago: 60, meta: #","finished":true"#)
    let members = try room(lost + [done, record("e", ago: 3)]).teams[0].members
    #expect(members[0].state == .working && members[1].state.isBroken)
  }

  @Test func whoeverMovedJustNowWorksEvenWithoutAnyMark() throws {
    let lost = ["a", "b", "c"].map { record($0, by: "old", ago: 900) }
    #expect(try tovan(lost + [record("e", ago: 3)]) == .working)
    #expect(try tovan(lost + [record("e", ago: 90)]) == .unknown)
  }

  /// Files are copied and written anew. What counts is when somebody last wrote a row.
  @Test func anOldRecordInANewFileIsNoNews() throws {
    func touched(_ row: TimeInterval, _ meta: String) -> String {
      let parts = record("a", ago: row, meta: meta).split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      return ([parts[0], "\(Int(now.timeIntervalSince1970) - 5)"] + parts[2...]).joined(separator: "\t")
    }
    #expect(try tovan([touched(7200, #","finished":true"#)]) == .idle)
    #expect(try tovan([touched(1200, "")]) == .quiet(since: now.addingTimeInterval(-1200)))
    // From another month, and nobody asks for it any more.
    #expect(try report([touched(86400 * 30, "")]).folders[0].records.isEmpty)
    // Where no row has a time, that of the file is all there is.
    let bare = touched(1200, "").split(separator: "\t").enumerated().map { $0 == 2 ? "-" : String($1) }.joined(separator: "\t")
    #expect(try tovan([bare]) == .working)
  }

  /// The project was moved with its history, and both places are teams. The copy that was left behind never ended.
  @Test func ofTwoCopiesTheOneThatWentOnCounts() throws {
    let other = ["team\tnew", "member", "|name: tovan"]
    let stale = record("a", ago: 900)
    let whole = record("a", ago: 60, project: "-work-new", meta: #","finished":true"#)
    for copies in [[stale, whole], [whole, stale]] {
      let teams = try room(other + copies).teams
      #expect(teams.map { $0.members[0].state } == [.idle, .done(at: now.addingTimeInterval(-60))])
    }
    let read = try report(other + [odd("a", "{"), whole])
    #expect(read.unreadable == 0 && read.folders[1].records.map(\.id) == ["a"])
  }

  /// In the folder of the team and in that of its worktree.
  @Test func aCopyInTheWorktreeIsTheSameWork() throws {
    let cwd = "/work/map/.claude/worktrees/x"
    let stale = record("a", ago: 900, cwd: cwd)
    let whole = record("a", ago: 60, project: "-work-map--claude-worktrees-x", cwd: cwd, meta: #","finished":true"#)
    for copies in [[stale, whole], [whole, stale]] { #expect(try tovan(copies) == .done(at: now.addingTimeInterval(-60))) }
  }

  /// Claude keeps the history of both in one folder, because it turns every sign that is no letter or digit into a dash.
  @Test func twoTeamsThatShareAFolderKeepTheirOwnWork() throws {
    let member = ["member", "|name: tovan"]
    let work = record("a", ago: 5, project: "-work----", cwd: "/work/ทีม")
    // An emoji is two signs for Claude, and an accent can be a sign of its own on a Mac.
    let emoji = record("b", ago: 5, project: "-work-x--", cwd: "/work/x🚢"), accent = record("c", ago: 5, project: "-work-b-", cwd: "/work/bu\u{308}")
    let read = try report(["team\tงาน"] + member + ["team\tทีม"] + member + ["team\tx🚢", "team\tb\u{fc}", work, emoji, accent])
    #expect(read.folders.map(\.path) == ["map", "งาน", "ทีม", "x🚢", "bü"] && read.folders.map { $0.records.map(\.id) } == [[], [], ["a"], ["b"], ["c"]])
  }

  /// The session ran in a folder below the team, in the root, in one that is no team, and beside the root.
  @Test func workGoesToTheTeamAroundItsSession() throws {
    let read = try report([
      record("below", ago: 5, project: "-work-map-docs", cwd: "/work/map/docs"), record("root", ago: 5, project: "-work", cwd: "/work"),
      record("notes", ago: 5, project: "-work-notes", cwd: "/work/notes"), record("beside", ago: 5, project: "-work-two", cwd: "/work-two"),
      record("moved", ago: 5, project: "-work-map", cwd: "/old/place"), record("bare", ago: 5, project: "-work-map", cwd: "-"),
    ])
    #expect(Set(read.folders[0].records.map(\.id)) == ["below", "moved", "bare"])
    #expect(Set(read.center.records.map(\.id)) == ["root", "notes"])
  }

  /// Claude has one folder for `map/docs` and `map-docs`, and one for two Thai names of the same length. In the second
  /// case the session went into a folder below after it had begun.
  @Test func whereTheSessionRanDecidesBetweenTeamsOfOneFolder() throws {
    let read = try report([
      "team\tmap-docs", "team\tงาน", "team\tทีม", record("a", ago: 5, project: "-work-map-docs", cwd: "/work/map/docs"),
      record("b", ago: 5, project: "-work----", cwd: "/work/ทีม/docs"),
      // Opened in a worktree, and gone from there into the folder itself.
      record("c", ago: 5, project: "-work------claude-worktrees-x", cwd: "/work/ทีม/docs"),
    ])
    #expect(read.folders.map { $0.records.map(\.id) } == [["a"], [], [], ["c", "b"]])
  }

  /// The head was opened in the root, in a folder that is no team, in a team and in a worktree of it, and has gone into
  /// another folder below before it gave the work away.
  @Test func workStaysWithTheFolderItsSessionWasOpenedIn() throws {
    let read = try report([
      "team\tmap/deep", record("root", ago: 5, project: "-work", cwd: "/work/map"),
      record("mapped", ago: 5, project: "-work-map", cwd: "/work/map/deep/er"), record("deep", ago: 5, project: "-work-map-deep", cwd: "/work/map/deep/er"),
      record("tree", ago: 5, project: "-work-map--claude-worktrees-x", cwd: "/work/map/.claude/worktrees/x/deep"),
      record("part", ago: 5, project: "-work-map-de", cwd: "/work/map/deep"),
    ])
    #expect(read.center.records.map(\.id) == ["root"])
    #expect(read.folders.map { $0.records.map(\.id) } == [["tree", "mapped"], ["part", "deep"]])
  }

  /// The centre has no members of its own, but its sessions have helpers too.
  @Test func helpersOfTheCentreCount() throws {
    let agents = #"[{"sessionId":"c","status":"busy","cwd":"/work"}]"#
    let center = try room([record("a", by: "c", type: "Explore", ago: 5, project: "-work", cwd: "/work")], agents: agents).center
    #expect(center.helpers == [.working])
  }

  /// The old ones around still make sense, and would make everybody look as if they rested.
  @Test func recordsInAnotherShapeAreNotRest() throws {
    let renamed = ["x", "y", "z"].map { odd($0, #"{"kind":"tovan"}"#) }
    #expect(try report(renamed).isForeign && report(renamed + [record("a", ago: 70000)]).isForeign)
    #expect(try !report(renamed + [record("a", ago: 1)]).isForeign && !report([]).isForeign)
    // The owner stopped these before they were anybody.
    let stopped = try report(["x", "y", "z"].map { odd($0, #"{"stoppedByUser":true}"#) })
    #expect(!stopped.isForeign && stopped.unreadable == 0)
  }

  @Test(arguments: ["-1e300", "1e300", "nan", "-5", "99999999999999999999", "0"]) func aTimeThatIsNoneIsRefused(time: String) throws {
    let bad = record("a", ago: 5).replacing("\t\(Int(now.timeIntervalSince1970) - 5)\t", with: "\t\(time)\t")
    let read = try report([bad, "session\t\(time)\t-\th1"])
    #expect(read.folders[0].records.isEmpty && read.movedAt.isEmpty)
    #expect(TeamReport.parse(Data("now\t\(time)\nroot\t/work\nend\n".utf8), receivedAt: now) == nil)
  }

  /// A folder named with a tab, and one that is there twice. Their members belong to nobody else.
  @Test func oddFoldersDoNotGiveTheirMembersAway() throws {
    let read = try report(["team\tx\ty", "member", "|name: zed", "team\tmap", "member", "|name: twice"])
    #expect(read.folders.map(\.path) == ["map", "x\ty"])
    #expect(read.folders.map { $0.members.map(\.name) } == [["tovan", "suri"], ["zed"]])
  }

  /// A regex took minutes for this one.
  @Test func aLongOddLineTakesNoTime() throws {
    let start = ContinuousClock.now
    let line = "|note:" + String(repeating: " ", count: 1960) + "x\u{2028}y"
    #expect(try report(["member", "|name: zed"] + Array(repeating: line, count: 70)).folders[0].members.last?.name == "zed")
    #expect(ContinuousClock.now - start < .seconds(1))
  }

  /// Opened again in another terminal, or after its background job was killed. Claude lists the older row first.
  @Test(arguments: [#""status":"idle","pid":1"#, #""kind":"background","id":"j","state":"failed""#])
  func ofTwoRowsForOneSessionTheOneThatWaitsCounts(older: String) throws {
    let list = #"[{"sessionId":"h1",\#(older),"cwd":"/work/map"},{"sessionId":"h1","pid":2,"status":"waiting","cwd":"/work/map"}]"#
    let team = try room([record("a", ago: 30)], agents: list).teams[0]
    #expect(team.head?.state == .waiting("input needed") && team.sessions.count == 1 && team.members[0].state == .working)
    // On this Mac nothing is left out, because a request can be about any of them.
    #expect(AgentEntry.parseList(Data(list.utf8))?.count == 2)
  }

  /// The question of a job was answered where the session was opened again, and the row of the job stays behind.
  @Test func aSessionThatIsOpenCountsBeforeItsOldJob() throws {
    let job = #"{"sessionId":"h1","kind":"background","id":"j","state":"blocked","cwd":"/work/map"}"#
    let live = #"{"sessionId":"h1","pid":7,"status":"busy","cwd":"/work/map"}"#
    for list in ["[\(job),\(live)]", "[\(live),\(job)]"] {
      let team = try room([], agents: list).teams[0]
      #expect(team.head?.state == .working && team.waits.isEmpty)
    }
  }

  /// Claude lists the newest last, and jobs that have ended stay in the list for good.
  @Test func aLongListKeepsWhoeverIsOpen() throws {
    let old = (0..<230).map { #"{"sessionId":"j\#($0)","kind":"background","id":"j\#($0)","state":"done","cwd":"/work/map"}"# }
    let list = "[" + old.joined(separator: ",") + #",{"sessionId":"h1","status":"waiting","cwd":"/work/map"}]"#
    let entries = try #require(AgentEntry.parseList(Data(list.utf8), host: "harbor"))
    #expect(entries.count == 200 && entries.last?.id.raw == "h1" && entries.first?.id.raw == "j31")
    #expect(try room([], agents: list).teams[0].sessions.map(\.id.raw) == ["h1"])
  }

  /// A job that has ended leads nobody. It counts as long as its last words are news.
  @Test func aJobThatHasEndedIsNoHead() throws {
    let job = #"{"sessionId":"j","kind":"background","id":"j","state":"failed","cwd":"/work/map"}"#
    let live = #"{"sessionId":"h1","pid":7,"status":"idle","cwd":"/work/map"}"#
    let said = ["session\t\(Int(now.timeIntervalSince1970) - 60)\t-\tj"]
    let team = try room(said, agents: "[\(job),\(live)]").teams[0]
    #expect(team.head?.id.raw == "h1" && Set(team.sessions.map(\.id.raw)) == ["j", "h1"])
    #expect(try room(said, agents: "[\(job)]").teams[0].head == nil)
    #expect(try room(said, agents: "[\(job)]", later: 3600).teams[0].sessions.isEmpty)
  }

  /// Claude stops the process of a background session that waits for long, and none is left after a restart. The second one
  /// was started without a word, so it has written nothing.
  @Test(arguments: [60.0, 3700.0, 777_600.0]) func aJobThatWaitsIsNeverForgotten(silent: TimeInterval) throws {
    let jobs = #"[{"sessionId":"j","kind":"background","id":"j","state":"blocked","cwd":"/work/map"},"#
      + #"{"sessionId":"k","kind":"background","id":"k","state":"blocked","cwd":"/work"}]"#
    let said = ["session\t\(Int(now.timeIntervalSince1970 - silent))\t-\tj"]
    let found = try room(said, agents: jobs)
    #expect(found.teams[0].sessions.map(\.id.raw) == ["j"] && found.teams[0].waits.count == 1)
    #expect(found.center.sessions.map(\.id.raw) == ["k"] && found.center.waits.count == 1)
  }

  /// The turn is over, and nobody has said whether the job is.
  @Test func aBackgroundHeadBetweenTurnsRests() throws {
    let list = #"[{"sessionId":"h1","kind":"background","id":"j","pid":7,"status":"idle","state":"working","cwd":"/work/map"}]"#
    #expect(try room([], agents: list).teams[0].head?.state == .idle)
  }

  /// The transcript of a head says nothing while a member asks, so its last row is no measure for how long that is.
  @Test func aWaitCountsFromTheFirstLookThatSawIt() throws {
    var memory = RoomMemory()
    let waits = #"[{"sessionId":"h1","status":"waiting","cwd":"/work/map"}]"#, id = SessionID(raw: "h1")
    #expect(try room([], agents: waits, memory: &memory).teams[0].waits == [id: .init(since: now, isExact: false)])
    #expect(try room([], agents: waits, later: 60, memory: &memory).teams[0].waits == [id: .init(since: now, isExact: false)])
    #expect(try room([], later: 120, memory: &memory).teams[0].waits.isEmpty)
    #expect(try room([], agents: waits, later: 180, memory: &memory).teams[0].waits == [id: .init(since: now.addingTimeInterval(180))])
  }

  /// This Mac slept, or the computer was away, and nobody saw the wait begin.
  @Test func aWaitThatBeganUnseenIsAtLeastThatLong() throws {
    var memory = RoomMemory()
    let waits = #"[{"sessionId":"h1","status":"waiting","cwd":"/work/map"}]"#, id = SessionID(raw: "h1")
    _ = try room([], memory: &memory)
    let night = 8 * 3600.0
    #expect(try room([], agents: waits, later: night, memory: &memory).teams[0].waits == [id: .init(since: now.addingTimeInterval(night), isExact: false)])
  }

  /// The clock of this Mac was set back, so nobody knows how long the gap was.
  @Test func aClockThatWasSetBackProvesNothing() throws {
    var memory = RoomMemory()
    let waits = #"[{"sessionId":"h1","status":"waiting","cwd":"/work/map"}]"#
    _ = try room([], memory: &memory)
    #expect(try room([], agents: waits, later: -60, memory: &memory).teams[0].waits.values.map(\.isExact) == [false])
  }

  /// It waited before the gap too. When it has written something since, the owner answered and this is another question.
  @Test func aWaitGoesOnAcrossAGapOnlyWhenNothingHappened() throws {
    let waits = #"[{"sessionId":"h1","status":"waiting","cwd":"/work/map"}]"#, id = SessionID(raw: "h1")
    func after(_ later: TimeInterval, said: TimeInterval, _ work: [String] = []) throws -> ControlRoom.Wait? {
      var memory = RoomMemory()
      _ = try room([], memory: &memory)
      _ = try room([], agents: waits, later: 30, memory: &memory)
      let said = "session\t\(Int(now.timeIntervalSince1970 + said))\t-\th1"
      return try room([said] + work, agents: waits, later: later, memory: &memory).teams[0].waits[id]
    }
    let first = ControlRoom.Wait(since: now.addingTimeInterval(30))
    #expect(try after(7200, said: 20) == first)
    #expect(try after(7200, said: 60) == .init(since: now.addingTimeInterval(7200), isExact: false))
    // A member was answered and asks again. The head has written nothing.
    #expect(try after(7200, said: 20, [record("a", ago: -7000)]) == .init(since: now.addingTimeInterval(7200), isExact: false))
    // The second reply took longer, so the same row seems to be a little newer.
    #expect(try after(7200, said: 34) == first)
    // A head can write something while a member asks.
    #expect(try after(60, said: 50) == first)
  }

  @Test func membersComeFromTheirFiles() throws {
    let read = try report([
      "member", #"|name: "bram""#, "|description: >", "|  Reads the code", "|  before it goes out.", "|color: blue", "|tools: Read, Grep",
      "member", "member", "|nam", "member", "|description: has no name",
    ])
    #expect(read.folders[0].members.map(\.name) == ["tovan", "suri", "bram"])
    let bram = try #require(read.folders[0].members.last)
    #expect(bram.role == "Reads the code before it goes out." && bram.color == "blue")
  }

  @Test func aNameThatCannotBeReadCostsThatName() throws {
    let json = #"{"controlRoom":{"host":"harbor","root":"~/work/","names":{"a":{"team":"Compass"},"b":"Signal","c":{"head":3}}}}"#
    let config = try JSONDecoder().decode(AvatarConfig.self, from: Data(json.utf8))
    #expect(config.controlRoom == ControlRoomSettings(host: "harbor", root: "~/work", names: ["a": .init(team: "Compass")]))
    #expect(!config.controlRoomIsUnusable && config.byFolder.isEmpty)
  }

  @Test(arguments: ["~", "~/"]) func theHomeFolderCanBeTheRoot(root: String) throws {
    let json = #"{"host":"harbor","root":"\#(root)"}"#
    #expect(try JSONDecoder().decode(ControlRoomSettings.self, from: Data(json.utf8)).root == "~")
  }

  @Test func settingsThatCannotBeUsedCostOnlyThemselves() throws {
    func read(_ room: String) throws -> AvatarConfig {
      try JSONDecoder().decode(AvatarConfig.self, from: Data(#"{"byFolder":{},"hosts":["harbor"],"controlRoom":\#(room)}"#.utf8))
    }
    let whole = try read(#"{"host":"harbor","root":"~/work","names":{"map":{"team":"Compass","head":"Mira"}}}"#)
    #expect(whole.controlRoom?.names["map"] == .init(team: "Compass", head: "Mira"))
    #expect(try JSONDecoder().decode(AvatarConfig.self, from: JSONEncoder().encode(whole)) == whole)
    for bad in [#"{"host":"-oProxyCommand=x","root":"/w"}"#, #"{"host":"harbor","root":"/"}"#, #"{"host":"harbor","root":"work"}"#, #"{"host":"harbor"}"#, "3"] {
      let config = try read(bad)
      #expect(config.controlRoom == nil && config.controlRoomIsUnusable && config.hosts == ["harbor"])
    }
  }
}

extension MemberState {
  fileprivate var isBroken: Bool { if case .broken = self { true } else { false } }
}
