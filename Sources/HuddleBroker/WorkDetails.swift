import Foundation
import HuddleCore

/// How far back the end of a transcript is read, and how long a row may be that somebody waits for.
private let farthestBack = 1 << 20
private let longestRow = 200 << 10
let mostOfTheDetails = 1 << 20
private let mostLooksBehind = 2
/// Stands on a line of its own between the teams and the details, where no other line is just this word.
private let detailsMark = "details"

/// Plain sh, for macOS and Linux. It runs after the teams, in the folder that holds the transcripts. For each of `works` it
/// prints a line `work`, the last rows that Claude wrote there, and a line `read`. The rows start with a brace and the
/// lines do not. Without the last line something was cut off or took too long.
///
/// What was handed over comes along also when Claude wrote more after it. Of a row that is too long only the name of the
/// tool is left, or something older would pass for the last thing.
///
/// The names stand in the script as they are, so they have to be plain.
func detailScript(_ works: [TeamReport.Record]) -> String {
  if works.isEmpty { return "" }
  return """
  work() {
    printf 'work\\t%s\\n' "$3"
    for file in "$1/$2/subagents/agent-$3.jsonl" "$1/$2/subagents/workflows/"*"/agent-$3.jsonl"; do
      [ -f "$file" ] && [ -r "$file" ] || continue
      # What tail gives of a longer file starts in the middle of a row. Rows about whole requests repeat what was said.
      tail -c \(farthestBack) "$file" | LC_ALL=C awk -v cut="$(($(wc -c <"$file") > \(farthestBack)))" '
        NR <= cut || substr($0, 1, 1) != "{" || !index($0, "\\"type\\":\\"assistant\\"") { next }
        substr($0, 1, 20) == "{\\"type\\":\\"api-request" { next }
        { name = match($0, /"name":"[A-Za-z0-9_-]+"/) ? substr($0, RSTART, RLENGTH) : "" }
        length($0) > \(longestRow) {
          $0 = "{\\"type\\":\\"assistant\\",\\"message\\":{\\"content\\":[{\\"type\\":\\"tool_use\\"," name "}]}}"
          if (name == "") next
        }
        { row[n++ % 3] = $0 }
        name ~ /"(SubagentHandback|StructuredOutput)"/ { handed = $0; at = n }
        END { if (at && at <= n - 3) print handed; for (i = n > 3 ? n - 3 : 0; i < n; i++) print row[i % 3] }'
      break
    done
    printf 'read\\t%s\\n' "$3"
  }
  printf '\\n%s\\n' \(detailsMark)
  {
    \(works.map { "work ./\($0.project) \($0.session.raw) \($0.id)" }.joined(separator: "\n  "))
  } </dev/null | head -c \(mostOfTheDetails)

  """
}

/// What came after the list of the sessions.
func teamsAndDetails(_ reply: Data) -> (teams: Data, details: Data) {
  guard let mark = reply.range(of: Data("\n\(detailsMark)\n".utf8)) else { return (reply, Data()) }
  return (Data(reply[..<mark.lowerBound]), Data(reply[mark.upperBound...]))
}

/// What a look brought about each work. The rows are nil when not all of them arrived.
typealias WorkPart = (id: String, rows: [Data]?)

func workParts(_ details: Data) -> [WorkPart] {
  var parts: [WorkPart] = []
  var rows: [Data] = []
  for line in details.split(separator: UInt8(ascii: "\n")) {
    if line.first == UInt8(ascii: "{") {
      rows.append(Data(line))
      continue
    }
    let words = String(decoding: line, as: UTF8.self).split(separator: "\t")
    guard words.count == 2 else { continue }
    if words[0] == "work" { (parts, rows) = (parts + [(String(words[1]), nil)], []) }
    if words[0] == "read", let last = parts.last, last.id == words[1] { parts[parts.count - 1].rows = rows }
  }
  return parts
}

