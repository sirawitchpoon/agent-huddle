import Foundation
import HuddleCore
import Testing

@testable import HuddleBroker

/// A private folder with its own socket, a fake `claude` that prints `agents`, no Desktop sessions, and a fake `ssh` that
/// reaches the computers made with `addHost`.
final class Sandbox {
  let folder: URL
  private(set) var paths = Paths(environment: [:])

  init() throws {
    // Socket paths are limited to 104 bytes, so the folder name is short.
    folder = FileManager.default.temporaryDirectory.appending(path: "ah-" + UUID().uuidString.prefix(6))
    try createPrivateFolder(folder)
    paths.support = folder
    paths.socket = folder.appending(path: "s")
    paths.claudeConfig = folder.appending(path: "claude")
    paths.desktopSessions = folder.appending(path: "desktop")
    paths.claude = folder.appending(path: "fake-claude")
    try addProgram(paths.claude!, "cat '\(folder.path)/agents.json'")
    try setAgents("[]")
    paths.sshConfig = folder.appending(path: "ssh-config")
    paths.ssh = folder.appending(path: "fake-ssh")
    try addProgram(paths.ssh, #"""
      while [ $# -gt 3 ]; do shift; done
      echo "$2" >>'\#(folder.path)/ssh-calls'
      echo "$3" >>'\#(folder.path)/ssh-commands'
      export HOME='\#(folder.path)/hosts/'"$2"
      [ "$1" = -- ] && [ -d "$HOME" ] || exit 255
      [ -r "$HOME/login-shell" ] && LOGIN_SHELL=$(cat "$HOME/login-shell")
      if [ -e "$HOME/hangs" ]; then echo $$ >"$HOME/hangs"; exec sleep 60; fi
      unset CLAUDE_CONFIG_DIR
      export PATH="$HOME/bin:/usr/bin:/bin"
      echo 'Welcome! {"type":"motd"}'
      exec "${LOGIN_SHELL:-/bin/sh}" -c "$3"
      """#)
  }

  deinit { try? FileManager.default.removeItem(at: folder) }

  func setAgents(_ json: String) throws {
    try json.write(to: folder.appending(path: "agents.json"), atomically: true, encoding: .utf8)
  }

  private func addProgram(_ file: URL, _ script: String) throws {
    try "#!/bin/sh\n\(script)\n".write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
  }

  /// Another computer with a `claude` that lists `agents`. Gives its home folder.
  @discardableResult
  func addHost(_ name: String, agents: String) throws -> URL {
    let home = folder.appending(path: "hosts/\(name)")
    try createPrivateFolder(home.appending(path: "bin"))
    try addProgram(home.appending(path: "bin/claude"), #"cat "$HOME/agents.json""#)
    try agents.write(to: home.appending(path: "agents.json"), atomically: true, encoding: .utf8)
    return home
  }

  /// The computers that ssh was started for, one entry for each time.
  var sshCalls: [String] {
    ((try? String(contentsOf: folder.appending(path: "ssh-calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
  }

  /// What ssh was told to run there.
  var sshCommands: String { (try? String(contentsOf: folder.appending(path: "ssh-commands"), encoding: .utf8)) ?? "" }

  func addDesktopFile(room: String, session: String, title: String) throws {
    let folder = paths.desktopSessions.appending(path: "a/b")
    try createPrivateFolder(folder)
    try #"{"sessionId":"\#(room)","cliSessionId":"\#(session)","title":"\#(title)"}"#
      .write(to: folder.appending(path: "\(room).json"), atomically: true, encoding: .utf8)
  }

  func broker(
    armDelay: TimeInterval = 0, matchGrace: TimeInterval = 4, poll: TimeInterval? = nil, hostRetention: TimeInterval = 60
  ) -> Broker {
    var options = Broker.Options()
    if let poll { (options.busyPoll, options.idlePoll) = (poll, poll) }
    options.hostRetention = hostRetention
    options.armDelay = armDelay
    options.matchGrace = matchGrace
    return Broker(paths: paths, options: options)
  }
}

func hookInput(session: String = "s1", command: String = "ls", transcript: String? = nil) -> String {
  let path = transcript.map { #","transcript_path":"\#($0)""# } ?? ""
  return #"{"hook_event_name":"PermissionRequest","session_id":"\#(session)","cwd":"/p","tool_name":"Bash","tool_input":{"command":"\#(command)"}\#(path)}"#
}

/// The real `huddle-hook` program, started the way Claude starts it.
final class Shim: @unchecked Sendable {
  struct Result: Equatable {
    var status: Int32
    var stdout: String
    var stderr: String
  }
  static let silent = Result(status: 0, stdout: "", stderr: "")
  static let program = Bundle(for: Shim.self).bundleURL.deletingLastPathComponent().appending(path: "huddle-hook")

  let process = Process()
  private let output = Pipe()
  private let errors = Pipe()

  init(socket: URL, stdin: String = hookInput(), maxWait: String = "30") throws {
    let input = Pipe()
    process.executableURL = Shim.program
    process.arguments = ["--max-wait", maxWait]
    process.environment = ["HUDDLE_SOCKET": socket.path]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    try input.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
    try input.fileHandleForWriting.close()
  }

  func finish() async -> Result {
    await withCheckedContinuation { continuation in
      Thread.detachNewThread { [self] in
        let out = output.fileHandleForReading.readDataToEndOfFile()
        let err = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // A crash or an unhandled signal must not look like a clean exit.
        let status = process.terminationReason == .exit ? process.terminationStatus : -process.terminationStatus
        continuation.resume(returning: Result(
          status: status, stdout: String(decoding: out, as: UTF8.self), stderr: String(decoding: err, as: UTF8.self)))
      }
    }
  }
}

struct TimedOut: Error {}

extension Broker {
  /// The first snapshot that fits, or an error after ten seconds.
  func first(_ fits: @escaping @Sendable (Snapshot) -> Bool) async throws -> Snapshot {
    try await withThrowingTaskGroup(of: Snapshot.self) { group in
      group.addTask {
        for await snapshot in self.snapshots() where fits(snapshot) { return snapshot }
        throw TimedOut()
      }
      group.addTask {
        try await Task.sleep(for: .seconds(10))
        throw TimedOut()
      }
      defer { group.cancelAll() }
      return try await group.next()!
    }
  }

  func openRequest(_ session: String = "s1") async throws -> PendingRequest {
    let fits: @Sendable (PendingRequest) -> Bool = { $0.session.raw == session && $0.phase == .open }
    return try await first { $0.requests.contains(where: fits) }.requests.first(where: fits)!
  }
}
