import Foundation
import HuddleCore
import Testing

@Suite struct SessionMergeTests {
  private func merge(
    _ agents: String, desktop: [String] = [], transcripts: [String: TranscriptState] = [:],
    requests: [PendingRequest] = [], cwds: [String: String] = [:]
  ) throws -> [Session] {
    let files = desktop.compactMap { DesktopEntry.parse(Data($0.utf8)) }
    return mergeSessions(
      agents: try #require(AgentEntry.parseList(Data(agents.utf8))),
      desktop: Dictionary(uniqueKeysWithValues: files.map { ($0.session, $0) }),
      transcripts: Dictionary(uniqueKeysWithValues: transcripts.map { (SessionID(raw: $0.key), $0.value) }),
      requests: requests,
      requestCwds: Dictionary(uniqueKeysWithValues: cwds.map { (SessionID(raw: $0.key), $0.value) }),
      picture: { _, _, root in (.initials(root), nil) })
  }

  @Test func desktopGivesTitleLinkAndProject() throws {
    let sessions = try merge(
      #"[{"sessionId":"a","kind":"interactive","status":"busy","cwd":"/p/app/.claude/worktrees/fix-1","name":"app-3f"}]"#,
      desktop: [#"{"sessionId":"local_1-2","cliSessionId":"a","title":"Fix login","originCwd":"/p/app"}"#])
    #expect(sessions.map(\.title) == ["Fix login"])
    #expect(sessions[0].kind == .desktop(localID: "local_1-2"))
    #expect(sessions[0].open == .deepLink(URL(string: "claude://claude.ai/epitaxy/local_1-2")!))
    #expect(sessions[0].projectRoot == "/p/app")
    #expect(sessions[0].state == .working)
  }

  @Test func aStrangeDesktopIDGivesNoLink() throws {
    let sessions = try merge(
      #"[{"sessionId":"a","kind":"interactive","cwd":"/p"}]"#,
      desktop: [#"{"sessionId":"local_1&x=2","cliSessionId":"a"}"#])
    #expect(sessions[0].open == .none)
  }

  @Test func terminalAndBackgroundSessions() throws {
    let sessions = try merge("""
      [{"sessionId":"a","kind":"interactive","status":"idle","cwd":"/p/one"},
       {"sessionId":"b","id":"b1","kind":"background","state":"done","cwd":"/p/two","name":"nightly"}]
      """)
    #expect(sessions.map(\.kind) == [.terminal, .background(jobID: "b1")])
    #expect(sessions.map(\.open) == [.none, .terminalAttach(jobID: "b1")])
    #expect(sessions.map(\.title) == ["one", "nightly"])
  }

  @Test(arguments: [
    (#""status":"busy""#, SessionState.working), (#""status":"idle""#, .idle),
    (#""status":"waiting","waitingFor":"dialog open""#, .waiting("dialog open")),
    (#""state":"working""#, .working), (#""state":"blocked""#, .waiting("input needed")),
    (#""status":"idle","state":"done""#, .done), (#""state":"failed""#, .failed), (#""state":"stopped""#, .gone),
    (#""status":"brand new""#, .idle), (#""status":7"#, .idle),
  ])
  func states(fields: String, expected: SessionState) throws {
    #expect(try merge(#"[{"sessionId":"a","cwd":"/p",\#(fields)}]"#)[0].state == expected)
  }

  @Test func anOpenRequestDecidesTheState() throws {
    var asked = try request(tool: "Bash", input: bash)
    let busy = #"[{"sessionId":"s1","status":"busy","cwd":"/p"}]"#
    #expect(try merge(busy, requests: [asked, asked])[0].state == .needsAnswer(2))
    asked.phase = .suspect("x")
    #expect(try merge(busy, requests: [asked])[0].state == .working)
    asked.phase = .sent(.allow)
    #expect(try merge(busy, requests: [asked])[0].state == .working)
  }

  /// A request comes over the socket of this Mac, so its session is here, whatever another computer lists.
  @Test func aSessionOfThisMacWinsOverTheSameOneElsewhere() throws {
    let list = Data(#"[{"sessionId":"s1","status":"waiting","cwd":"/there"},{"pid":7,"cwd":"/x"},{"sessionId":"b","id":"j","kind":"background","cwd":"/y"}]"#.utf8)
    let remote = try #require(AgentEntry.parseList(list, host: "studio"))
    let sessions = mergeSessions(
      agents: try #require(AgentEntry.parseList(Data(#"[{"pid":7,"cwd":"/x"}]"#.utf8))), remote: remote, desktop: [:],
      transcripts: [:], requests: [try request(tool: "Bash", input: bash)], requestCwds: [SessionID(raw: "s1"): "/here"],
      picture: { _, _, root in (.initials(root), nil) })
    #expect(sessions.map(\.cwd) == ["/x", "/here", "/x", "/y"])
    #expect(sessions.map(\.host) == [nil, nil, "studio", "studio"])
    #expect(sessions[1].state == .needsAnswer(1))
    #expect(sessions[3].kind == .background(jobID: "j") && sessions[3].open == .none)
  }

  @Test func aRequestHasARowEvenWhenTheListLacksIt() throws {
    var asked = try request(tool: "Bash", input: bash)
    #expect(try merge("[]", requests: [asked], cwds: ["s1": "/p/app"]).map(\.title) == ["app"])
    asked.phase = .released(.dismissed)
    #expect(try merge("[]", requests: [asked]).isEmpty)
  }

  @Test func theLastStepIsCheckedOffOnceTheSessionIsIdle() throws {
    var transcript = TranscriptState()
    transcript.apply(.step(.replace([Step(text: "A", status: .completed), Step(text: "B", status: .inProgress)])))
    func session(_ status: String) throws -> Session {
      try merge(#"[{"sessionId":"a","status":"\#(status)","cwd":"/p"}]"#, transcripts: ["a": transcript])[0]
    }
    #expect(try session("busy").steps.progress?.done == 1)
    #expect(try session("busy").nowDoing == "B")
    #expect(try session("idle").steps.progress?.done == 2)
    #expect(try session("idle").nowDoing == nil)
  }

  @Test func strangeListsCostRowsNotCrashes() throws {
    #expect(AgentEntry.parseList(Data("Error: no".utf8)) == nil)
    #expect(AgentEntry.parseList(Data(#"{"sessions":[]}"#.utf8)) == nil)
    #expect(try merge(#"[1,{"x":2},{"pid":5,"cwd":"/p"},{"sessionId":"a"},{"sessionId":"a"}]"#).map(\.id.raw) == ["pid-5", "a"])
  }
}

@Suite struct AvatarRuleTests {
  private let dir = URL(filePath: "/avatars")
  private func resolve(_ project: String, _ config: AvatarConfig, keys: [String] = ["one"]) -> (avatar: AvatarRef, owner: PictureOwner?) {
    resolveAvatar(session: SessionID(raw: "one"), keys: keys, projectRoot: project, config, dir: dir)
  }
  private func file(_ project: String, _ config: AvatarConfig, keys: [String] = ["one"]) -> String? {
    resolve(project, config, keys: keys).avatar.picture?.url.path
  }

  @Test func theLongestFolderWins() {
    let crop = AvatarCrop(centerX: 0.2, centerY: 0.3, zoom: 2)
    let config = AvatarConfig(byFolder: [
      "/dev": .init(file: "dev.png", crop: .init()), "/dev/app": .init(file: "app.png", crop: crop),
    ])
    #expect(file("/dev/app", config) == "/avatars/app.png")
    #expect(file("/dev/app/sub", config) == "/avatars/app.png")
    #expect(file("/dev/application", config) == "/avatars/dev.png")
    #expect(file("/other", config) == nil)
    #expect(resolve("/dev/app", config).avatar == .picture(Picture(url: URL(filePath: "/avatars/app.png"), crop: crop)))
  }

  @Test func theSessionComesBeforeTheFolderTheDefaultAndInitials() {
    var config = AvatarConfig(
      defaultPicture: .init(file: "d.png", crop: .init()), byFolder: ["/dev/app": .init(file: "app.png", crop: .init())],
      bySession: ["one": .init(file: "one.png", crop: .init()), "two": .init(file: "two.png", crop: .init())])
    #expect(file("/dev/app", config) == "/avatars/one.png" && resolve("/dev/app", config).owner == .session(SessionID(raw: "one")))
    config.bySession["one"] = nil
    #expect(file("/dev/app", config) == "/avatars/app.png" && resolve("/dev/app", config).owner == .project("/dev/app"))
    // The picture of a folder further up is not this project's to take away.
    #expect(file("/dev/app/sub", config) == "/avatars/app.png" && resolve("/dev/app/sub", config).owner == nil)
    config.byFolder = [:]
    #expect(file("/dev/app", config) == "/avatars/d.png" && resolve("/dev/app", config).owner == nil)
    config.defaultPicture = nil
    #expect(resolve("/dev/app", config).avatar == .initials("AP") && resolve("/dev/app", config).owner == nil)
  }

  @Test func theFirstKeyWithAPictureCounts() {
    let config = AvatarConfig(bySession: ["room": .init(file: "room.png", crop: .init()), "one": .init(file: "one.png", crop: .init())])
    #expect(file("/x", config, keys: ["room", "one"]) == "/avatars/room.png")
    #expect(file("/x", config, keys: ["elsewhere", "one"]) == "/avatars/one.png")
    #expect(file("/x", config, keys: ["elsewhere"]) == nil)
  }

  @Test(arguments: [
    ("/x/agent-huddle", "AH"), ("/x/web", "WE"), ("/x/one_two_three", "OT"), ("/x/.config", "CO"), ("/x/a", "A"),
    ("/", "?"), ("", "?"),
  ])
  func initials(project: String, expected: String) {
    #expect(resolve(project, .init()).avatar == .initials(expected))
  }

  @Test func worktreesBelongToTheirProject() {
    #expect(projectRoot(of: "/dev/app/.claude/worktrees/fix-1") == "/dev/app")
    #expect(projectRoot(of: "/dev/app/") == "/dev/app")
    #expect(projectRoot(of: "/dev/app") == "/dev/app")
  }
}

@Suite struct TileColorTests {
  private func decode(_ json: String) -> TileColor? { try? JSONDecoder().decode(TileColor.self, from: Data(json.utf8)) }

  @Test func aColourIsStoredAsText() throws {
    #expect(String(decoding: try JSONEncoder().encode(TileColor(hex: 0x0EA5E9)), as: UTF8.self) == ##""#0EA5E9""##)
    #expect(decode(##""#0ea5e9""##) == TileColor(hex: 0x0EA5E9))
  }

  @Test(arguments: [##""0EA5E9""##, ##""#FFF""##, ##""#GG0000""##, ##""#+12345""##, ##""#0EA5E9FF""##, #""""#, "7", "null"])
  func anythingElseIsNoColour(json: String) { #expect(decode(json) == nil) }
}

@Suite struct AppLookTests {
  @Test(arguments: [
    (nil, "Agent Huddle"), ("", "Agent Huddle"), (" \n\t ", "Agent Huddle"), ("  ห้อง   นกฮูก\n", "ห้อง นกฮูก"),
    (String(repeating: "ก", count: 60), String(repeating: "ก", count: 40)), ("a\u{202E}b", "a⟨U+202E⟩b"),
  ] as [(String?, String)])
  func namesAreTidied(raw: String?, name: String) { #expect(AppLook(name: raw).name == name) }
}

@Suite struct PlanUsageTests {
  private func parse(_ text: String) -> PlanUsage? { PlanUsage.parse(Data(text.utf8)) }

  @Test func readsWhatTheModWrites() throws {
    let usage = try #require(parse(
      #"{"at":"2026-12-25T04:19:10.463Z","limits":[{"kind":"seven_day","percentUsed":73.5,"resetsAt":"2026-12-27T09:00:00.000Z"},{"kind":"new_one","percentUsed":1}]}"#))
    #expect(usage.limits.map(\.kind) == ["seven_day", "new_one"] && usage.limits[0].percent == 73.5)
    let reset = try #require(usage.limits[0].resetsAt)
    #expect(usage.current(at: reset.addingTimeInterval(-1)) == usage)
    #expect(usage.current(at: reset)?.limits.map(\.kind) == ["new_one"])
  }

  @Test func theAgeIsThatOfTheOldestFigure() throws {
    let usage = try #require(parse(
      #"{"at":"2026-12-25T04:00:00Z","limits":[{"kind":"a","percentUsed":1,"at":"2026-12-25T04:00:00Z"},{"kind":"b","percentUsed":2,"at":"2026-12-25T01:00:00Z"}]}"#))
    #expect(usage.at == (try Date("2026-12-25T01:00:00Z", strategy: .iso8601)))
  }

  @Test(arguments: [
    "", "{", "[]", #"{"at":"2026-12-25T04:19:10Z","limits":[]}"#, #"{"limits":[{"kind":"a","percentUsed":1}]}"#,
    #"{"at":"2026-12-25T04:19:10Z","limits":[{"kind":"a","percentUsed":"many"},{"percentUsed":3},{"kind":"b","percentUsed":-1}]}"#,
  ])
  func anythingElseIsNoUsage(text: String) { #expect(parse(text) == nil) }
}
