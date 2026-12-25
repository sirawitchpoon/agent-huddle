import Darwin
import Foundation
import Testing

@testable import HuddleBroker

/// Accepts one connection, reads the request, sends `reply` and closes. Without a reply it hangs like a frozen app.
private func serveOnce(at path: String, reply: [UInt8]?) throws {
  let listener = socket(AF_UNIX, SOCK_STREAM, 0)
  try withSocketAddress(path) { try #require(bind(listener, $0, $1) == 0) }
  try #require(listen(listener, 1) == 0)
  Thread.detachNewThread {
    let client = accept(listener, nil, nil)
    var buffer = [UInt8](repeating: 0, count: 4096)
    _ = read(client, &buffer, buffer.count)
    if let reply { _ = write(client, reply, reply.count) } else { sleep(20) }
    close(client)
    close(listener)
  }
}

/// Whatever happens to the app, the hook stays silent and exits 0.
@Suite struct ShimTests {
  let sandbox: Sandbox
  init() throws { sandbox = try Sandbox() }

  @Test func noSocket() async throws {
    #expect(try await Shim(socket: sandbox.paths.socket).finish() == Shim.silent)
  }

  @Test func aSocketFileNobodyListensOn() async throws {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    try withSocketAddress(sandbox.paths.socket.path) { try #require(bind(fd, $0, $1) == 0) }
    close(fd)
    #expect(try await Shim(socket: sandbox.paths.socket).finish() == Shim.silent)
  }

  @Test func aSocketPathThatIsTooLong() async throws {
    let long = sandbox.folder.appending(path: String(repeating: "x", count: 120))
    #expect(try await Shim(socket: long).finish() == Shim.silent)
  }

  @Test(arguments: [
    // closed, held and closed, half a length, no answer, half an answer, an absurd length
    [], [1], [1, 0, 0], [1, 0, 0, 0, 0], [1, 0, 0, 0, 9, 65, 66], [1, 255, 255, 255, 255, 65],
  ] as [[UInt8]])
  func anIncompleteReply(reply: [UInt8]) async throws {
    try serveOnce(at: sandbox.paths.socket.path, reply: reply)
    #expect(try await Shim(socket: sandbox.paths.socket).finish() == Shim.silent)
  }

  @Test func aCompleteReplyIsPrintedExactly() async throws {
    try serveOnce(at: sandbox.paths.socket.path, reply: [1, 0, 0, 0, 3] + Array("{\"}".utf8))
    #expect(try await Shim(socket: sandbox.paths.socket).finish() == .init(status: 0, stdout: "{\"}", stderr: ""))
  }

  /// A frozen app must not hold up a `claude -p` run that nobody watches.
  @Test func anAppThatNeverRespondsIsGivenUpOn() async throws {
    try serveOnce(at: sandbox.paths.socket.path, reply: nil)
    let start = ContinuousClock.now
    #expect(try await Shim(socket: sandbox.paths.socket).finish() == Shim.silent)
    #expect(ContinuousClock.now - start < .seconds(10))
  }

  @Test func theLongestWaitIsRespected() async throws {
    let broker = sandbox.broker()
    try sandbox.setAgents(#"[{"sessionId":"s1","status":"waiting","cwd":"/p"}]"#)
    try await broker.start()
    let start = ContinuousClock.now
    #expect(try await Shim(socket: sandbox.paths.socket, maxWait: "1").finish() == Shim.silent)
    #expect(ContinuousClock.now - start < .seconds(3))
    await broker.stop()
  }

  @Test(arguments: [SIGTERM, SIGINT, SIGHUP]) func signals(signal: Int32) async throws {
    let broker = sandbox.broker()
    try sandbox.setAgents(#"[{"sessionId":"s1","status":"waiting","cwd":"/p"}]"#)
    try await broker.start()
    let shim = try Shim(socket: sandbox.paths.socket)
    let request = try await broker.openRequest()
    kill(shim.process.processIdentifier, signal)
    #expect(await shim.finish() == Shim.silent)
    _ = try await broker.first { $0.requests.first?.phase == .released(.peerClosed) }
    #expect(await broker.answer(request.id, .allow, seenDigest: request.digest) == .alreadyClosed(.released(.peerClosed)))
    await broker.stop()
  }

  @Test func aCrashedClaudeLeavesNoRequestBehind() async throws {
    let broker = sandbox.broker()
    try sandbox.setAgents(#"[{"sessionId":"s1","status":"waiting","cwd":"/p"}]"#)
    try await broker.start()
    let input = sandbox.folder.appending(path: "in.json")
    try hookInput().write(to: input, atomically: true, encoding: .utf8)
    // The shell plays Claude: it starts the hook and is killed while the hook waits.
    let claude = Process()
    claude.executableURL = URL(filePath: "/bin/sh")
    claude.arguments = ["-c", "'\(Shim.program.path)' < '\(input.path)' & exec sleep 30"]
    claude.environment = ["HUDDLE_SOCKET": sandbox.paths.socket.path]
    try claude.run()
    _ = try await broker.openRequest()
    kill(claude.processIdentifier, SIGKILL)
    _ = try await broker.first { $0.requests.first?.phase == .released(.peerClosed) }
    await broker.stop()
  }
}