/// What the work of the teams did last and what came of it. A report says only that there is some, so the details of what
/// it names come with the looks after it, a few at a time.
struct WorkDetails {
  private struct Known {
    /// The one that the report of the same look had for it. When it changes, there is more to read.
    let stamp: String
    let look: Int
    let detail: WorkDetail
    /// The work was finished by then and has not gone on since, so what it said last is what came of it.
    var isFinal = false
  }

  private var known: [String: Known] = [:]
  /// The look that last turned to each of them.
  private var readAt: [String: Int] = [:]
  /// What is still to be read. Whatever no look has turned to comes first and then what has waited longest, or work that
  /// moves all the time would keep the others from ever having their turn.
  private(set) var missing: [TeamReport.Record] = []

  /// The first of them, but no more than the script has room for. All of it goes into a pipe that holds 64 KB.
  func next(_ most: Int) -> [TeamReport.Record] {
    var room = 48 << 10
    return Array(missing.prefix(most).prefix { record in
      room -= [record.project, record.session.raw, record.id].reduce(16) { $0 + $1.utf8.count }
      return room >= 0
    })
  }

  /// Takes what the look with this number brought. Gives its report with everything that is known.
  mutating func add(_ parts: [WorkPart], look: Int, to report: TeamReport) -> TeamReport {
    var report = report
    let folders = [report.center] + report.folders
    let stamps = Dictionary(folders.flatMap { $0.records + $0.older }.map { ($0.id, $0.stamp) }, uniquingKeysWith: { first, _ in first })
    for part in parts {
      guard let stamp = stamps[part.id] else { continue }
      readAt[part.id] = look
      // Also when there is nothing in it, or it would be read again each time.
      if let rows = part.rows { known[part.id] = Known(stamp: stamp, look: look, detail: WorkDetail(rows: rows)) }
    }
    known = known.filter { stamps[$0.key] != nil }
    readAt = readAt.filter { stamps[$0.key] != nil }
    missing = folders.flatMap(lacking).sorted { (readAt[$0.id] ?? 0, $1.movedAt) < (readAt[$1.id] ?? 0, $0.movedAt) }
    fill(&report.center, look)
    for folder in report.folders.indices { fill(&report.folders[folder], look) }
    return report
  }

  /// What goes on or broke off today, and the last thing that every member finished. Nobody is told what came of the work
  /// of a helper.
  private func lacking(_ folder: TeamReport.Folder) -> [TeamReport.Record] {
    var members = Set(folder.members.map(\.name))
    let finished = (folder.records + folder.older).filter { $0.end == .finished && members.remove($0.type) != nil }
    return (folder.records.filter { $0.end == nil } + finished).filter { record in
      known[record.id]?.stamp != record.stamp && [record.project, record.session.raw, record.id].allSatisfy(isPlainName)
    }
  }

  private mutating func fill(_ folder: inout TeamReport.Folder, _ look: Int) {
    for index in folder.records.indices { fill(&folder.records[index], look) }
    for index in folder.older.indices { fill(&folder.older[index], look) }
  }

  private mutating func fill(_ record: inout TeamReport.Record, _ look: Int) {
    if record.end != .finished { known[record.id]?.isFinal = false }
    guard let found = known[record.id] else { return }
    let isUpToDate = found.stamp == record.stamp
    if record.end == nil {
      // It stands beside the time of the last move, and must not pass for what was done then when it is much older.
      record.action = isUpToDate || look - found.look <= mostLooksBehind ? found.detail.action : nil
    } else if found.isFinal || isUpToDate {
      if record.end == .finished { known[record.id]?.isFinal = true }
      record.result = found.detail.result
    }
  }
}

/// It means nothing to a shell and cannot lead out of a folder. No file system takes a longer name.
private func isPlainName(_ name: String) -> Bool {
  (1...255).contains(name.utf8.count) && name.utf8.allSatisfy { sign in
    switch sign {
    case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, UInt8(ascii: "_"), UInt8(ascii: "-"): true
    default: false
    }
  }
}
