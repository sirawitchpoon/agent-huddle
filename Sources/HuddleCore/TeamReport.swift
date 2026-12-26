import Foundation

/// What another computer says about the teams in one folder: who belongs to them, and what was recorded about the work
/// of each. Claude Code does not document the files behind the records, so this is the only place that knows their shape.
public struct TeamReport: Sendable, Equatable {
  public struct Member: Sendable, Equatable {
    /// What the records call it.
    public let name: String
    public let role: String?
    public let color: String?
  }

  /// One piece of work that a session handed to somebody.
  public struct Record: Sendable, Equatable {
    public let id: String
    public let session: SessionID
    /// The name of a member, or of a helper that has none of its own.
    public let type: String
    public let task: String?
    public let startedAt: Date?
    public let movedAt: Date
    public let inWorkflow: Bool
    public var isFinished: Bool
  }

  public struct Folder: Sendable, Equatable {
    /// Below the root.
    public let path: String
    public var members: [Member] = []
    public var records: [Record] = []
  }

  public let root: String
  public let folders: [Folder]
  /// When something was last written about each session that is listed there. One without a transcript is missing: nothing
  /// was ever said in it.
  public let movedAt: [SessionID: Date]
  /// How many records are there but make no sense to us.
  public let unreadable: Int
  /// What to add to a time of that computer to get one of ours.
  public let clockOffset: TimeInterval

  /// Claude no longer writes the records the way we know them.
  public var isForeign: Bool { unreadable >= 3 && folders.allSatisfy(\.records.isEmpty) }

  /// That computer may be broken or worse.
  private static let most = (folders: 60, members: 60, records: 1000, text: 300, path: 1000)

  /// The same record can lie in several folders, and only one of them is right.
  private struct Copy {
    let folder: Int
    let cwd: String
    var record: Record
  }

