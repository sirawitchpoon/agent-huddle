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
    // Sign by sign, as Claude does it, also for those that sit on top of a letter.
    let name = path.unicodeScalars.map { $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil) ? String($0) : "-" }
    return home.appending(path: ".claude/projects/" + name.joined())
  }

  private func addTranscript(_ session: String, in folder: String, minutesAgo: Double) throws {
    let file = project(base + (folder.isEmpty ? "" : "/" + folder)).appending(path: session + ".jsonl")
    try write("{}\n", to: file)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -minutesAgo * 60)], ofItemAtPath: file.path)
  }

  private func addRecord(_ id: String, _ meta: String, session: String = "h1", team: String, below: String = "") throws {
    let folder = project(base + "/" + team).appending(path: "\(session)/subagents/\(below)")
    try write(meta, to: folder.appending(path: "agent-\(id).meta.json"))
    let line = #"{"message":{"content":"say \"timestamp\":\"no\""},"cwd":"\#(base)/\#(team)","timestamp":"2026-12-26T10:00:00.000Z"}"#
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

  /// One of them is in no team, one below a team, and one was opened a moment ago and nothing was said in it yet.
  @Test func everySessionBelowTheRootHasItsTime() async throws {
    try addMember("tovan", to: "map")
    let sessions = [("in", "map"), ("below", "map/docs"), ("none", "notes/x"), ("center", ""), ("new", "map")]
    try setAgents("[" + sessions.map { #"{"sessionId":"\#($0)","status":"idle","cwd":"\#(base)/\#($1)"}"# }.joined(separator: ",") + "]")
    for (id, folder) in sessions where id != "new" { try addTranscript(id, in: folder, minutesAgo: id == "none" ? 3000 : 5) }
    let room = try #require(await sandbox.broker().teams()).room
    #expect(Set(room.teams[0].movedAt.keys.map(\.raw)) == ["in", "below"] && room.teams[0].sessions.count == 3)
    #expect(Set(room.center.movedAt.keys.map(\.raw)) == ["none", "center"])
    #expect(try #require(room.teams[0].movedAt[SessionID(raw: "in")]).timeIntervalSinceNow < -290)
  }

  /// awk ends at the first file that it cannot open.
  @Test func aMemberThatCannotBeReadHidesNobody() async throws {
    try addMember("alma", to: "map")
    try addMember("zoe", to: "map")
    let agents = home.appending(path: "work/map/.claude/agents")
    try FileManager.default.createSymbolicLink(at: agents.appending(path: "mid.md"), withDestinationURL: agents.appending(path: "gone.md"))
    try createPrivateFolder(agents.appending(path: "more.md"))
    #expect(try #require(await sandbox.broker().teams()).room.teams[0].members.map(\.id) == ["alma", "zoe"])
  }

  /// The disk of a Mac does not mind, but Claude knows its sessions by the real name.
  @Test func theRootMayBeTypedInAnotherCase() async throws {
    try addMember("tovan", to: "map")
    try setAgents(#"[{"sessionId":"h1","status":"waiting","cwd":"\#(base)/map"}]"#)
    try configure(root: "~/WORK/")
    #expect(try #require(await sandbox.broker().teams()).room.teams.first?.head?.id.raw == "h1")
  }

  /// A slow disk there, or a root with far too much below it.
  @Test func teamsThatTakeTooLongDoNotTakeTheSessionsAlong() async throws {
    try setAgents(#"[{"sessionId":"r1","status":"busy","cwd":"/p/shop"}]"#)
    try write("#!/bin/sh\nexec sleep 30\n", to: home.appending(path: "bin/find"))
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.appending(path: "bin/find").path)
    try configure(root: "~/work", hosts: #""harbor""#)
    var options = Broker.Options()
    (options.busyPoll, options.idlePoll, options.hostPatience) = (0.2, 0.2, 2)
    let broker = Broker(paths: sandbox.paths, options: options)
    try await broker.start()
    let snapshot = try await broker.first { !$0.sessions.isEmpty }
    #expect(snapshot.sessions.map(\.id.raw) == ["r1"] && snapshot.hosts.map(\.contact) == [.ok])
    #expect(snapshot.controlRoom?.trouble == .unreadable)
    // The next looks leave the teams alone, so they are quick again.
    let calls = sandbox.sshCalls.count
    try await Task.sleep(for: .seconds(1.5))
    #expect(sandbox.sshCalls.count > calls + 1)
    await broker.stop()
  }

  /// As much as another computer may send at most. A request of this Mac comes at the same time.
  @Test func aHugeRoomDoesNotHoldUpARequestHere() async throws {
    let deep = String(repeating: "deep/", count: 180)
    for team in 0..<55 { for member in 0..<30 { try addMember("m\(member)", to: "t\(team)") } }
    let rows = (0..<200).map { #"{"sessionId":"h\#($0)","status":"busy","cwd":"\#(base)/t\#($0 % 55)/\#(deep)"}"# }
    try setAgents("[" + rows.joined(separator: ",") + "]")
    try sandbox.setAgents(#"[{"sessionId":"s1","status":"waiting","cwd":"/p/shop"}]"#)
    let broker = sandbox.broker(poll: 0.2)
    try await broker.start()
    _ = try await broker.first { $0.controlRoom?.teams.count == 55 }
    let clock = ContinuousClock(), asked = clock.now
    let shim = try Shim(socket: sandbox.paths.socket)
    let request = try await broker.openRequest()
    #expect(await broker.answer(request.id, .allow, seenDigest: request.digest) == .sent)
    #expect(await shim.finish().stdout.contains("allow"))
    #expect(clock.now - asked < .seconds(2), "\(clock.now - asked)")
    await broker.stop()
  }

  /// The next save of anything, which can come without the owner doing something, must not cost what was typed by hand.
  @Test(arguments: [
    #""controlRoom":{"host":"harbor","root":"~"}"#, #""controlRoom":{"host":"harbor","root":"~/work","names":{"a":{"team":"A"},"b":"B"}}"#,
    #""gateLog":{"path":"~/x","asked":{"a":"b"},"note":"mine"},"my own":[1,2]"#,
  ])
  func whatWasTypedByHandSurvivesASave(part: String) async throws {
    try write("{\(part)}", to: sandbox.paths.config)
    try await sandbox.broker().setLook(AppLook(name: "Mine"))
    func object(_ data: Data) throws -> NSDictionary { try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary) }
    let (typed, saved) = (try object(Data("{\(part)}".utf8)), try object(Data(contentsOf: sandbox.paths.config)))
    for (key, value) in typed { #expect(saved[key] as? NSObject == value as? NSObject) }
    #expect(saved["appName"] as? String == "Mine")
    try await sandbox.broker().setLook(AppLook())
    #expect(try object(Data(contentsOf: sandbox.paths.config))["appName"] == nil)
  }

  @Test func settingsThatCannotBeUsedAreSaidToBeSo() async throws {
    try write(#"{"controlRoom":{"host":"harbor","root":"work"}}"#, to: sandbox.paths.config)
    #expect(try #require(await sandbox.broker().teams()).room.trouble == .settings)
    try write("{}", to: sandbox.paths.config)
    #expect(await sandbox.broker().teams() == nil)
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
    try write(
      #"{"controlRoom":{"host":"harbor","root":"~/work","names":{"map":{"picture":"tovan.png"}}}}"#, to: sandbox.paths.config)
    let team = try #require(await sandbox.broker().teams()).room.teams[0]
    #expect(team.members.map { $0.picture?.lastPathComponent } == ["tovan.png", nil])
    #expect(team.headPicture?.lastPathComponent == "tovan.png")
  }
}
