import Foundation
import HuddleCore
import Testing

@testable import HuddleBroker

/// The teams of another computer, read by the real script from real files.
@Suite struct TeamTests {
  let sandbox: Sandbox
  let home: URL
  /// Where the links in the path of the temporary folder lead, because Claude names its folders after that.
  let base: String

  init() throws {
    sandbox = try Sandbox()
    home = try sandbox.addHost("harbor", agents: "[]")
    try createPrivateFolder(home.appending(path: ".claude/projects"))
    try createPrivateFolder(home.appending(path: "work"))
    base = try #require(home.appending(path: "work").path.withCString { realpath($0, nil) }.map { String(cString: $0) })
    try configure(root: "~/work")
  }

  private func configure(root: String, hosts: String = "") throws {
    try write(#"{"byFolder":{},"hosts":[\#(hosts)],"controlRoom":{"host":"harbor","root":"\#(root)"}}"#, to: sandbox.paths.config)
  }

  private func write(_ text: String, to file: URL) throws {
    try createPrivateFolder(file.deletingLastPathComponent())
    try text.write(to: file, atomically: true, encoding: .utf8)
  }

  private func addMember(_ name: String, to team: String, of root: String = "work") throws {
    try write("---\nname: \(name)\ndescription: Reads\n---\nBody: x\n", to: home.appending(path: "\(root)/\(team)/.claude/agents/\(name).md"))
  }

  private func project(_ path: String) -> URL {
    home.appending(path: ".claude/projects/" + path.replacing(/[^A-Za-z0-9]/, with: "-"))
  }

  private func addRecord(_ id: String, _ meta: String, session: String = "h1", team: String, below: String = "") throws {
    let folder = project(base + "/" + team).appending(path: "\(session)/subagents/\(below)")
    try write(meta, to: folder.appending(path: "agent-\(id).meta.json"))
    let line = #"{"message":{"content":"say \"timestamp\":\"no\""},"timestamp":"2026-12-26T10:00:00.000Z"}"#
    try write(line + "\n", to: folder.appending(path: "agent-\(id).jsonl"))
  }

  private func setAgents(_ json: String) throws { try write(json, to: home.appending(path: "agents.json")) }

  @Test func aFolderWithMembersIsATeam() async throws {
    try addMember("tovan", to: "map")
    try addMember("veda", to: "group/signal")
    try addMember("deep", to: "a/b/c")
    try addMember("deeper", to: "a/b/c/d")
    try addMember("inside", to: "map/node_modules/x")
    try createPrivateFolder(home.appending(path: "work/notes/.claude/agents"))
    let (room, unreadable) = try #require(await sandbox.broker().teams())
    #expect(room.trouble == nil && unreadable == 0)
    #expect(room.teams.map(\.id) == ["a/b/c", "group/signal", "map"])
    #expect(room.teams.flatMap(\.members).map(\.id) == ["deep", "veda", "tovan"])
    #expect(room.center.id == "." && room.center.name == "work")
  }

  /// A worktree holds a copy of every member. A submodule has a file for `.git` as well, but is a project of its own.
  @Test func aWorktreeIsNoTeam() async throws {
    try addMember("tovan", to: "map")
    for copy in [".worktrees/one", "trees/two", "trees/three/team"] { try addMember("tovan", to: copy) }
    try write("gitdir: /x/map/.git/worktrees/two\n", to: home.appending(path: "work/trees/two/.git"))
    try write("gitdir: /x/map/.git/worktrees/three\n", to: home.appending(path: "work/trees/three/.git"))
    try addMember("sub", to: "part")
    try write("gitdir: ../.git/modules/part\n", to: home.appending(path: "work/part/.git"))
    #expect(try #require(await sandbox.broker().teams()).room.teams.map(\.id) == ["map", "part"])
  }

  @Test func whatEveryoneDoesComesFromTheRecords() async throws {
    for name in ["tovan", "suri", "bram", "noor"] { try addMember(name, to: "map") }
    try setAgents(#"[{"sessionId":"h1","status":"busy","cwd":"\#(base)/map"},{"sessionId":"c","status":"idle","cwd":"\#(base)"}]"#)
    try addRecord("a1", #"{"agentType":"tovan","description":"Chart"}"#, team: "map")
    try addRecord("a2", #"{"agentType":"suri","description":"Draw","finished":true}"#, team: "map")
    try addRecord("a3", #"{"agentType":"bram","description":"Check"}"#, session: "gone", team: "map")
    try addRecord("a4", #"{"agentType":"noor","description":"Look"}"#, team: "map", below: "workflows/wf_1")
    try addRecord("a5", #"{"agentType":"workflow-subagent"}"#, team: "map", below: "workflows/wf_1")
    try write(
      #"{"type":"started","agentId":"a4"}"# + "\n" + #"{"type":"result","key":"k","agentId":"a4","result":{"agentId":"a5"}}"# + "\n",
      to: project(base + "/map").appending(path: "h1/subagents/workflows/wf_1/journal.jsonl"))
    // Long enough ago that a mark could not still be on its way.
    let old = [FileAttributeKey.modificationDate: Date(timeIntervalSinceNow: -120)]
    try FileManager.default.setAttributes(old, ofItemAtPath: project(base + "/map").appending(path: "gone/subagents/agent-a3.jsonl").path)
    let team = try #require(await sandbox.broker().teams()).room.teams[0]
    let states = Dictionary(uniqueKeysWithValues: team.members.map { ($0.id, $0.state) })
    #expect(states["tovan"] == .working)
    guard case .done = states["suri"], case .broken = states["bram"], case .done = states["noor"] else {
      Issue.record("\(states)")
      return
    }
    #expect(team.helpers == 1 && team.head?.state == .working)
    #expect(team.members.first { $0.id == "tovan" }?.task == "Chart")
  }

  /// Nothing in a name may mean something to a shell, there or here.
  @Test(arguments: ["it's $(touch hit) `x` \"y\"", "งาน", "a\\tb", "-rf"])
  func oddNamesAreOnlyNames(name: String) async throws {
    let root = home.appending(path: "odd").appending(path: name)
    try createPrivateFolder(root)
    try addMember("tovan", to: name, of: "odd/\(name)")
    let text = String(decoding: try JSONEncoder().encode("~/odd/" + name), as: UTF8.self).dropFirst().dropLast()
    try configure(root: String(text))
    let resolved = try #require(root.path.withCString { realpath($0, nil) }.map { String(cString: $0) }) + "/" + name
    let folder = project(resolved).appending(path: "h1/subagents")
    try write(#"{"agentType":"tovan","finished":true}"#, to: folder.appending(path: "agent-a.meta.json"))
    try write("{}\n", to: folder.appending(path: "agent-a.jsonl"))
    let team = try #require(await sandbox.broker().teams()).room.teams.first
    #expect(team?.id == name && team?.members.map(\.id) == ["tovan"])
    guard case .done = team?.members.first?.state else {
      Issue.record("\(String(describing: team))")
      return
    }
    #expect(!FileManager.default.fileExists(atPath: home.appending(path: "hit").path))
  }

  /// The sessions in the window must not depend on the folder of the teams.
  @Test func withoutTheFolderTheSessionsStillCome() async throws {
    try setAgents(#"[{"sessionId":"r1","status":"busy","cwd":"/p/shop"}]"#)
    try configure(root: "~/nowhere", hosts: #""harbor""#)
    let broker = sandbox.broker(poll: 0.2)
    try await broker.start()
    let snapshot = try await broker.first { $0.controlRoom?.trouble != nil }
    #expect(snapshot.controlRoom?.trouble == .unreadable && snapshot.controlRoom?.readAt == nil)
    #expect(snapshot.sessions.map(\.id.raw) == ["r1"] && snapshot.hosts == [RemoteHost(name: "harbor", isOn: true, contact: .ok)])
    await broker.stop()
  }

  /// The owner did not ask for its sessions among the others.
  @Test func theComputerOfTheTeamsNeedNotBeSwitchedOn() async throws {
    try addMember("tovan", to: "map")
    try setAgents(#"[{"sessionId":"h1","status":"waiting","cwd":"\#(base)/map"}]"#)
    try write("Host harbor\n", to: sandbox.paths.sshConfig)
    let broker = sandbox.broker(poll: 0.2)
    try await broker.start()
    let snapshot = try await broker.first { $0.controlRoom?.teams.isEmpty == false }
    #expect(snapshot.controlRoom?.teams[0].head?.state == .waiting("input needed"))
    #expect(snapshot.sessions.isEmpty && snapshot.hosts.allSatisfy { !$0.isOn && $0.contact == .never })
    await broker.stop()
  }

  /// What was true then stays on show with its time, and nothing in it goes on.
  @Test func afterOneFailedLookEverythingIsAboutThen() async throws {
    try addMember("tovan", to: "map")
    try setAgents(#"[{"sessionId":"h1","status":"busy","cwd":"\#(base)/map"}]"#)
    try addRecord("a1", #"{"agentType":"tovan"}"#, team: "map")
    let broker = sandbox.broker(poll: 0.2)
    try await broker.start()
    _ = try await broker.first { $0.controlRoom?.teams.first?.members.first?.state == .working }
    let away = sandbox.folder.appending(path: "away")
    try FileManager.default.moveItem(at: home, to: away)
    let lost = try #require(try await broker.first { $0.controlRoom?.trouble != nil }.controlRoom)
    #expect(lost.trouble == .unreachable && lost.teams.map(\.members.first?.state) == [.working])
    try await Task.sleep(for: .seconds(1.5))
    #expect(try await broker.first { _ in true }.controlRoom == lost)
    try FileManager.default.moveItem(at: away, to: home)
    let back = try #require(try await broker.first { $0.controlRoom?.trouble == nil }.controlRoom)
    #expect(try #require(back.readAt) > #require(lost.readAt))
    await broker.stop()
  }

  /// Opening the room must not wait for the end of a long pause.
  @Test func itIsReadMoreOftenWhileSomebodyLooks() async throws {
    try addMember("tovan", to: "map")
    var options = Broker.Options()
    (options.busyPoll, options.idlePoll) = (1, 60)
    let broker = Broker(paths: sandbox.paths, options: options)
    try await broker.start()
    let first = try #require(try await broker.first { $0.controlRoom?.readAt != nil }.controlRoom?.readAt)
    try await Task.sleep(for: .seconds(2.5))
    #expect(sandbox.sshCalls.count == 1)
    await broker.setRoomOpen(true)
    _ = try await broker.first { $0.controlRoom?.readAt.map { $0 > first } == true }
    await broker.setRoomOpen(false)
    try await Task.sleep(for: .seconds(1.5))
    let calls = sandbox.sshCalls.count
    try await Task.sleep(for: .seconds(2.5))
    #expect(sandbox.sshCalls.count == calls)
    await broker.stop()
  }

  @Test func picturesComeFromTheFolderOfTheOwner() async throws {
    try addMember("tovan", to: "map")
    try addMember("x..", to: "map")
    try write("not read here", to: sandbox.paths.people.appending(path: "tovan.png"))
    try write("", to: sandbox.paths.support.appending(path: "x...png"))
    let members = try #require(await sandbox.broker().teams()).room.teams[0].members
    #expect(members.map { $0.picture?.lastPathComponent } == ["tovan.png", nil])
  }
}
