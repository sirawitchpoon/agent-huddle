import Foundation
import HuddleCore

/// Runs `claude agents --json --all`, the supported way to read session state.
struct AgentsPoller: Sendable {
  let paths: Paths

  /// Nil when the command is missing, fails, hangs or prints something else.
  func poll() async -> [AgentEntry]? {
    guard let claude = paths.claude else { return nil }
    var environment = ProcessInfo.processInfo.environment
    // An npm install of claude is a script that needs `node`, which sits in the same folder.
    let folder = claude.deletingLastPathComponent().path
    environment["PATH"] = folder + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
    environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
    return await run(claude, ["agents", "--json", "--all"], environment, timeout: 4).flatMap(AgentEntry.parseList)
  }
}

private func run(_ tool: URL, _ arguments: [String], _ environment: [String: String], timeout: Double) async -> Data? {
  await withCheckedContinuation { continuation in
    DispatchQueue.global(qos: .utility).async {
      let process = Process()
      let output = Pipe()
      process.executableURL = tool
      process.arguments = arguments
      process.environment = environment
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = output
      process.standardError = FileHandle.nullDevice
      do { try process.run() } catch { return continuation.resume(returning: nil) }
      let data = read(output.fileHandleForReading.fileDescriptor, from: process, until: Date(timeIntervalSinceNow: timeout))
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      process.waitUntilExit()
      continuation.resume(returning: process.terminationStatus == 0 ? data : nil)
    }
  }
}

/// Everything the process prints, or nil at the deadline. Waiting for the end of the stream alone is not enough: a
/// child process that inherited the pipe can keep it open long after `claude` has finished.
private func read(_ fd: Int32, from process: Process, until deadline: Date) -> Data? {
  var data = Data()
  var chunk = [UInt8](repeating: 0, count: 65536)
  while Date() < deadline {
    let finished = !process.isRunning
    var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    let ready = poll(&poller, 1, 100)
    if ready > 0 {
      let count = Darwin.read(fd, &chunk, chunk.count)
      if count > 0 { data.append(contentsOf: chunk[..<count]) }
      if count == 0 { break }
    } else if finished {
      return data
    }
  }
  while process.isRunning && Date() < deadline { usleep(10_000) }
  return process.isRunning || Date() >= deadline ? nil : data
}