  /// Reads the lines that `teamScript` prints. Nil when the end is missing, because then some teams may be missing too.
  public static func parse(_ data: Data, receivedAt: Date) -> TeamReport? {
    var root: String?
    var offset: TimeInterval?
    var folders: [Folder] = []
    var keys: [String] = []
    var isFolderOpen = false
    var header: [String]?
    var movedAt: [SessionID: Date] = [:]
    var finished: Set<String> = []
    var copies: [String: [Copy]] = [:]
    var unreadable: Set<String> = []
    var isWhole = false

    func closeHeader() {
      if let lines = header, let member = member(from: lines), isFolderOpen, let last = folders.indices.last,
        folders[last].members.count < most.members, !folders[last].members.contains(where: { $0.name == member.name })
      { folders[last].members.append(member) }
      header = nil
    }
    func time(_ text: String) -> Date? {
      // Whole seconds of this century. Anything else would only do harm further on.
      guard let offset, let seconds = Int(text), (946_684_800..<4_102_444_800).contains(seconds) else { return nil }
      return Date(timeIntervalSince1970: TimeInterval(seconds) + offset)
    }
    for line in data.split(separator: UInt8(ascii: "\n")) {
      if line.first == UInt8(ascii: "|") {
        header?.append(String(decoding: line.dropFirst(), as: UTF8.self))
        continue
      }
      closeHeader()
      /// The last field may hold tabs of its own.
      func fields(_ count: Int) -> [String]? {
        let parts = line.split(separator: UInt8(ascii: "\t"), maxSplits: count - 1, omittingEmptySubsequences: false)
        return parts.count == count ? parts.map { String(decoding: $0, as: UTF8.self) } : nil
      }
      switch String(decoding: line.prefix { $0 != UInt8(ascii: "\t") }, as: UTF8.self) {
      case "now":
        guard let now = fields(2).flatMap({ Int($0[1]) }), (946_684_800..<4_102_444_800).contains(now) else { return nil }
        offset = receivedAt.timeIntervalSince1970 - TimeInterval(now)
      case "root": root = fields(2)?[1]
      case "session":
        if let text = fields(3), let moved = time(text[1]), movedAt.count < most.records {
          let id = SessionID(raw: text[2])
          movedAt[id] = max(moved, movedAt[id] ?? .distantPast)
        }
      case "team":
        if folders.count == most.folders { return nil }
        guard let text = fields(3), text[2].count <= most.path, !folders.contains(where: { $0.path == text[2] }) else {
          isFolderOpen = false
          break
        }
        folders.append(Folder(path: text[2]))
        keys.append(text[1])
        isFolderOpen = true
      case "member": header = []
      case "result": if let text = fields(2) { finished.insert(text[1]) }
      case "record":
        guard isFolderOpen, let text = fields(8), copies.count < most.records * 4 else { break }
        let meta = parseObject(Data(text[7].utf8))
        guard let moved = time(text[1]), let meta, let type = meta.string("agentType"), type.count <= most.text else {
          // Work that the owner stopped before it had a name. There are always some of these.
          if meta?["stoppedByUser"] as? Bool != true { unreadable.insert(text[4]) }
          break
        }
        copies[text[4], default: []].append(Copy(
          folder: folders.count - 1, cwd: text[6],
          record: Record(
            id: text[4], session: SessionID(raw: text[3]), type: type,
            task: meta.string("description").map { String($0.showingHiddenInProse.prefix(most.text)) },
            startedAt: parseTime(text[2]).map { $0.addingTimeInterval(offset ?? 0) }, movedAt: moved,
            inWorkflow: text[5] == "workflow", isFinished: meta["finished"] as? Bool == true)))
      case "end": isWhole = true
      default: break
      }
    }
    guard isWhole, let root, let offset else { return nil }

    for (id, copies) in copies {
      // A project that was moved has its history twice, and the copy that stayed behind goes no further.
      var best = copies.max { ($0.record.isFinished ? 1 : 0, $0.record.movedAt) < ($1.record.isFinished ? 1 : 0, $1.record.movedAt) }!
      // Two teams whose names differ only in signs that Claude turns into dashes have one folder for both.
      best = copies.first { copy in
        let path = root + "/" + folders[copy.folder].path
        return keys[copy.folder] == keys[best.folder] && (copy.cwd == path || copy.cwd.hasPrefix(path + "/"))
      } ?? best
      if finished.contains(id) { best.record.isFinished = true }
      if folders[best.folder].records.count < most.records { folders[best.folder].records.append(best.record) }
    }
    for folder in folders.indices { folders[folder].records.sort { ($0.movedAt, $0.id) > ($1.movedAt, $1.id) } }
    return TeamReport(
      root: root, folders: folders, movedAt: movedAt, unreadable: unreadable.subtracting(copies.keys).count, clockOffset: offset)
  }

  /// From the lines between the two `---` of a member's file. One without a name is no member.
  private static func member(from lines: [String]) -> Member? {
    var values: [String: String] = [:]
    var key: String?
    for line in lines {
      if let match = line.wholeMatch(of: /([A-Za-z_-]+):\s*(.*?)\s*/) {
        key = String(match.1)
        // `>` and `|` announce text on the lines that follow.
        values[key!] = match.2.wholeMatch(of: /[>|][+-]?/) != nil ? "" : String(match.2)
      } else if let key, line.first?.isWhitespace == true {
        values[key] = [values[key] ?? "", line.trimmingCharacters(in: .whitespaces)].filter { !$0.isEmpty }.joined(separator: " ")
      }
    }
    func value(_ key: String) -> String? {
      guard var text = values[key] else { return nil }
      if let quote = text.first, quote == "\"" || quote == "'", text.count > 1, text.last == quote { text = String(text.dropFirst().dropLast()) }
      return text.isEmpty ? nil : String(text.showingHiddenInProse.prefix(most.text))
    }
    return value("name").map { Member(name: $0, role: value("description"), color: value("color")) }
  }
}
