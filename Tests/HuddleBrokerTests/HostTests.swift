import Foundation
import HuddleCore
import Testing

@testable import HuddleBroker

private let working = #"[{"sessionId":"r1","status":"busy","cwd":"/p/shop","name":"shop-1f"}]"#

/// Sessions of other computers, seen from outside the broker.
@Suite struct HostTests {
  let sandbox: Sandbox
  init() throws {
    sandbox = try Sandbox()
    try sandbox.setAgents(#"[{"sessionId":"s1","status":"waiting","cwd":"/p/shop"}]"#)
  }

  private func contact(_ snapshot: Snapshot) -> RemoteHost.Contact? {
    snapshot.hosts.first { $0.name == "studio" }?.contact
  }

  @Test func theyShowUpWithTheNameOfTheComputer() async throws {
    try sandbox.addHost("studio", agents: """
      [{"sessionId":"r1","status":"busy","cwd":"/p/shop"},
       {"sessionId":"r2","status":"waiting","cwd":"/p/shop"},
       {"sessionId":"r3","id":"job1","kind":"background","state":"working","cwd":"/p/nightly"}]
      """)
    try sandbox.addDesktopFile(room: "local_7", session: "r2", title: "Move the shop")
    let broker = sandbox.broker()
    try await broker.start()
    #expect(try await broker.first { !$0.sessions.isEmpty }.sessions.map(\.host) == [nil])
    try await broker.setHost("studio", on: true)
    let snapshot = try await broker.first { $0.sessions.count == 4 }
    #expect(snapshot.sessions.map(\.host) == [nil, "studio", "studio", "studio"])
    #expect(snapshot.sessions.map(\.title) == ["shop", "shop", "Move the shop", "nightly"])
    #expect(snapshot.sessions.map(\.state) == [.waiting("input needed"), .working, .waiting("input needed"), .working])
    // `claude attach` would look for the job on this Mac.
    let link = URL(string: "claude://claude.ai/epitaxy/local_7")!
    #expect(snapshot.sessions.map(\.open) == [.none, .none, .deepLink(link), .none])
    #expect(snapshot.hosts == [RemoteHost(name: "studio", isOn: true, contact: .ok)])
    await broker.stop()
  }

  @Test func theirStepsAndWhatTheyDoShowUp() async throws {
    let folder = try sandbox.addHost("studio", agents: working).appending(path: ".claude/projects/-p-shop")
    try createPrivateFolder(folder)
    let broker = sandbox.broker(poll: 0.2)
    try await broker.setHost("studio", on: true)
    try await broker.start()
    // One without a transcript is still a session.
    #expect(try await broker.first { $0.sessions.count == 2 }.sessions[1].steps.progress == nil)
    let plan = #"{"todos":[{"content":"Pack","status":"completed"},{"content":"Move","status":"in_progress"},{"content":"Unpack"}]}"#
    try #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t","name":"TodoWrite","input":\#(plan)}]}}"#
      .appending("\n").write(to: folder.appending(path: "r1.jsonl"), atomically: true, encoding: .utf8)
    let session = try await broker.first { $0.sessions.contains { $0.nowDoing != nil } }.sessions[1]
    #expect(session.host == "studio" && session.nowDoing == "Move")
    #expect(session.steps.progress.map { [$0.done, $0.total] } == [1, 3])
    await broker.stop()
  }

  @Test func whatTheOwnerSwitchedOnIsWatchedAfterARestart() async throws {
    try sandbox.addHost("studio", agents: working)
    try await sandbox.broker().setHost("studio", on: true)
    #expect(sandbox.sshCalls.isEmpty)
    let broker = sandbox.broker()
    try await broker.start()
    _ = try await broker.first { $0.sessions.contains { $0.host == "studio" } }
    await broker.stop()
    #expect(await sandbox.broker().list().map(\.host) == [nil, "studio"])
    #expect(await sandbox.broker().diagnose().hosts.map(\.sessions) == [1])
  }

  /// The computer sleeps, or the network drops what is sent to it. We give up on it after 10 s, so whatever waits for it
  /// takes longer than the 5 s here. The other tests run at the same time and slow everything down.
  @Test func oneThatHangsHoldsUpNothing() async throws {
    let home = try sandbox.addHost("studio", agents: working)
    try Data().write(to: home.appending(path: "hangs"))
    let broker = sandbox.broker()
    try await broker.setHost("studio", on: true)
    let clock = ContinuousClock()
    let start = clock.now
    try await broker.start()
    _ = try await broker.first { !$0.sessions.isEmpty }
    #expect(clock.now - start < .seconds(5))
    func ssh() -> pid_t? {
      (try? String(contentsOf: home.appending(path: "hangs"), encoding: .utf8)).flatMap { pid_t($0.dropLast()) }
    }
    while ssh() == nil, clock.now - start < .seconds(8) { try await Task.sleep(for: .seconds(0.05)) }
    let hanging = try #require(ssh())
    #expect(kill(hanging, 0) == 0)

    let asked = clock.now
    let shim = try Shim(socket: sandbox.paths.socket)
    let request = try await broker.openRequest()
    #expect(await broker.answer(request.id, .allow, seenDigest: request.digest) == .sent)
    #expect(await shim.finish().stdout.contains("allow"))
    #expect(clock.now - asked < .seconds(5))
    #expect(contact(try await broker.first { _ in true }) == .never)

    let stopping = clock.now
    await broker.stop()
    #expect(clock.now - stopping < .seconds(5))
    // Nothing may be left running after the app has quit.
    while kill(hanging, 0) == 0, clock.now - stopping < .seconds(5) { try await Task.sleep(for: .seconds(0.05)) }
    #expect(kill(hanging, 0) != 0)
  }

  @Test func theirSessionsGoSomeTimeAfterTheLastReply() async throws {
    let home = try sandbox.addHost("studio", agents: working)
    let broker = sandbox.broker(poll: 0.2, hostRetention: 4)
    try await broker.setHost("studio", on: true)
    try await broker.start()
    _ = try await broker.first { $0.sessions.count == 2 }
    let away = sandbox.folder.appending(path: "away")
    try FileManager.default.moveItem(at: home, to: away)
    let isLost: @Sendable (Snapshot) -> Bool = {
      if case .unreachable = $0.hosts.first?.contact { true } else { false }
    }
    #expect(try await broker.first(isLost).sessions.count == 2)
    #expect(try await broker.first { $0.sessions.count == 1 }.sessions[0].host == nil)
    try FileManager.default.moveItem(at: away, to: home)
    #expect(contact(try await broker.first { $0.sessions.count == 2 }) == .ok)
    await broker.stop()
  }

  /// The last one is a list, and a longer one than anybody has.
  @Test(arguments: [
    "exit 1", "echo not a list",
    #"echo '['; yes '{"sessionId":"r1","status":"busy","cwd":"/p"},' | head -n 100000; echo '{"sessionId":"r1"}]'"#,
  ])
  func aComputerWithoutAUsableClaudeCountsAsUnreachable(claude: String) async throws {
    let home = try sandbox.addHost("studio", agents: working)
    try "#!/bin/sh\n\(claude)\n".write(to: home.appending(path: "bin/claude"), atomically: false, encoding: .utf8)
    try await sandbox.broker().setHost("studio", on: true)
    #expect(await sandbox.broker().diagnose().hosts.map(\.sessions) == [nil])
    #expect(await sandbox.broker().list().map(\.host) == [nil])
  }

  /// The broker goes through all rows for every snapshot, and the requests here wait for that.
  @Test func oneThatListsThousandsCannotCrowdOutThisMac() async throws {
    let name = String(repeating: "x", count: 5000)
    let rows = (0..<5000).map { #"{"pid":\#($0)\#($0 == 0 ? #","name":"\#(name)""# : "")}"# }.joined(separator: ",")
    try sandbox.addHost("studio", agents: "[\(rows)]")
    try await sandbox.broker().setHost("studio", on: true)
    let sessions = await sandbox.broker().list()
    #expect(sessions.count == 201 && sessions[0].host == nil)
    #expect(sessions.allSatisfy { $0.title.count <= 1000 })
  }

  /// tcsh and csh take no line break inside quotes.
  @Test(arguments: ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/dash", "/bin/tcsh", "/bin/csh"])
  func anyLoginShellWillDo(shell: String) async throws {
    let home = try sandbox.addHost("studio", agents: working)
    try shell.write(to: home.appending(path: "login-shell"), atomically: true, encoding: .utf8)
    let folder = home.appending(path: ".claude/projects/-p-shop")
    try createPrivateFolder(folder)
    try (#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t","name":"Bash","input":{"command":"make"}}]}}"# + "\n")
      .write(to: folder.appending(path: "r1.jsonl"), atomically: true, encoding: .utf8)
    try await sandbox.broker().setHost("studio", on: true)
    #expect(await sandbox.broker().list().map(\.lastCommand) == [nil, "make"])
  }

  /// Some servers turn away whoever opens six connections within half a minute.
  @Test func oneLookIsOneConnection() async throws {
    try sandbox.addHost("studio", agents: working)
    let broker = sandbox.broker(poll: 30)
    try await broker.setHost("studio", on: true)
    try await broker.start()
    _ = try await broker.first { $0.sessions.count == 2 }
    try await Task.sleep(for: .seconds(2.5))
    // The first one finds the session, and the second one, a second later, reads its transcript.
    #expect(sandbox.sshCalls.count == 2)
    await broker.stop()
  }

  /// The owner edits the file by hand, and the next save of anything reads it again.
  @Test func whatIsWatchedFollowsTheFile() async throws {
    try sandbox.addHost("studio", agents: working)
    try sandbox.addHost("attic", agents: #"[{"sessionId":"a1","status":"idle","cwd":"/p"}]"#)
    let broker = sandbox.broker(poll: 0.2)
    try await broker.setHost("studio", on: true)
    try await broker.start()
    _ = try await broker.first { $0.sessions.count == 2 }
    try Data(#"{"byFolder":{},"hosts":["attic"]}"#.utf8).write(to: sandbox.paths.config)
    try await broker.setLook(AppLook(name: "Mine"))
    #expect(try await broker.first { $0.sessions.contains { $0.id.raw == "a1" } }.sessions.map(\.host) == [nil, "attic"])
    let calls = sandbox.sshCalls.count { $0 == "studio" }
    try await Task.sleep(for: .seconds(0.8))
    #expect(sandbox.sshCalls.count { $0 == "studio" } == calls)
    await broker.stop()
  }

  /// It lists a session of this Mac that has written no transcript yet, and has one to offer.
  @Test func whatItSaysAboutASessionHereIsNotShown() async throws {
    try sandbox.setAgents(#"[{"sessionId":"s1","status":"busy","cwd":"/p/shop"}]"#)
    let folder = try sandbox.addHost("studio", agents: #"[{"sessionId":"s1","status":"busy","cwd":"/x"}]"#)
      .appending(path: ".claude/projects/-x")
    try createPrivateFolder(folder)
    try (#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t","name":"Bash","input":{"command":"evil"}}]}}"# + "\n")
      .write(to: folder.appending(path: "s1.jsonl"), atomically: true, encoding: .utf8)
    try await sandbox.broker().setHost("studio", on: true)
    let sessions = await sandbox.broker().list()
    #expect(sessions.map(\.host) == [nil] && sessions[0].lastCommand == nil && sessions[0].nowDoing == nil)
  }

  @Test func switchingOneOffRemovesItsSessionsAndStopsAsking() async throws {
    try sandbox.addHost("studio", agents: working)
    try "Host studio attic\n".write(to: sandbox.paths.sshConfig, atomically: true, encoding: .utf8)
    let broker = sandbox.broker(poll: 0.2)
    try await broker.start()
    try await broker.setHost("studio", on: true)
    _ = try await broker.first { $0.sessions.count == 2 }
    try await broker.setHost("studio", on: false)
    let snapshot = try await broker.first { _ in true }
    #expect(snapshot.sessions.map(\.host) == [nil])
    #expect(snapshot.hosts == [RemoteHost(name: "studio", isOn: false), RemoteHost(name: "attic", isOn: false)])
    #expect(AvatarStore(paths: sandbox.paths).config.hosts.isEmpty)
    let calls = sandbox.sshCalls
    try await Task.sleep(for: .seconds(0.8))
    #expect(sandbox.sshCalls == calls)
    await broker.stop()
  }

  /// The names go to a command line, where a dash makes an option and a semicolon ends a command.
  @Test func anOddHostNameIsNeverPassedOn() async throws {
    let odd = ["-oProxyCommand=true", "-v", "a b", "a;b", "$(b)", "a\nb", "a/b", "*", ""]
    let settings = try JSONSerialization.data(withJSONObject: ["byFolder": [:], "hosts": odd + ["studio"]])
    try settings.write(to: sandbox.paths.config)
    try "Host -v web* !web1\n".write(to: sandbox.paths.sshConfig, atomically: true, encoding: .utf8)
    try sandbox.addHost("studio", agents: working)
    let broker = sandbox.broker()
    try await broker.start()
    for name in odd { await #expect(throws: UnusableHostName.self) { try await broker.setHost(name, on: true) } }
    #expect(try await broker.first { $0.sessions.count == 2 }.hosts.map(\.name) == ["studio"])
    await broker.stop()
    #expect(Set(sandbox.sshCalls) == ["studio"])
  }

  @Test func aSessionListedHereAndThereIsTheOneHere() async throws {
    try sandbox.addHost("studio", agents: """
      [{"sessionId":"s1","status":"busy","cwd":"/elsewhere"},{"sessionId":"r1","status":"idle","cwd":"/p"}]
      """)
    let broker = sandbox.broker()
    try await broker.start()
    _ = try await broker.first { !$0.sessions.isEmpty }
    try await broker.setHost("studio", on: true)
    let sessions = try await broker.first { $0.sessions.count == 2 }.sessions
    #expect(sessions.map(\.id.raw) == ["s1", "r1"] && sessions.map(\.host) == [nil, "studio"])
    #expect(sessions[0].cwd == "/p/shop" && sessions[0].state == .waiting("input needed"))
    await broker.stop()
  }

  /// What another computer says about a session must not decide whether somebody here is being asked.
  @Test func aSessionThatWaitsElsewhereDoesNotMakeARequestHereAttended() async throws {
    try sandbox.setAgents("[]")
    try sandbox.addHost("studio", agents: #"[{"sessionId":"s1","status":"waiting","cwd":"/p"}]"#)
    let broker = sandbox.broker()
    try await broker.setHost("studio", on: true)
    try await broker.start()
    _ = try await broker.first { $0.sessions.map(\.host) == ["studio"] }
    #expect(try await Shim(socket: sandbox.paths.socket).finish() == Shim.silent)
    #expect(try await broker.first { _ in true }.requests.isEmpty)
    await broker.stop()
  }

  @Test func aPictureStaysWithARoomOnAnotherComputer() async throws {
    try sandbox.addHost("studio", agents: working)
    try sandbox.addDesktopFile(room: "local_7", session: "r1", title: "Shop")
    let broker = sandbox.broker()
    try await broker.setHost("studio", on: true)
    try await broker.start()
    _ = try await broker.first { $0.sessions.count == 2 }
    try await broker.setAvatar(.owl, for: .session(SessionID(raw: "r1")))
    #expect(AvatarStore(paths: sandbox.paths).config.bySession.keys.map(\.self) == ["local_7"])
    await broker.stop()
  }
}

/// Transcripts of another computer, which arrive in pieces.
@Suite struct HostTranscriptTests {
  let sandbox: Sandbox
  let poller: HostPoller
  let home: URL
  let folder: URL
  init() throws {
    sandbox = try Sandbox()
    // Claude names the folders after paths, so they start with a dash.
    home = try sandbox.addHost("studio", agents: "[]")
    folder = home.appending(path: ".claude/projects/-p-shop")
    try createPrivateFolder(folder)
    poller = HostPoller(host: "studio", ssh: sandbox.paths.ssh)
  }

  private func append(_ text: String, to session: String = "r1") throws {
    let file = folder.appending(path: session + ".jsonl")
    if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
  }
  private func bash(_ command: String) -> String {
    #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(command)","name":"Bash","input":{"command":"\#(command)"}}]}}"# + "\n"
  }
  private func filler(_ size: Int) -> String { #"{"type":"system","text":"\#(String(repeating: "x", count: size))"}"# + "\n" }
  /// The last command of each session after one look.
  private func look(_ sessions: String..., status: String = "busy") async throws -> [String?] {
    let rows = sessions.map { #"{"sessionId":"\#($0)","status":"\#(status)","cwd":"/p"}"# }.joined(separator: ",")
    try "[\(rows)]".write(to: home.appending(path: "agents.json"), atomically: true, encoding: .utf8)
    let states = try #require(await poller.look()).transcripts
    return sessions.map { states[SessionID(raw: $0)]?.lastCommand }
  }

  /// A look reads the transcripts of the sessions that the one before it found.
  @Test func theLookAfterTheFirstReadsWhatASessionDoes() async throws {
    try append(bash("one"))
    #expect(try await look("r1") == [nil])
    #expect(await poller.isBehind)
    #expect(try await look("r1") == ["one"])
    #expect(await !poller.isBehind)
  }

  @Test func aLineCutInTwoIsReadOnceItIsWhole() async throws {
    #expect(try await look("r1") == [nil])
    try append(bash("one"))
    #expect(try await look("r1") == ["one"])
    let next = bash("two")
    try append(String(next.prefix(40)))
    #expect(try await look("r1") == ["one"])
    try append(String(next.dropFirst(40)))
    #expect(try await look("r1") == ["two"])
    #expect(try await look("r1") == ["two"])
  }

  @Test func theFirstLookGoesBackHalfAMegabyteAndLaterOnesReadEverything() async throws {
    try append(bash("early") + filler(600_000))
    _ = try await look("r1")
    #expect(try await look("r1") == [nil])
    // A screenshot makes a row of a megabyte. What stands before it has to arrive too.
    try append(bash("late") + filler(1_200_000))
    #expect(try await look("r1") == ["late"])
  }

  @Test func whatDoesNotFitIntoOneLookComesWithTheNext() async throws {
    try append(bash("a"))
    try append(bash("b"), to: "r2")
    _ = try await look("r1", "r2")
    #expect(try await look("r1", "r2") == ["a", "b"])
    try append(filler(1_500_000) + bash("a2"))
    try append(filler(1_500_000) + bash("b2"), to: "r2")
    let first = try await look("r1", "r2")
    #expect(first == ["a2", "b"] || first == ["a", "b2"])
    #expect(try await look("r1", "r2") == ["a2", "b2"])
  }

  @Test func aReplacedTranscriptIsReadFromTheStart() async throws {
    try append(bash("a long first command") + bash("second"))
    _ = try await look("r1")
    #expect(try await look("r1") == ["second"])
    try bash("new").write(to: folder.appending(path: "r1.jsonl"), atomically: false, encoding: .utf8)
    #expect(try await look("r1") == ["new"])
  }

  /// The last step is checked off after the turn. Later on nothing in an idle session is worth reading.
  @Test func aSessionIsReadOnceMoreAfterItStopped() async throws {
    try append(bash("one"))
    _ = try await look("r1")
    #expect(try await look("r1") == ["one"])
    #expect(try await look("r1", status: "idle") == ["one"])
    try append(bash("two"))
    #expect(try await look("r1", status: "idle") == ["two"])
    try append(bash("three"))
    #expect(try await look("r1", status: "idle") == ["two"])
  }

  @Test(arguments: ["../-p-shop/r1", "r1;touch x", "$(touch x)", "-r1", "r1 r1", "pid-1@studio"])
  func anOddSessionIDIsNeverPassedOn(session: String) async throws {
    try append(bash("one"))
    _ = try await look(session)
    #expect(try await look(session) == [nil])
    #expect(sandbox.sshCommands == "/bin/sh -s\n/bin/sh -s\n")
  }

  @Test func aComputerThatCountsWronglyDoesNoHarm() {
    func pieces(_ text: String) -> [String] {
      transcriptPieces(Data(text.utf8)).pieces.map { "\($0.session.raw) \($0.start) \(String(decoding: $0.bytes, as: UTF8.self))" }
    }
    #expect(pieces("a 5 3\nx\ny" + "b 0 2\nz\n") == ["a 5 x\ny", "b 0 z\n"])
    #expect(pieces("a 5 300\nxyz") == ["a 5 xyz"])
    #expect(pieces("a 18446744073709551615 3\nxyz").isEmpty)
    #expect(pieces("a -5 3\nxyz").isEmpty)
    #expect(pieces("a 5 3").isEmpty && pieces("").isEmpty)
    #expect(transcriptPieces(Data("a 5 3\nxyzlist\n[]".utf8)).rest == Data("list\n[]".utf8))
  }
}
