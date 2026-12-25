import Foundation
import HuddleCore

/// Follows transcripts by reading only what was added since the last call.
actor TranscriptTailer {
  private struct Tail {
    var offset: UInt64 = 0
    var state = TranscriptState()
    var usedAt = Date()
  }
  /// Long sessions have transcripts of several hundred MB. The current plan and any open tool call are near the end.
  private let maxBacklog: UInt64 = 8 << 20
  private let projects: URL
  private var tails: [URL: Tail] = [:]
  private var locations: [SessionID: URL] = [:]

  init(claudeConfig: URL) { projects = claudeConfig.appending(path: "projects") }

  func read(_ sessions: [SessionID]) -> [SessionID: TranscriptState] {
    // Sessions end and subagents finish, while the widget stays open for days.
    tails = tails.filter { $0.value.usedAt.timeIntervalSinceNow > -600 }
    var states: [SessionID: TranscriptState] = [:]
    for session in sessions {
      if let file = locate(session) { states[session] = read(file) }
    }
    return states
  }

  /// Nil when there is no such file.
  func read(_ file: URL) -> TranscriptState? {
    guard let handle = try? FileHandle(forReadingFrom: file), let size = try? handle.seekToEnd() else { return nil }
    defer { try? handle.close() }
    var tail = tails[file] ?? Tail()
    if size < tail.offset { tail = Tail() }
    // This can cut the first line in two. The remainder is not valid JSON, so the parser ignores it.
    if size - tail.offset > maxBacklog { tail.offset = size - maxBacklog }
    if size > tail.offset, (try? handle.seek(toOffset: tail.offset)) != nil,
      let data = try? handle.read(upToCount: Int(size - tail.offset)), let end = data.lastIndex(of: UInt8(ascii: "\n"))
    {
      // What follows the last newline is a line still being written, so it is left for the next call.
      for line in data[...end].split(separator: UInt8(ascii: "\n")) {
        autoreleasepool { parseTranscriptLine(Data(line)).forEach { tail.state.apply($0) } }
      }
      tail.offset += UInt64(data.distance(from: data.startIndex, to: end) + 1)
    }
    tail.usedAt = Date()
    tails[file] = tail
    return tail.state
  }

  /// `projects/<folder>/<session>.jsonl`. How Claude names the folder is not documented, so this looks into each one.
  private func locate(_ session: SessionID) -> URL? {
    if let known = locations[session] { return known }
    guard !session.raw.contains("/") else { return nil }
    let folders = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
    let file = folders.map { $0.appending(path: session.raw + ".jsonl") }
      .first { FileManager.default.fileExists(atPath: $0.path) }
    locations[session] = file
    return file
  }
}
