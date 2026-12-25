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
      avatar: { .initials($0) })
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
  private func file(_ project: String, _ config: AvatarConfig) -> String? {
    guard case .picture(let url, _) = resolveAvatar(projectRoot: project, config, dir: dir) else { return nil }
    return url.path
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
    #expect(resolveAvatar(projectRoot: "/dev/app", config, dir: dir) == .picture(URL(filePath: "/avatars/app.png"), crop))
  }

  @Test func theDefaultPictureComesBeforeInitials() {
    var config = AvatarConfig()
    #expect(resolveAvatar(projectRoot: "/x/agent-huddle", config, dir: dir) == .initials("AH"))
    config.defaultPicture = .init(file: "d.png", crop: .init())
    #expect(file("/x/agent-huddle", config) == "/avatars/d.png")
  }

  @Test(arguments: [
    ("/x/agent-huddle", "AH"), ("/x/web", "WE"), ("/x/one_two_three", "OT"), ("/x/.config", "CO"), ("/x/a", "A"),
    ("/", "?"), ("", "?"),
  ])
  func initials(project: String, expected: String) {
    #expect(resolveAvatar(projectRoot: project, .init(), dir: dir) == .initials(expected))
  }

  @Test func worktreesBelongToTheirProject() {
    #expect(projectRoot(of: "/dev/app/.claude/worktrees/fix-1") == "/dev/app")
    #expect(projectRoot(of: "/dev/app/") == "/dev/app")
    #expect(projectRoot(of: "/dev/app") == "/dev/app")
  }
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
