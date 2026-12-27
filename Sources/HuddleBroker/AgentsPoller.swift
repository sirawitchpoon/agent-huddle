import Foundation
import HuddleCore
import Synchronization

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
    return await run(claude, ["agents", "--json", "--all"], environment, timeout: 4).flatMap { AgentEntry.parseList($0) }
  }
}

/// Everything the program prints, or nil when it fails, is not done in time or prints more than `limit` bytes. With
/// `keepsWhatCame` a program that is late or fails in the end still gives what it printed until then. It is
/// killed at once when the task that waits for it is cancelled, so nothing is left running after the app has quit.
func run(
  _ tool: URL, _ arguments: [String], _ environment: [String: String], input: Data? = nil, timeout: Double,
  keepsWhatCame: Bool = false, limit: Int = .max
) async -> Data? {
  let child = Child()
  return await withTaskCancellationHandler {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        let process = Process()
        let output = Pipe()
        process.executableURL = tool
        process.arguments = arguments
        process.environment = environment
        if let input {
          // Written before the program starts, so it has to fit into the pipe, and that holds 64 KB. One byte more and this
          // would wait for a reader for ever.
          guard input.count <= 64 << 10 else { return continuation.resume(returning: nil) }
          let pipe = Pipe()
          try? pipe.fileHandleForWriting.write(contentsOf: input)
          try? pipe.fileHandleForWriting.close()
          process.standardInput = pipe
        } else {
          process.standardInput = FileHandle.nullDevice
        }
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard child.start(process) else { return continuation.resume(returning: nil) }
        let deadline = Date(timeIntervalSinceNow: timeout)
        let data = read(
          output.fileHandleForReading.fileDescriptor, from: process, until: deadline, keepsWhatCame: keepsWhatCame, limit: limit)
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
        continuation.resume(returning: process.terminationStatus == 0 || keepsWhatCame ? data : nil)
      }
    }
  } onCancel: {
    child.cancel()
  }
}

/// The program that `run` waits for on one thread and that another one may have to end.
private final class Child: Sendable {
  private let state = Mutex<(process: Process?, isCancelled: Bool)>((nil, false))

  /// False when it cannot be started, or no longer should be.
  func start(_ process: Process) -> Bool {
    state.withLock {
      guard !$0.isCancelled, (try? process.run()) != nil else { return false }
      $0.process = process
      return true
    }
  }

  func cancel() {
    state.withLock {
      $0.isCancelled = true
      if let process = $0.process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
  }
}

/// Everything the process prints, or nil at the deadline. Waiting for the end of the stream alone is not enough: a
/// child process that inherited the pipe can keep it open long after `claude` has finished.
private func read(_ fd: Int32, from process: Process, until deadline: Date, keepsWhatCame: Bool, limit: Int) -> Data? {
  var data = Data()
  var chunk = [UInt8](repeating: 0, count: 65536)
  while Date() < deadline {
    let finished = !process.isRunning
    var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    let ready = poll(&poller, 1, 100)
    if ready > 0 {
      let count = Darwin.read(fd, &chunk, chunk.count)
      if count > 0 { data.append(contentsOf: chunk[..<count]) }
      if data.count > limit { return nil }
      if count == 0 { break }
    } else if finished {
      return data
    }
  }
  while process.isRunning && Date() < deadline { usleep(10_000) }
  return !keepsWhatCame && (process.isRunning || Date() >= deadline) ? nil : data
}
