import Foundation
import Testing

@testable import HuddleCore

/// The rules that turn what was recorded into what somebody is doing.
@Suite struct ControlRoomTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)
  private let settings = ControlRoomSettings(host: "harbor", root: "~/work")

  private func record(
    _ id: String, by session: String = "h1", type: String = "tovan", ago: TimeInterval, workflow: Bool = false,
    cwd: String = "/work/map", meta: String = ""
  ) -> String {
    let kind = workflow ? "workflow" : "direct"
    return "record\t\(Int(now.timeIntervalSince1970 - ago))\t2027-01-15T07:00:00.000Z\t\(session)\t\(id)\t\(kind)\t\(cwd)\t"
      + #"{"agentType":"\#(type)","description":"Chart \#(id)"\#(meta)}"#
  }

  private func report(_ lines: [String], clock: TimeInterval = 0) throws -> TeamReport {
    let text = ["now\t\(Int(now.timeIntervalSince1970))", "root\t/work", "team\t-work-map\tmap",
      "member", "|name: tovan", "member", "|name: suri"] + lines + ["end", ""]
    return try #require(TeamReport.parse(Data(text.joined(separator: "\n").utf8), receivedAt: now.addingTimeInterval(clock)))
  }

  private func look(
    _ lines: [String], agents: String = #"[{"sessionId":"h1","status":"busy","cwd":"/work/map"}]"#, later: TimeInterval = 0,
    broken: BrokenWork = [:]
  ) throws -> (room: ControlRoom, broken: BrokenWork) {
    let list = try #require(AgentEntry.parseList(Data(agents.utf8), host: "harbor"))
    let rows = mergeSessions(
      agents: [], remote: list, desktop: [:], transcripts: [:], requests: [], requestCwds: [:]
    ) { _, _, _ in (.initials("M"), nil) }
    return controlRoom(
      settings, try report(lines), agents: list, sessions: rows, broken: broken, now: now.addingTimeInterval(later)
    ) { _ in nil }
  }

  private func room(
    _ lines: [String], agents: String = #"[{"sessionId":"h1","status":"busy","cwd":"/work/map"}]"#, later: TimeInterval = 0
  ) throws -> ControlRoom { try look(lines, agents: agents, later: later).room }

  private func tovan(
    _ lines: [String], agents: String = #"[{"sessionId":"h1","status":"busy","cwd":"/work/map"}]"#, later: TimeInterval = 0
  ) throws -> MemberState {
    try #require(try room(lines, agents: agents, later: later).teams.first?.members.first { $0.id == "tovan" }).state
  }

  @Test func eachRowOfTheTable() throws {
    let idle = #"[{"sessionId":"h1","status":"idle","cwd":"/work/map"}]"#
    func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
    #expect(try tovan([]) == .idle)
    #expect(try tovan([record("a", ago: 30)]) == .working)
    #expect(try tovan([record("a", ago: 700)]) == .quiet(since: ago(700)))
    #expect(try tovan([record("a", ago: 700)], agents: idle) == .broken(at: ago(700)))
    #expect(try tovan([record("a", ago: 700)], agents: "[]") == .broken(at: ago(700)))
    #expect(try tovan([record("a", ago: 700, meta: #","finished":true"#)]) == .done(at: ago(700)))
    #expect(try tovan([record("a", ago: 4000, meta: #","finished":true"#)]) == .idle)
    // Work inside a workflow has its mark in another file.
    #expect(try tovan([record("a", ago: 700, workflow: true), "result\ta"]) == .done(at: ago(700)))
    // A head that asks the owner something still waits for its member.
    let asks = #"[{"sessionId":"h1","status":"waiting","waitingFor":"permission prompt","cwd":"/work/map"}]"#
    #expect(try tovan([record("a", ago: 30)], agents: asks) == .working)
  }

  /// The mark is written a moment after the session is free again.
  @Test func oneThatJustEndedIsNotBrokenYet() throws {
    let idle = #"[{"sessionId":"h1","status":"idle","cwd":"/work/map"}]"#
    #expect(try tovan([record("a", ago: 5)], agents: idle) == .working)
    #expect(try tovan([record("a", ago: 5)], agents: idle, later: 30) == .broken(at: now.addingTimeInterval(-5)))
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
    #expect(try tovan([record("a", ago: 900), done]) == .done(at: now.addingTimeInterval(-5)))
    let member = try #require(try room([record("a", ago: 40), done]).teams[0].members.first)
    #expect(member.task == "Chart a")
  }

  /// A project that was moved has its history twice, and one record is one piece of work.
  @Test func whatIsThereTwiceCountsOnce() throws {
    let helper = record("a", type: "general-purpose", ago: 10)
    #expect(try room([helper, helper]).teams[0].helpers == 1)
    #expect(try report([helper, helper]).folders[0].records.count == 1)
  }

  @Test func helpersThatAreNoMembersAreCounted() throws {
    let team = try room([
      record("a", type: "workflow-subagent", ago: 10, workflow: true), record("b", type: "Explore", ago: 20),
      record("c", type: "Explore", ago: 20, meta: #","finished":true"#),
    ]).teams[0]
    #expect(team.helpers == 2 && team.members.allSatisfy { $0.state == .idle })
  }

  /// Claude may one day mark finished work in another way. Then nobody may be called broken for it.
  @Test func whenNoMarkIsLeftNobodyKnows() throws {
    let idle = #"[{"sessionId":"h1","status":"idle","cwd":"/work/map"}]"#
    let lost = ["a", "b", "c"].map { record($0, ago: 700) }
    #expect(try tovan(lost, agents: idle) == .unknown)
    #expect(try tovan(lost + [record("d", ago: 800, meta: #","finished":true"#)], agents: idle) == .broken(at: now.addingTimeInterval(-700)))
    // Marks of one kind say nothing about the other.
    #expect(try tovan(lost + [record("d", ago: 800, workflow: true), "result\td"], agents: idle) == .unknown)
  }

  @Test func aRecordThatMakesNoSenseCostsThatRecord() throws {
    let bad = "record\t1800000000\t-\th1\tx\tdirect\t/work/map\t{\"agentTy"
    let read = try report([bad, record("a", ago: 30)])
    #expect(read.unreadable == 1 && read.folders[0].records.map(\.id) == ["a"])
  }

  /// Teams that are missing at the end would look as if they were gone.
  @Test func aReportWithoutItsEndIsNone() {
    let text = "now\t1800000000\nroot\t/work\nteam\t-work-map\tmap\n"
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
    let moved = ["session\t1799999000\th1", "session\t1799999900\th2"]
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

  /// The owner stopped somebody and went on talking to the head, which is busy again.
  @Test func workThatBrokeOffStaysOverUntilItMovesAgain() throws {
    let idle = #"[{"sessionId":"h1","status":"idle","cwd":"/work/map"}]"#
    let first = try look([record("a", ago: 300)], agents: idle)
    #expect(first.broken == ["a": now.addingTimeInterval(-300)])
    let second = try look([record("a", ago: 300)], broken: first.broken)
    #expect(second.room.teams[0].members[0].state == .broken(at: now.addingTimeInterval(-300)) && second.broken == first.broken)
    let resumed = try look([record("a", ago: 10)], broken: second.broken)
    #expect(resumed.room.teams[0].members[0].state == .working && resumed.broken.isEmpty)
  }

  /// A head died with three members at work. The next one is busy and has finished some work already.
  @Test func marksOfABusySessionCountAsMarks() throws {
    let lost = ["a", "b", "c"].map { record($0, by: "old", type: "suri", ago: 900) }
    let done = record("d", ago: 60, meta: #","finished":true"#)
    let members = try room(lost + [done, record("e", ago: 3)]).teams[0].members
    #expect(members.map(\.state) == [.working, .broken(at: now.addingTimeInterval(-900))])
  }

  @Test func whoeverMovedJustNowWorksEvenWithoutAnyMark() throws {
    let lost = ["a", "b", "c"].map { record($0, by: "old", ago: 900) }
    #expect(try tovan(lost + [record("e", ago: 3)]) == .working)
    #expect(try tovan(lost + [record("e", ago: 90)]) == .unknown)
  }

  /// The project was moved with its history, and both places are teams. The copy that was left behind never ended.
  @Test func ofTwoCopiesTheOneThatWentOnCounts() throws {
    let stale = record("a", ago: 900, cwd: "/work/map")
    let whole = record("a", ago: 60, cwd: "/work/map", meta: #","finished":true"#)
    let other = ["team\t-work-new\tnew", "member", "|name: tovan"]
    let teams = try room([stale] + other + [whole]).teams
    #expect(teams.map { $0.members[0].state } == [.idle, .done(at: now.addingTimeInterval(-60))])
    let broken = "record\t1800000000\t-\th1\ta\tdirect\t/work/map\t{"
    let read = try report([broken] + other + [whole])
    #expect(read.unreadable == 0 && read.folders[1].records.map(\.id) == ["a"])
  }

  /// Claude keeps the history of both in one folder, because it turns every sign that is no letter or digit into a dash.
  @Test func twoTeamsThatShareAFolderKeepTheirOwnWork() throws {
    let work = record("a", ago: 5, cwd: "/work/ทีม"), member = ["member", "|name: tovan"]
    let lines = ["team\t-work----\tงาน"] + member + [work, "team\t-work----\tทีม"] + member + [work]
    let read = try report(lines)
    #expect(read.folders.map(\.path) == ["map", "งาน", "ทีม"] && read.folders.map(\.records.count) == [0, 0, 1])
  }

  @Test func recordsInAnotherShapeAreNotRest() throws {
    func odd(_ id: String, _ meta: String) -> String { "record\t1800000000\t-\th1\t\(id)\tdirect\t/work/map\t\(meta)" }
    let renamed = ["x", "y", "z"].map { odd($0, #"{"kind":"tovan"}"#) }
    #expect(try report(renamed).isForeign)
    #expect(try !report(renamed + [record("a", ago: 5)]).isForeign && !report([]).isForeign)
    // The owner stopped these before they were anybody.
    let stopped = try report(["x", "y", "z"].map { odd($0, #"{"stoppedByUser":true}"#) })
    #expect(!stopped.isForeign && stopped.unreadable == 0)
  }

  @Test(arguments: ["-1e300", "1e300", "nan", "-5", "99999999999999999999", "0"]) func aTimeThatIsNoneIsRefused(time: String) throws {
    let line = "record\t\(time)\t-\th1\ta\tdirect\t/work/map\t{\"agentType\":\"tovan\"}"
    let read = try report([line, "session\t\(time)\th1"])
    #expect(read.folders[0].records.isEmpty && read.movedAt.isEmpty)
    let text = "now\t\(time)\nroot\t/work\nend\n"
    #expect(TeamReport.parse(Data(text.utf8), receivedAt: now) == nil)
  }

  /// A folder named with a tab, and one that is there twice. Their members belong to nobody else.
  @Test func oddFoldersDoNotGiveTheirMembersAway() throws {
    let read = try report(["team\t-work-x-y\tx\ty", "member", "|name: zed", "team\t-work-map\tmap", "member", "|name: twice"])
    #expect(read.folders.map(\.path) == ["map", "x\ty"])
    #expect(read.folders.map { $0.members.map(\.name) } == [["tovan", "suri"], ["zed"]])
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

  @Test func settingsThatCannotBeUsedCostOnlyThemselves() throws {
    func read(_ room: String) throws -> AvatarConfig {
      try JSONDecoder().decode(AvatarConfig.self, from: Data(#"{"byFolder":{},"hosts":["harbor"],"controlRoom":\#(room)}"#.utf8))
    }
    let whole = try read(#"{"host":"harbor","root":"~/work","names":{"map":{"team":"Compass","head":"Mira"}}}"#)
    #expect(whole.controlRoom?.names["map"] == .init(team: "Compass", head: "Mira"))
    #expect(try JSONDecoder().decode(AvatarConfig.self, from: JSONEncoder().encode(whole)) == whole)
    for bad in [#"{"host":"-oProxyCommand=x","root":"/w"}"#, #"{"host":"harbor","root":"work"}"#, #"{"host":"harbor"}"#, "3"] {
      let config = try read(bad)
      #expect(config.controlRoom == nil && config.controlRoomIsUnusable && config.hosts == ["harbor"])
    }
  }
}
