import Foundation
import HuddleCore
import Testing

@testable import HuddleBroker

/// A private folder with its own socket, a fake `claude` that prints `agents`, and no Desktop sessions.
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
    try "#!/bin/sh\ncat '\(folder.path)/agents.json'\n".write(to: paths.claude!, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.claude!.path)
    try setAgents("[]")
  }

  deinit { try? FileManager.default.removeItem(at: folder) }

  func setAgents(_ json: String) throws {
    try json.write(to: folder.appending(path: "agents.json"), atomically: true, encoding: .utf8)
  }

  func broker(armDelay: TimeInterval = 0, matchGrace: TimeInterval = 4) -> Broker {
    var options = Broker.Options()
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
