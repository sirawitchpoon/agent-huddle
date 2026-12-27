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

  /// A row the way Claude writes it: the time comes after the message, which may hold anything.
  private func row(_ minutesAgo: Double, cwd: String) -> String {
    let time = Date(timeIntervalSinceNow: -minutesAgo * 60).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    return #"{"message":{"content":"say \"timestamp\":\"2020-01-01T00:00:00.000Z\""},"timestamp":"\#(time)","cwd":"\#(cwd)"}"# + "\n"
  }

  private func addTranscript(_ session: String, in folder: String, minutesAgo: Double) throws {
    let cwd = base + (folder.isEmpty ? "" : "/" + folder)
    try write(row(minutesAgo, cwd: cwd), to: project(cwd).appending(path: session + ".jsonl"))
  }

  /// `project` is the folder that Claude keeps it in, when that is not the one the session ran in.
  private func addRecord(
    _ id: String, _ meta: String, session: String = "h1", in folder: String, below: String = "", minutesAgo: Double = 0
  ) throws {
    let cwd = base + (folder.isEmpty ? "" : "/" + folder)
    let place = project(cwd).appending(path: "\(session)/subagents/\(below)")
    try write(meta, to: place.appending(path: "agent-\(id).meta.json"))
    try write(row(minutesAgo + 3, cwd: cwd) + row(minutesAgo, cwd: cwd), to: place.appending(path: "agent-\(id).jsonl"))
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
    try addRecord("a1", #"{"agentType":"tovan","description":"Chart"}"#, in: "map")
    try addRecord("a2", #"{"agentType":"suri","description":"Draw","finished":true}"#, in: "map")
    try addRecord("a3", #"{"agentType":"bram","description":"Check"}"#, session: "gone", in: "map", minutesAgo: 2)
    try addRecord("a4", #"{"agentType":"noor","description":"Look"}"#, in: "map", below: "workflows/wf_1")
    try addRecord("a5", #"{"agentType":"workflow-subagent"}"#, in: "map", below: "workflows/wf_1")
    try write(
      #"{"type":"started","agentId":"a4"}"# + "\n" + #"{"type":"result","key":"k","agentId":"a4","result":{"agentId":"a5"}}"# + "\n",
      to: project(base + "/map").appending(path: "h1/subagents/workflows/wf_1/journal.jsonl"))
    let team = try #require(await sandbox.broker().teams()).room.teams[0]
    let states = Dictionary(uniqueKeysWithValues: team.members.map { ($0.id, $0.state) })
    #expect(states["tovan"] == .working)
    guard case .done = states["suri"], case .broken = states["bram"], case .done = states["noor"] else {
      Issue.record("\(states)")
      return
    }
    #expect(team.helpers.map(\.state) == [.working] && team.head?.state == .working && team.broken.map(\.id) == ["a3"])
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
    #expect(try abs(#require(room.teams[0].movedAt[SessionID(raw: "below")]).timeIntervalSinceNow + 300) < 10)
    #expect(Set(room.center.movedAt.keys.map(\.raw)) == ["none", "center"])
    #expect(try #require(room.teams[0].movedAt[SessionID(raw: "in")]).timeIntervalSinceNow < -290)
  }

  /// The member file lies above the folder that the session runs in, and the centre has no members at all.
  @Test func workOfASessionElsewhereBelowTheRootIsFound() async throws {
    try addMember("tovan", to: "map")
    try setAgents(#"[{"sessionId":"h1","status":"busy","cwd":"\#(base)/map/docs"},{"sessionId":"c1","status":"busy","cwd":"\#(base)"}]"#)
    try addRecord("a1", #"{"agentType":"tovan"}"#, in: "map/docs")
    try addRecord("a2", #"{"agentType":"Explore"}"#, session: "c1", in: "")
    let room = try #require(await sandbox.broker().teams()).room
    #expect(room.teams[0].members[0].state == .working && room.center.helpers.map(\.state) == [.working])
  }

  /// `/clear` gives the session a new id at once. The member goes on, and writes its next row only when its command ends.
  @Test func workGoesOnAfterAClear() async throws {
    try addMember("tovan", to: "map")
    try setAgents(#"[{"sessionId":"h2","status":"busy","cwd":"\#(base)/map"}]"#)
    try addRecord("a1", #"{"agentType":"tovan","description":"Long"}"#, session: "h1", in: "map", minutesAgo: 3)
    #expect(try #require(await sandbox.broker().teams()).room.teams[0].broken.count == 1)
    try write(
      #"{"agentType":"tovan","description":"Long"}"#, to: project(base + "/map").appending(path: "h2/subagents/agent-a1.meta.json"))
    let team = try #require(await sandbox.broker().teams()).room.teams[0]
    #expect(team.members[0].state == .working && team.broken.isEmpty)
  }

  /// It ended a moment less than a day ago, and the search for the teams takes longer than that moment. The record and the
  /// mark of its end must turn old together, or it looks as if it had broken off.
  @Test func finishedWorkDoesNotBreakWhenItTurnsADayOld() async throws {
    try addMember("tovan", to: "map")
    try setAgents(#"[{"sessionId":"h1","status":"idle","cwd":"\#(base)/map"}]"#)
    let find = home.appending(path: "bin/find")
    try write("#!/bin/sh\nsleep 0.7\nexec /usr/bin/find \"$@\"\n", to: find)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: find.path)
    let folder = project(base + "/map").appending(path: "h1/subagents/workflows/wf_1")
    for left in [0.6, 1.2, 1.8] {
      try addRecord("a1", #"{"agentType":"tovan"}"#, in: "map", below: "workflows/wf_1", minutesAgo: 1440 - left / 60)
      let journal = folder.appending(path: "journal.jsonl")
      try write(#"{"type":"result","agentId":"a1"}"# + "\n", to: journal)
      for file in [journal, folder.appending(path: "agent-a1.jsonl")] {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: left - 86400)], ofItemAtPath: file.path)
      }
      let team = try #require(await sandbox.broker().teams(withResults: false)).room.teams[0]
      #expect(team.broken.isEmpty && team.members[0].state == .idle, "\(left): \(team.members[0].state)")
      guard case .done = team.members[0].work.first?.state else {
        Issue.record("\(left): \(team.members[0].work)")
        continue
      }
    }
  }

  /// One agent of a workflow failed while the others go on. The result of another one tells about it.
  @Test func workThatFailedInAWorkflowIsOver() async throws {
    for name in ["tovan", "suri"] { try addMember(name, to: "map") }
    try setAgents(#"[{"sessionId":"h1","status":"busy","cwd":"\#(base)/map"}]"#)
    try addRecord("a1", #"{"agentType":"tovan"}"#, in: "map", below: "workflows/wf_1", minutesAgo: 5)
    try addRecord("a2", #"{"agentType":"suri"}"#, in: "map", below: "workflows/wf_1")
    let rows = [
      #"{"type":"started","agentId":"a1"}"#, #"{"type":"failed","key":"k","agentId":"a1","marksFollowers":true}"#,
      #"{"type":"result","agentId":"a2","result":{"type":"failed","agentId":"a2"}}"#, #"{"type":"res"#,
    ]
    try write(rows.joined(separator: "\n"), to: project(base + "/map").appending(path: "h1/subagents/workflows/wf_1/journal.jsonl"))
    let states = try #require(await sandbox.broker().teams()).room.teams[0].members.map(\.state)
    guard case .done = states[0], case .broken = states[1] else {
      Issue.record("\(states)")
      return
    }
  }

  /// Claude finds them in folders below, and behind a link.
  @Test func membersMayLieDeeperOrBehindALink() async throws {
    try addMember("tovan", to: "map")
    try write("---\nname: veda\n---\n", to: home.appending(path: "work/map/.claude/agents/more/veda.md"))
    try write("---\nname: bram\n---\n", to: home.appending(path: "shared/agents/bram.md"))
    try createPrivateFolder(home.appending(path: "work/linked"))
    try FileManager.default.createSymbolicLink(
      at: home.appending(path: "work/linked/.claude"), withDestinationURL: home.appending(path: "shared"))
    let teams = try #require(await sandbox.broker().teams()).room.teams
    #expect(teams.map(\.id) == ["linked", "map"] && teams.map { $0.members.map(\.id) } == [["bram"], ["veda", "tovan"]])
  }

  /// The loop that looks for a worktree around it had no end.
  @Test func aLineBreakInANameHoldsNothingUp() async throws {
    try addMember("tovan", to: "map")
    try addMember("lost", to: "old\nnotes")
    let start = ContinuousClock.now
    #expect(try #require(await sandbox.broker().teams()).room.teams.map(\.id) == ["map"])
    #expect(ContinuousClock.now - start < .seconds(5))
  }

  /// "No teams" would sound as if somebody had looked.
  @Test func aRootThatCannotBeListedIsNotEmpty() async throws {
    try addMember("tovan", to: "map")
    let root = home.appending(path: "work").path
    try FileManager.default.setAttributes([.posixPermissions: 0o311], ofItemAtPath: root)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root) }
    #expect(await sandbox.broker().teams()?.room.trouble == .unreadable)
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

  /// The file is gone, half typed, or has something in it that only one of the two ways to read JSON lets pass.
  @Test(arguments: [nil, #"{"controlRoom":{"#, "{\"controlRoom\":{\"host\":\"harbor\",\"root\":\"~/work\",\"names\":{\"a\":{\"head\":\"x\ty\"}}}}"])
  func whatIsInMemoryOutlivesTheFile(then: String?) async throws {
    let gate = #""gateLog":{"path":"~/x","asked":{"a":"b"}}"#
    try write(#"{"controlRoom":{"host":"harbor","root":"~/work"},\#(gate)}"#, to: sandbox.paths.config)
    let broker = sandbox.broker()
    if let then { try write(then, to: sandbox.paths.config) } else { try FileManager.default.removeItem(at: sandbox.paths.config) }
    try await broker.setLook(AppLook(name: "Mine"))
    let saved = try JSONDecoder().decode(AvatarConfig.self, from: Data(contentsOf: sandbox.paths.config))
    #expect(saved.controlRoom?.root == "~/work" && saved.gateLog?.path == "~/x" && saved.appName == "Mine")
    let kept = try FileManager.default.contentsOfDirectory(atPath: sandbox.folder.path).filter { $0.hasPrefix("config-unreadable") }
    #expect(kept.count == (then == nil ? 0 : 1))
  }

  @Test func aFileThatCannotBeReadIsSaidToBeSo() async throws {
    try write(#"{"byFolder":{} "controlRoom":{"host":"harbor","root":"~/work"}}"#, to: sandbox.paths.config)
    #expect(await sandbox.broker().teams()?.room.trouble == .file)
    try write(#"{"gateLog":{"path":3},"controlRoom":{"host":"harbor","root":"~/work"}}"#, to: sandbox.paths.config)
    #expect(await sandbox.broker().teams()?.room.trouble == nil)
    #expect(await sandbox.broker().diagnose().gateLogReadable == false)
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
    try addRecord("a1", #"{"agentType":"tovan"}"#, in: "map")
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
    #expect(team.members.map { $0.picture?.url.lastPathComponent } == ["tovan.png", nil])
    #expect(team.headPicture?.url.lastPathComponent == "tovan.png" && team.headPicture?.modified != nil)
  }
}
