import Foundation
import HuddleCore
import Testing

@testable import HuddleBroker

private let allowed = #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#

/// The broker with the real hook program on the other end of the socket.
@Suite struct BrokerTests {
  let sandbox: Sandbox
  init() throws {
    sandbox = try Sandbox()
    try sandbox.setAgents("""
      [{"sessionId":"s1","status":"waiting","cwd":"/p/one"},{"sessionId":"s2","status":"waiting","cwd":"/p/two"}]
      """)
  }

  @Test func anAnswerReachesTheHookOnce() async throws {
    let broker = sandbox.broker()
    try await broker.start()
    let shim = try Shim(socket: sandbox.paths.socket)
    let request = try await broker.openRequest()
    #expect(await broker.answer(request.id, .allow, seenDigest: "wrong") == .digestMismatch)
    #expect(await broker.answer(request.id, .allow, seenDigest: request.digest) == .sent)
    #expect(await broker.answer(request.id, .deny(message: nil), seenDigest: request.digest) == .alreadyClosed(.sent(.allow)))
    #expect(await shim.finish() == .init(status: 0, stdout: allowed, stderr: ""))
    await broker.stop()
  }

  @Test func theBrokerSaysWhosePictureItIs() async throws {
    let broker = sandbox.broker()
    try await broker.start()
    _ = try await broker.first { $0.sessions.count == 2 }
    try await broker.setAvatar(URL(filePath: "/Library/User Pictures/Animals/Owl.heic"), crop: .init(), forFolder: "/p/one")
    _ = try await broker.first { $0.sessions.map(\.hasOwnPicture) == [true, false] }
    try await broker.setAvatar(nil, crop: .init(), forFolder: "/p/one")
    _ = try await broker.first { $0.sessions.map(\.hasOwnPicture) == [false, false] }
    await broker.stop()
  }

  @Test func aLargeRequestArrivesWhole() async throws {
    let broker = sandbox.broker()
    try await broker.start()
    let command = String(repeating: "x", count: 190_000)
    let shim = try Shim(socket: sandbox.paths.socket, stdin: hookInput(command: command))
    let request = try await broker.openRequest()
    #expect(request.fullText == "command: " + command)
    #expect(await broker.answer(request.id, .allow, seenDigest: request.digest) == .sent)
    #expect(await shim.finish().stdout == allowed)
    await broker.stop()
  }

  @Test func aRequestTooLongToShowWholeCannotBeApproved() async throws {
    let broker = sandbox.broker()
    try await broker.start()
    let shim = try Shim(socket: sandbox.paths.socket, stdin: hookInput(command: String(repeating: "x", count: 3_000_000)))
    let request = try await broker.openRequest()
    #expect(request.body == .viewOnly)
    #expect(await broker.answer(request.id, .allow, seenDigest: request.digest) == .notAnswerable)
    await broker.stop()
    #expect(await shim.finish() == Shim.silent)
  }

  @Test func anAnswerGoesToItsOwnRequestOnly() async throws {
    let broker = sandbox.broker()
    try await broker.start()
    let one = try Shim(socket: sandbox.paths.socket, stdin: hookInput(session: "s1"))
    let two = try Shim(socket: sandbox.paths.socket, stdin: hookInput(session: "s2"))
    let first = try await broker.openRequest("s1")
    let second = try await broker.openRequest("s2")
    #expect(await broker.answer(first.id, .allow, seenDigest: first.digest) == .sent)
    #expect(await one.finish().stdout == allowed)
    #expect(two.process.isRunning)
    #expect(try await broker.openRequest("s2") == second)
    await broker.stop()
    #expect(await two.finish() == Shim.silent)
  }

  @Test func eachHookGetsTheAnswerToItsOwnRequest() async throws {
    let broker = sandbox.broker()
    try await broker.start()
    let shims = try (0..<8).map { try Shim(socket: sandbox.paths.socket, stdin: hookInput(command: "number \($0)")) }
    let requests = try await broker.first { $0.requests.count == 8 }.requests
    for request in requests.shuffled() {
      #expect(await broker.answer(request.id, .deny(message: request.fullText), seenDigest: request.digest) == .sent)
    }
    for (number, shim) in shims.enumerated() {
      #expect(await shim.finish().stdout.contains(#""message":"command: number \#(number)""#))
    }
    await broker.stop()
  }

