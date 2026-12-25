import Foundation
import HuddleCore

/// Some people have a PreToolUse hook of their own that stops commands with a reason, such as "this deploys". Claude
/// shows that reason on its own prompt but does not pass it to other hooks. If the gate also writes it to a log before
/// it answers, and `config.json` names that log as `gateLog`, the request shows the reason here too.
///
/// One JSON object per line with `ts`, `session_id`, `agent_id`, `command` and `reason`.
struct GateLog: Sendable {
  let file: URL
  let asked: [String: String]

  init(_ settings: GateLogSettings) {
    file = URL(filePath: (settings.path as NSString).expandingTildeInPath)
    asked = settings.asked
  }

  private static let tail: UInt64 = 512 << 10
  /// A gate may write any lower-case word in angle brackets, such as `<token>`, in place of a secret, and may keep only
  /// the first 300 UTF-16 units of a command.
  private static let kept = 300
  private static var mark: Regex<Substring> { /(?:Bearer )?<[a-z]+>/.matchingSemantics(.unicodeScalar) }
  /// A changed or cut command fits other commands too, so it counts only this close to the request.
  private static let near: TimeInterval = 60

  /// The gate logs every command it sees, so the newest row of a command tells what it said this time. A row that only
  /// may be this command cannot settle that. Then every reason that fits is shown: one too many beats one too few.
  func reason(for hook: HookInput, at arrival: Date) -> String? {
    guard hook.toolName == "Bash", let command = parseObject(hook.inputJSON)?.string("command") else { return nil }
    var possible: [String] = []
    for line in recentLines().reversed() where line.contains(hook.session.raw) {
      guard let row = parseObject(Data(line.utf8)), row.string("session_id") == hook.session.raw, row.string("agent_id") == hook.agentID,
        let logged = row.string("command")
      else { continue }
      let stopped = asked.allSatisfy { Self.text(row[$0.key]) == $0.value }
      let reason = stopped ? row.string("reason") : nil
      if logged == command && logged.utf16.count < Self.kept {
        if let reason, !possible.contains(reason) { possible.insert(reason, at: 0) }
        break
      }
      guard let reason, !possible.contains(reason), Self.fits(logged, command),
        let time = row.string("ts").flatMap(Self.date), abs(arrival.timeIntervalSince(time)) < Self.near
      else { continue }
      possible.append(reason)
    }
    return possible.isEmpty ? nil : possible.joined(separator: "\n")
  }

  /// True when `logged` can be `command` after masking and cutting. It compares UTF-16 units, as the gate counts them:
  /// the cut can fall between a Thai consonant and its vowel, and then no whole character matches any more.
  static func fits(_ logged: String, _ command: String) -> Bool {
    let wasCut = logged.utf16.count >= kept
    var pieces = logged.split(separator: mark, omittingEmptySubsequences: false).map(String.init)
    if pieces.count == 1 && !wasCut { return logged == command }
    if wasCut, let last = pieces.last, let cut = last.firstMatch(of: /<[a-z]*$/) {
      // The cut went through a mark.
      pieces[pieces.count - 1] = String(last[..<cut.range.lowerBound])
    }
    let units = pieces.map { Array($0.utf16) }
    var rest = Array(command.utf16)[...]
    guard rest.starts(with: units[0]) else { return false }
    rest = rest.dropFirst(units[0].count)
    for piece in units.dropFirst() where !piece.isEmpty {
      guard let found = rest.firstRange(of: piece) else { return false }
      rest = rest[found.upperBound...]
    }
    return wasCut || units.last!.isEmpty || Array(command.utf16).suffix(units.last!.count).elementsEqual(units.last!)
  }

  private static func text(_ value: Any?) -> String? {
    switch value {
    case let text as String: text
    case let number as NSNumber: CFGetTypeID(number) == CFBooleanGetTypeID() ? "\(number.boolValue)" : "\(number)"
    default: nil
    }
  }

  private func recentLines() -> [Substring] {
    guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
    defer { try? handle.close() }
    let end = (try? handle.seekToEnd()) ?? 0
    try? handle.seek(toOffset: end > Self.tail ? end - Self.tail : 0)
    let data = (try? handle.readToEnd()) ?? Data()
    return String(decoding: data, as: UTF8.self).split(separator: "\n")
  }

  private static func date(_ text: String) -> Date? {
    try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
  }
}
