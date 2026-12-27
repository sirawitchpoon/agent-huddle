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
    public enum End: Sendable, Equatable { case finished, failed, stopped }
    public let id: String
    public let session: SessionID
    /// The name of a member, or of a helper that has none of its own.
    public let type: String
    public let task: String?
    public var startedAt: Date?
    public let movedAt: Date
    /// The same time as that computer wrote it, so that two looks can tell whether anything moved between them.
    public let stamp: String
    public let inWorkflow: Bool
    /// The folder that Claude keeps it in.
    public let project: String
    /// Somebody else that the session had asked passed it on.
    public let isPassedOn: Bool
    public let phase: String?
    /// The name of the folder its session was opened in, unless that is the one of the team or of the centre.
    public var folder: String?
    /// Nil while no mark says that it has ended.
    public var end: End?
    /// From its transcript, which a look reads only for some of them.
    public var action: String?
    public var result: WorkResult?
  }

  public struct Folder: Sendable, Equatable {
    /// Below the root, or `.` for the root itself.
    public let path: String
    public var members: [Member] = []
    /// Of the last day, the newest first. What somebody does now is told from these alone.
    public var records: [Record] = []
    /// Of the rest of the last week, to look back at.
    public var older: [Record] = []
  }

  public let root: String
  /// The work of sessions that are in no team.
  public var center: Folder
  public var folders: [Folder]
  /// When something was last said in each session that is listed there. One without a transcript is missing: nothing was
  /// ever said in it.
  public let movedAt: [SessionID: Date]
  /// How many records are there but make no sense to us.
  public let unreadable: Int
  /// Claude no longer writes the records the way we know them. The old ones around may still make sense, so the newest
  /// ones decide.
  public let isForeign: Bool
  /// False when some of the last week was left out or did not arrive. Nobody can be said to have done nothing then.
  public let isWholeWeek: Bool
  /// What to add to a time of that computer to get one of ours.
  public let clockOffset: TimeInterval

  /// That computer may be broken or worse.
  private static let most = (folders: 60, members: 60, records: 4000, text: 300, path: 1000, age: 7 * 86400.0)
  private static let day: TimeInterval = 86400

  /// The same record can lie in several folders, and only one of them is right.
  private struct Copy {
    /// Where its session ran.
    let cwd: String
    let record: Record
  }

  /// Reads the lines that `teamScript` prints. Nil when the end is missing, because then some teams may be missing too.
  ///
  /// `week` holds the lines of `weekScript`, which can be from an earlier look, and is nil while there are none.
  public static func parse(_ data: Data, week: Data? = Data(), receivedAt: Date) -> TeamReport? {
    var root: String?
    var offset: TimeInterval?
    var folders: [Folder] = []
    var isFolderOpen = false
    var header: [String]?
    var movedAt: [SessionID: Date] = [:]
    var ends: [String: Record.End] = [:]
    var oldEnds: [String: Record.End] = [:]
    var copies: [String: [Copy]] = [:]
    var unreadable: [String: Date] = [:]
    var isWhole = false
    var isWholeWeek = week != nil

    func closeHeader() {
      if let lines = header, let member = member(from: lines), isFolderOpen, let last = folders.indices.last,
        folders[last].members.count < most.members, !folders[last].members.contains(where: { $0.name == member.name })
      { folders[last].members.append(member) }
      header = nil
    }
    /// The time of the last row, or that of the file, which can only be later.
    func time(file: String, row: String) -> Date? {
      // Whole seconds of this century. Anything else would only do harm further on.
      guard let offset, let seconds = Int(file), century.contains(seconds) else { return nil }
      let written = Date(timeIntervalSince1970: TimeInterval(seconds))
      let row = parseTime(row).flatMap { century.contains(Int($0.timeIntervalSince1970)) ? $0 : nil }
      // The time of the file has lost its fractions here.
      return min(row ?? written, written.addingTimeInterval(1)).addingTimeInterval(offset)
    }
    func isNew(_ moved: Date) -> Bool { receivedAt.timeIntervalSince(moved) < day }
    // The first ones say what time it is there.
    for line in data.split(separator: UInt8(ascii: "\n")) + (week ?? Data()).split(separator: UInt8(ascii: "\n")) {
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
        guard let now = fields(2).flatMap({ Int($0[1]) }), century.contains(now) else { return nil }
        offset = receivedAt.timeIntervalSince1970 - TimeInterval(now)
      case "root": root = fields(2)?[1]
      case "session":
        if let text = fields(4), let moved = time(file: text[1], row: text[2]), movedAt.count < most.records {
          let id = SessionID(raw: text[3])
          movedAt[id] = max(moved, movedAt[id] ?? .distantPast)
        }
      case "team":
        if folders.count == most.folders { return nil }
        let path = fields(2)?[1] ?? ""
        isFolderOpen = !path.isEmpty && path.count <= most.path && !folders.contains { $0.path == path }
        if isFolderOpen { folders.append(Folder(path: path)) }
      case "member": header = []
      case "finished": if let text = fields(2) { ends[text[1]] = .finished }
      case "failed": if let text = fields(2), ends[text[1]] == nil { ends[text[1]] = .failed }
      // From a journal that nobody wrote into for a day. Work that has moved since then went on after it.
      case "finished-before": if let text = fields(2) { oldEnds[text[1]] = .finished }
      case "failed-before": if let text = fields(2), oldEnds[text[1]] == nil { oldEnds[text[1]] = .failed }
      case "record":
        // The day and the week share this limit, and each of them can stay below its own.
        if copies.count == most.records {
          isWholeWeek = false
          break
        }
        guard let text = fields(10), let moved = time(file: text[1], row: text[2]),
          receivedAt.timeIntervalSince(moved) < most.age
        else { break }
        let (id, meta) = (text[6], parseObject(Data(text[9].utf8)))
        let isStopped = meta?["stoppedByUser"] as? Bool == true
        guard let meta, let type = meta.string("agentType"), type.count <= most.text else {
          // Work that the owner stopped before it had a name. There are always some of these.
          if !isStopped, isNew(moved) { unreadable[id] = moved }
          break
        }
        copies[id, default: []].append(Copy(
          cwd: text[8],
          record: Record(
            id: id, session: SessionID(raw: text[5]), type: type,
            task: meta.string("description").map { String($0.showingHiddenInProse.prefix(most.text)) },
            startedAt: parseTime(text[3]).map { $0.addingTimeInterval(offset ?? 0) }, movedAt: moved,
            stamp: text[2] == "-" ? text[1] : text[2], inWorkflow: text[7] == "workflow", project: text[4],
            isPassedOn: meta["spawnDepth"] as? Int ?? 1 > 1,
            phase: meta.string("workflowPhase").map { String($0.showingHiddenInProse.prefix(most.text)) },
            end: meta["finished"] as? Bool == true ? .finished : isStopped ? .stopped : nil)))
      case "cut": isWholeWeek = false
      case "end": isWhole = true
      default: break
      }
    }
    guard isWhole, let root, let offset else { return nil }

    var center = Folder(path: ".")
    let owner = Owner(root: root, folders: folders.map(\.path))
    var known: [String: Date] = [:]
    for (id, all) in copies {
      // One that lay still for a day has no say in what goes on today.
      let new = all.filter { isNew($0.record.movedAt) }
      known[id] = new.map(\.record.movedAt).max()
      // After /clear a copy can begin in the middle, and until its next row it does not even say where it ran.
      func place(_ copy: Copy) -> (team: Int?, opened: String?)? {
        let cwd = copy.cwd != "-" ? copy.cwd : all.first { $0.cwd != "-" && $0.record.project == copy.record.project }?.cwd
        return owner.of(project: copy.record.project, cwd: cwd ?? "-")
      }
      // A project that was moved has its history twice, and the copy that stayed behind goes no further. An earlier look
      // can have brought one as well, from before the work went on. When both are the same, the one that a team of today
      // has is right.
      func rank(_ copy: Copy) -> (Date, Int, Int) {
        (copy.record.movedAt, copy.record.end == nil ? 0 : 1, place(copy)?.team == nil ? 0 : 1)
      }
      let best = (new.isEmpty ? all : new).max { rank($0) < rank($1) }!
      var record = best.record
      guard let place = place(best) else { continue }
      record.startedAt = all.compactMap(\.record.startedAt).min()
      record.end = ends[id] ?? (new.isEmpty ? oldEnds[id] : nil) ?? record.end
      record.folder = place.opened.map { String($0.showingHiddenInProse.prefix(most.text)) }
      let list = new.isEmpty ? \Folder.older : \.records
      if let team = place.team { folders[team][keyPath: list].append(record) } else { center[keyPath: list].append(record) }
    }
    func sort(_ folder: inout Folder) {
      folder.records.sort { ($0.movedAt, $0.id) > ($1.movedAt, $1.id) }
      folder.older.sort { ($0.movedAt, $0.id) > ($1.movedAt, $1.id) }
    }
    for folder in folders.indices { sort(&folders[folder]) }
    sort(&center)

    let odd = unreadable.filter { known[$0.key] == nil }
    let newest = known.values.max() ?? .distantPast
    return TeamReport(
      root: root, center: center, folders: folders, movedAt: movedAt, unreadable: odd.count,
      isForeign: odd.values.count { $0 > newest } >= 3, isWholeWeek: isWholeWeek, clockOffset: offset)
  }

  private static let century = 946_684_800..<4_102_444_800

  /// Tells whose a record is.
  private struct Owner {
    private let root: String
    private let paths: [String]
    private let keys: [String]
    private let rootKey: String

    init(root: String, folders: [String]) {
      self.root = root
      paths = folders.map { root + "/" + $0 }
      keys = paths.map(Self.key)
      rootKey = Self.key(root)
    }

    /// The name of the folder that Claude keeps the history of a project in.
    private static func key(_ path: String) -> String {
      String(decoding: path.precomposedStringWithCanonicalMapping.utf16.map { unit -> UInt8 in
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: UInt8(unit)
        default: UInt8(ascii: "-")
        }
      }, as: UTF8.self)
    }

    /// The folder around `cwd`, or `cwd` itself, that has its history in `project`.
    private static func folder(of project: String, around cwd: String) -> String? {
      let path = cwd.precomposedStringWithCanonicalMapping.utf16
      guard key(cwd).hasPrefix(project), let end = path.index(path.startIndex, offsetBy: project.utf16.count, limitedBy: path.endIndex),
        end == path.endIndex || path[end] == UInt16(UInt8(ascii: "/"))
      else { return nil }
      return String(path[..<end])
    }

    /// The place of a team, or nil for the centre, and the name of the folder that the session was opened in when it is
    /// another one below. Nil for what lies outside of the root.
    func of(project: String, cwd: String) -> (team: Int?, opened: String?)? {
      func isInside(_ place: String) -> Bool { place == root || place.hasPrefix(root + "/") }
      func around(_ opened: String) -> (team: Int?, opened: String?) {
        let (team, place) = (deepest(paths, around: opened), projectRoot(of: opened))
        return (team, place == team.map { paths[$0] } ?? root ? nil : (place as NSString).lastPathComponent)
      }
      // Not moved, so the folder the session was opened in says it best. It can have gone into another one below since.
      // Two teams whose names differ only in signs that Claude turns into dashes have one folder for both.
      if let opened = Self.folder(of: project, around: cwd), isInside(opened) { return around(opened) }
      let place = projectRoot(of: cwd)
      let found = around(place)
      // Moved, and the folder has the new name while the rows still have the old one.
      let named = keys.indices.filter { project == keys[$0] || project.hasPrefix(keys[$0] + "--claude-worktrees-") }
      if let first = named.first { return (named.contains { $0 == found.team } ? found.team : first, nil) }
      return isInside(place) ? found : project == rootKey ? (nil, nil) : nil
    }
  }

  /// From the lines between the two `---` of a member's file. One without a name is no member.
  private static func member(from lines: [String]) -> Member? {
    var values: [String: [String]] = [:]
    var key: String?
    for line in lines {
      if line.first?.isWhitespace == true {
        if let key { values[key]?.append(line.trimmingCharacters(in: .whitespaces)) }
      } else if let colon = line.firstIndex(of: ":"), line[..<colon].allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "_" || $0 == "-") }) {
        key = String(line[..<colon])
        let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        // `>` and `|` announce text on the lines that follow.
        values[key!] = [">", ">-", ">+", "|", "|-", "|+"].contains(value) ? [] : [value]
      }
    }
    func value(_ key: String) -> String? {
      guard var text = values[key]?.filter({ !$0.isEmpty }).joined(separator: " ") else { return nil }
      if let quote = text.first, quote == "\"" || quote == "'", text.count > 1, text.last == quote { text = String(text.dropFirst().dropLast()) }
      return text.isEmpty ? nil : String(text.showingHiddenInProse.prefix(most.text))
    }
    return value("name").map { Member(name: $0, role: value("description"), color: value("color")) }
  }
}

/// The place in `folders` of the deepest one around a path.
func deepest(_ folders: [String], around path: String) -> Int? {
  folders.indices.filter { path == folders[$0] || path.hasPrefix(folders[$0] + "/") }.max { folders[$0].count < folders[$1].count }
}
