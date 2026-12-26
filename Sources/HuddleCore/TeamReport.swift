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
    /// Below the root, or `.` for the root itself.
    public let path: String
    public var members: [Member] = []
    public var records: [Record] = []
    /// When something was last written about each session.
    public var movedAt: [SessionID: Date] = [:]
  }

  public let root: String
  public let folders: [Folder]
  /// How many records are there but make no sense to us.
  public let unreadable: Int
  /// What to add to a time of that computer to get one of ours.
  public let clockOffset: TimeInterval

  /// That computer may be broken or worse, and the broker goes through all of this for every snapshot.
  private static let most = (folders: 60, members: 60, records: 1000, text: 300)

  /// Reads the lines that `teamScript` prints. Nil when the end is missing, because then some teams may be missing too.
  public static func parse(_ data: Data, receivedAt: Date) -> TeamReport? {
    var root: String?
    var offset: TimeInterval?
    var folders: [Folder] = []
    var header: [String]?
    var finished: Set<String> = []
    var seen: Set<String> = []
    var unreadable = 0
    var isWhole = false

    func closeHeader() {
      if let lines = header, let member = member(from: lines), let last = folders.indices.last,
        folders[last].members.count < most.members, !folders[last].members.contains(where: { $0.name == member.name })
      { folders[last].members.append(member) }
      header = nil
    }
    for line in data.split(separator: UInt8(ascii: "\n")) {
      if line.first == UInt8(ascii: "|") {
        header?.append(String(decoding: line.dropFirst(), as: UTF8.self))
        continue
      }
      closeHeader()
      let fields = line.split(separator: UInt8(ascii: "\t"), maxSplits: 6, omittingEmptySubsequences: false)
      let text = fields.map { String(decoding: $0, as: UTF8.self) }
      func time(_ index: Int) -> Date? {
        guard let offset, text.indices.contains(index), let seconds = TimeInterval(text[index]) else { return nil }
        return Date(timeIntervalSince1970: seconds + offset)
      }
      switch (text[0], text.count) {
      case ("now", 2): offset = TimeInterval(text[1]).map { receivedAt.timeIntervalSince1970 - $0 }
      case ("root", 2): root = text[1]
      case ("team", 2):
        if folders.count == most.folders { return nil }
        folders.append(Folder(path: text[1]))
      case ("member", 2): header = []
      case ("session", 3):
        if let last = folders.indices.last, let moved = time(1) { folders[last].movedAt[SessionID(raw: text[2])] = moved }
      case ("result", 2): finished.insert(text[1])
      case ("record", 7):
        // The same history can lie in two folders, when a project was moved.
        guard let last = folders.indices.last, folders[last].records.count < most.records, seen.insert(text[4]).inserted
        else { break }
        guard let moved = time(1), let meta = parseObject(Data(fields[6])), let type = meta.string("agentType") else {
          unreadable += 1
          break
        }
        folders[last].records.append(Record(
          id: text[4], session: SessionID(raw: text[3]), type: type,
          task: meta.string("description").map { String($0.showingHiddenInProse.prefix(most.text)) },
          startedAt: parseTime(text[2]).map { $0.addingTimeInterval(offset ?? 0) }, movedAt: moved,
          inWorkflow: text[5] == "workflow", isFinished: meta["finished"] as? Bool == true))
      case ("end", 1): isWhole = true
      default: break
      }
    }
    guard isWhole, let root, let offset else { return nil }
    for folder in folders.indices {
      for record in folders[folder].records.indices where finished.contains(folders[folder].records[record].id) {
        folders[folder].records[record].isFinished = true
      }
    }
    return TeamReport(root: root, folders: folders, unreadable: unreadable, clockOffset: offset)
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