  @Test func dismissAndStopLetTheHookGoSilently() async throws {
    let broker = sandbox.broker()
    try await broker.start()
    let one = try Shim(socket: sandbox.paths.socket, stdin: hookInput(session: "s1"))
    let two = try Shim(socket: sandbox.paths.socket, stdin: hookInput(session: "s2"))
    await broker.dismiss(try await broker.openRequest("s1").id)
    #expect(await one.finish() == Shim.silent)
    _ = try await broker.openRequest("s2")
    await broker.stop()
    #expect(await two.finish() == Shim.silent)
    #expect(!FileManager.default.fileExists(atPath: sandbox.paths.socket.path))
  }

  @Test func aNewRequestRefusesAnswersForAMoment() async throws {
    let broker = sandbox.broker(armDelay: 30)
    try await broker.start()
    let shim = try Shim(socket: sandbox.paths.socket)
    let request = try await broker.openRequest()
    #expect(await broker.answer(request.id, .allow, seenDigest: request.digest) == .tooSoon)
    #expect(shim.process.isRunning)
    await broker.stop()
  }

  @Test(arguments: [#"[{"sessionId":"s1","status":"busy","cwd":"/p"}]"#, "[]", "not json"])
  func aRunNobodyWatchesIsReleasedAndNeverShown(agents: String) async throws {
    try sandbox.setAgents(agents)
    let broker = sandbox.broker()
    try await broker.start()
    let start = ContinuousClock.now
    #expect(try await Shim(socket: sandbox.paths.socket).finish() == Shim.silent)
    // The hook itself gives up after 8 s, so letting go has to come before that.
    #expect(ContinuousClock.now - start < .seconds(7))
    #expect(try await broker.first { _ in true }.requests.isEmpty)
    await broker.stop()
  }

  @Test func desktopSessionsAreAnsweredEvenWhenTheListFails() async throws {
    try sandbox.setAgents("not json")
    let folder = sandbox.paths.desktopSessions.appending(path: "a/b")
    try createPrivateFolder(folder)
    try #"{"sessionId":"local_9","cliSessionId":"s1","title":"From Desktop"}"#
      .write(to: folder.appending(path: "local_9.json"), atomically: true, encoding: .utf8)
    let broker = sandbox.broker()
    try await broker.start()
    let shim = try Shim(socket: sandbox.paths.socket)
    let request = try await broker.openRequest()
    let session = try await broker.first { !$0.sessions.isEmpty }.sessions[0]
    #expect(session.title == "From Desktop" && session.state == .needsAnswer(1))
    #expect(await broker.answer(request.id, .allow, seenDigest: request.digest) == .sent)
    #expect(await shim.finish().stdout == allowed)
    await broker.stop()
  }

  @Test func anAnswerInClaudeClosesTheRequest() async throws {
    let transcript = sandbox.folder.appending(path: "t.jsonl")
    let call = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls"}}]}}"# + "\n"
    try call.write(to: transcript, atomically: true, encoding: .utf8)
    let broker = sandbox.broker()
    try await broker.start()
    let shim = try Shim(socket: sandbox.paths.socket, stdin: hookInput(transcript: transcript.path))
    let request = try await broker.openRequest()
    let now = Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    let handle = try FileHandle(forWritingTo: transcript)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((#"{"type":"user","timestamp":"\#(now)","message":{"content":[{"type":"tool_result","tool_use_id":"t1","is_error":false}]}}"# + "\n").utf8))
    // No waiting for the next look at the transcript: the answer itself must notice.
    #expect(await broker.answer(request.id, .allow, seenDigest: request.digest) == .alreadyClosed(.resolvedElsewhere(ran: true)))
    #expect(await shim.finish() == Shim.silent)
    await broker.stop()
  }

  @Test func aRequestTheTranscriptDoesNotKnowCannotBeAnswered() async throws {
    let transcript = sandbox.folder.appending(path: "t.jsonl")
    let other = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Edit","input":{}}]}}"# + "\n"
    try other.write(to: transcript, atomically: true, encoding: .utf8)
    let broker = sandbox.broker(matchGrace: 0)
    try await broker.start()
    let shim = try Shim(socket: sandbox.paths.socket, stdin: hookInput(transcript: transcript.path))
    let suspect = try await broker.first { if case .suspect = $0.requests.first?.phase { true } else { false } }.requests[0]
    #expect(await broker.answer(suspect.id, .allow, seenDigest: suspect.digest) == .notAnswerable)
    #expect(shim.process.isRunning)
    await broker.stop()
  }

  private func addDesktopSession(_ session: String) throws {
    let folder = sandbox.paths.desktopSessions.appending(path: "a/o")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try #"{"sessionId":"local_1","cliSessionId":"\#(session)","title":"T","originCwd":"/p"}"#
      .write(to: folder.appending(path: "local_1.json"), atomically: true, encoding: .utf8)
  }

  /// `claude -p --resume` of a session that Desktop also knows: nobody sees a card.
  @Test func anUnattendedRunOfADesktopSessionIsReleased() async throws {
    try sandbox.setAgents(#"[{"sessionId":"s1","status":"busy","cwd":"/p"}]"#)
    try addDesktopSession("s1")
    let broker = sandbox.broker()
    try await broker.start()
    let start = ContinuousClock.now
    #expect(try await Shim(socket: sandbox.paths.socket).finish() == Shim.silent)
    #expect(ContinuousClock.now - start < .seconds(7))
    await broker.stop()
  }

  @Test func aSessionStopsWaitingAsSoonAsItIsAnswered() async throws {
    try sandbox.setAgents(#"[{"sessionId":"s1","status":"waiting","waitingFor":"permission prompt","cwd":"/p"}]"#)
    let broker = sandbox.broker()
    try await broker.start()
    let shim = try Shim(socket: sandbox.paths.socket)
    let request = try await broker.openRequest()
    #expect(await broker.answer(request.id, .allow, seenDigest: request.digest) == .sent)
    // The list still says "waiting", as it does until the next poll.
    let after = try await broker.first { $0.requests.first?.phase == .sent(.allow) }
    #expect(after.sessions.first?.state == .working)
    #expect(await shim.finish().stdout == allowed)
    // A new prompt of the same session counts again.
    _ = try await broker.first { $0.sessions.first?.state == .waiting("permission prompt") }
    await broker.stop()
  }

  @Test func aSessionListThatNeverEndsDoesNotStopTheBroker() async throws {
    // The child keeps the pipe open after its parent has printed everything and left.
    try "#!/bin/sh\nsleep 30 &\ncat '\(sandbox.folder.path)/agents.json'\n"
      .write(to: sandbox.paths.claude!, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.paths.claude!.path)
    try sandbox.setAgents(#"[{"sessionId":"s1","status":"idle","cwd":"/p"}]"#)
    let start = ContinuousClock.now
    let listed = await AgentsPoller(paths: sandbox.paths).poll()
    #expect(listed?.count == 1)
    #expect(ContinuousClock.now - start < .seconds(3))
  }

  /// The log is named in the settings, because every gate keeps its own.
  @Test func theReasonOfTheGateIsShown() async throws {
    let gateLog = sandbox.folder.appending(path: "gate.jsonl")
    try #"{"byFolder":{},"gateLog":{"path":"\#(gateLog.path)","asked":{"decision":"ask","shown":"true"}}}"#.write(to: sandbox.paths.config, atomically: true, encoding: .utf8)
    try gateRow("s1", "deploy now", "ask", "this deploys").write(to: gateLog, atomically: true, encoding: .utf8)
    let broker = sandbox.broker()
    try await broker.start()
    let shim = try Shim(socket: sandbox.paths.socket, stdin: hookInput(command: "deploy now"))
    let request = try await broker.openRequest()
    #expect(request.warning == "this deploys")
    #expect(request.cwd == "/p")
    await broker.stop()
    _ = await shim.finish()
  }

  /// A Desktop card must stay in the widget even when Claude is slow to say that it waits.
  @Test func aDesktopRequestSurvivesALateStatus() async throws {
    try sandbox.setAgents(#"[{"sessionId":"s1","status":"busy","cwd":"/p"}]"#)
    try addDesktopSession("s1")
    let broker = sandbox.broker()
    try await broker.start()
    let shim = try Shim(socket: sandbox.paths.socket)
    try await Task.sleep(for: .seconds(2))
    try sandbox.setAgents(#"[{"sessionId":"s1","status":"waiting","cwd":"/p"}]"#)
    try await Task.sleep(for: .seconds(2))
    let request = try await broker.openRequest()
    #expect(await broker.answer(request.id, .allow, seenDigest: request.digest) == .sent)
    #expect(await shim.finish().stdout == allowed)
    await broker.stop()
  }

  /// The same for a session that started since the last look.
  @Test func aNewDesktopSessionSurvivesALateStatus() async throws {
    let broker = sandbox.broker()
    try await broker.start()
    try await Task.sleep(for: .seconds(1.5))
    try sandbox.setAgents(#"[{"sessionId":"s1","status":"busy","cwd":"/p"}]"#)
    try addDesktopSession("s1")
    let shim = try Shim(socket: sandbox.paths.socket)
    try await Task.sleep(for: .seconds(2))
    try sandbox.setAgents(#"[{"sessionId":"s1","status":"waiting","cwd":"/p"}]"#)
    let request = try await broker.openRequest()
    #expect(await broker.answer(request.id, .allow, seenDigest: request.digest) == .sent)
    #expect(await shim.finish().stdout == allowed)
    await broker.stop()
  }

  /// `claude agents` hangs from the start. Desktop still knows the session, so its card can be answered.
  @Test func aHungListDoesNotLoseADesktopRequest() async throws {
    try "#!/bin/sh\nexec sleep 30\n".write(to: sandbox.paths.claude!, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.paths.claude!.path)
    try addDesktopSession("s1")
    let broker = sandbox.broker()
    try await broker.start()
    let shim = try Shim(socket: sandbox.paths.socket)
    let request = try await broker.openRequest()
    #expect(await broker.answer(request.id, .allow, seenDigest: request.digest) == .sent)
    #expect(await shim.finish().stdout == allowed)
    await broker.stop()
  }

  @Test func usageIsReadAgainWhenItChangesAndKeptWhenItIsBroken() async throws {
    func write(_ percent: Int) throws {
      let reset = Date(timeIntervalSinceNow: 3600).ISO8601Format()
      try #"{"at":"\#(Date().ISO8601Format())","limits":[{"kind":"seven_day","percentUsed":\#(percent),"resetsAt":"\#(reset)"}]}"#
        .write(to: sandbox.paths.usage, atomically: true, encoding: .utf8)
    }
    let broker = sandbox.broker()
    try write(40)
    try await broker.start()
    _ = try await broker.first { $0.usage?.limits.first?.percent == 40 }
    try "{".write(to: sandbox.paths.usage, atomically: true, encoding: .utf8)
    try await Task.sleep(for: .seconds(1.3))
    #expect(try await broker.first { _ in true }.usage?.limits.first?.percent == 40)
    try write(41)
    _ = try await broker.first { $0.usage?.limits.first?.percent == 41 }
    await broker.stop()
  }

  @Test func onlyOneBrokerRuns() async throws {
    let first = sandbox.broker()
    try await first.start()
    await #expect(throws: SocketError.alreadyRunning) { try await sandbox.broker().start() }
    await first.stop()
  }

  @Test func aSocketFileLeftByACrashIsReplaced() async throws {
    try Data().write(to: sandbox.paths.socket)
    let broker = sandbox.broker()
    try await broker.start()
    let mode = try FileManager.default.attributesOfItem(atPath: sandbox.paths.socket.path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
    await broker.stop()
  }
}

private func gateRow(
  _ session: String, _ command: String, _ decision: String, _ reason: String, shown: Bool = true, age: Double = 1
) -> String {
  let time = Date(timeIntervalSinceNow: -age).ISO8601Format(.init(includingFractionalSeconds: true))
  return #"{"ts":"\#(time)","session_id":"\#(session)","agent_id":null,"command":"\#(command)","decision":"\#(decision)","reason":"\#(reason)","shown":\#(shown)}"#
}

/// The reason has to be the one Claude shows for this very command.
@Suite struct GateLogTests {
  let sandbox: Sandbox
  private let gateLog: URL
  init() throws {
    sandbox = try Sandbox()
    gateLog = sandbox.folder.appending(path: "gate.jsonl")
  }

  private func reason(_ command: String, session: String = "s1", after rows: [String]) throws -> String? {
    try rows.joined(separator: "\n").write(to: gateLog, atomically: true, encoding: .utf8)
    let hook = try #require(HookCodec.decode(Data(hookInput(session: session, command: command).utf8)))
    return GateLog(.init(path: gateLog.path, asked: ["decision": "ask", "shown": "true"])).reason(for: hook, at: Date())
  }

  @Test func sessionsAndCommandsAreKeptApart() throws {
    let rows = [
      gateRow("s1", "deploy now", "ask", "this deploys"), gateRow("s2", "deploy now", "ask", "another session"),
      gateRow("s1", "ls", "ask", "another command"),
    ]
    #expect(try reason("deploy now", after: rows) == "this deploys")
    #expect(try reason("deploy now", session: "s2", after: rows) == "another session")
    #expect(try reason("deploy later", after: rows) == nil)
    #expect(try reason("deploy now", session: "s3", after: rows) == nil)
  }

  @Test func theNewestRowOfTheSameCommandDecides() throws {
    let old = gateRow("s1", "deploy now", "ask", "stopped earlier", age: 900)
    #expect(try reason("deploy now", after: [old, gateRow("s1", "deploy now", "quiet", "")]) == nil)
    #expect(try reason("deploy now", after: [old, gateRow("s1", "deploy now", "ask", "dry run", shown: false)]) == nil)
    #expect(try reason("deploy now", after: [old, gateRow("s1", "deploy now", "ask", "stopped again")]) == "stopped again")
  }

  @Test func aMaskedRowMustResembleTheCommand() throws {
    let rows = [
      gateRow("s1", "login --token <redacted> --safe", "ask", "logs in"),
      gateRow("s1", "copy a <email>:/srv", "ask", "copies to a server"),
    ]
    #expect(try reason("login --token abc --safe", after: rows) == "logs in")
    #expect(try reason("copy a me@box.example:/srv", after: rows) == "copies to a server")
    #expect(try reason("copy b me@box.example:/srv", after: rows) == nil)
    #expect(try reason("copy a me@box.example:/srv && more", after: rows) == nil)
    #expect(try reason("list files", after: rows) == nil)
    let old = gateRow("s1", "login --token <redacted>", "ask", "long ago", age: 300)
    #expect(try reason("login --token abc", after: [old]) == nil)
  }

  /// Two long commands can look the same in the log. Then the owner sees both reasons.
  @Test func aCutRowShowsEveryReasonThatFits() throws {
    let start = String(repeating: "x", count: 300)
    let rows = [gateRow("s1", start, "ask", "first"), gateRow("s1", start, "quiet", ""), gateRow("s1", start, "ask", "second")]
    #expect(try reason(start + " tail", after: rows) == "second\nfirst")
    // The cut can go through a mark.
    let masked = "login --token " + String(repeating: "y", count: 280) + " <reda"
    #expect(masked.utf16.count == 300)
    let command = "login --token " + String(repeating: "y", count: 280) + " secret and the rest"
    #expect(try reason(command, after: [gateRow("s1", masked, "ask", "cut mark")]) == "cut mark")
  }

  /// The gate cuts by UTF-16 units, so it can leave a consonant without its vowel or tone mark.
  @Test func aCutInsideAThaiCharacterStillMatches() throws {
    let command = String(repeating: "ที่นี้ผู้ใหญ่", count: 40)
    for shift in 0..<12 {
      let long = String(repeating: "x", count: shift) + command
      let logged = String(decoding: Array(long.utf16.prefix(300)), as: UTF16.self)
      #expect(try reason(long, after: [gateRow("s1", logged, "ask", "cut")]) == "cut", "shifted by \(shift)")
    }
  }

  @Test func aLowerCaseBearerIsMaskedToo() throws {
    let row = gateRow("s1", "call -H Bearer <token> site", "ask", "sends a token")
    #expect(try reason("call -H bearer abcdefgh1 site", after: [row]) == "sends a token")
  }
}
