import Foundation
import HuddleCore

/// Reads the sessions of another computer over the owner's own ssh. The commands only read, and nothing that comes back
/// is run, here or there. What is read of a transcript stays in memory.
actor HostPoller {
  struct Look: Sendable {
    let agents: [AgentEntry]
    let transcripts: [SessionID: TranscriptState]
    /// Nil when nobody asked for it, and when it did not arrive as a whole. The sessions count all the same.
    let teams: TeamReport?
  }

  private let host: String
  private let ssh: URL
  private var tails: [SessionID: TranscriptTail] = [:]
  /// The sessions that worked or waited at the last look.
  private var active: [SessionID] = []
  /// Whose transcripts the next look reads.
  private var wanted: [SessionID] = []
  private var looks = 0
  private var details = WorkDetails()
  /// How much work a look asks about. Less when that computer or the way there is slow.
  private var detailsAtOnce = mostDetails
  /// What the teams did in the last week, without the last day, as it came. Nil until it did.
  private var week: Data?
  private var teamsPause = Pause()
  /// Each of its own, because the teams can be known all the same.
  private var detailsPause = Pause()
  private var weekPause = Pause()
  private let patience: TimeInterval
  private let weekLasts: TimeInterval
  /// Something works or waits there whose transcript was not asked for yet, because this look is what found it.
  private(set) var missesTranscripts = false
  /// The same about the work of the teams.
  var missesDetails: Bool { !details.missing.isEmpty && detailsPause.isOver }
  /// The next look will bring more, whether or not anything happens until then.
  var isBehind: Bool { missesTranscripts || missesDetails }

  /// `host` has passed `isHostName`.
  init(host: String, ssh: URL, patience: TimeInterval = 10, weekLasts: TimeInterval = 600) {
    self.host = host
    self.ssh = ssh
    self.patience = patience
    self.weekLasts = weekLasts
  }

  /// The sessions, and what was added to the transcripts of those that worked or waited at the last look. One that has
  /// stopped is read once more, for how its turn ended. What cannot be read stays as it was.
  ///
  /// With the folder that holds the teams, they come as well, and the details of the work that the last look found, or
  /// of `most` of it. What they did in the last week comes with the first look and then only every ten minutes: it is
  /// nearly all there is to send, and hardly ever changes.
  ///
  /// It is one connection for everything. Some servers turn away whoever opens six within half a minute.
  ///
  /// Nil when the computer does not answer, has no `claude`, or sends something else.
  func look(teamsIn root: String? = nil, most: Int? = nil) async -> Look? {
    looks += 1
    // Each look starts with another session, or the first could use up what a look may bring every time.
    let first = wanted.isEmpty ? 0 : looks % wanted.count
    let places = (wanted[first...] + wanted[..<first]).map { "\($0.raw):\(tails[$0]?.offset ?? 0)" }
    let asked = ContinuousClock.now
    let root = teamsPause.isOver ? root : nil
    let works = root != nil && detailsPause.isOver ? details.next(most ?? detailsAtOnce) : []
    let asksForWeek = root != nil && weekPause.isOver
    guard let (pieces, rest) = await ask(places, teamsIn: root, works, week: asksForWeek).map(transcriptPieces),
      let (list, others) = listAndTeams(rest), let agents = AgentEntry.parseList(list, host: host)
    else { return nil }
    let took = ContinuousClock.now - asked
    // This Mac slept meanwhile, and what came before that is old news.
    if took > .seconds(patience + 2) { return nil }
    // Only a look that they may have made slow says anything about them.
    if !works.isEmpty, !asksForWeek {
      if took > .seconds(patience / 2) { detailsAtOnce = max(1, detailsAtOnce / 2) }
      else { detailsAtOnce = min(mostDetails, took < .seconds(patience / 4) ? detailsAtOnce * 2 : detailsAtOnce + 1) }
    }
    let (today, isWeekBegun, week) = todayAndWeek(others)
    if let week {
      self.week = week
    } else if asksForWeek {
      // What turned a day old since the last time is missing in it.
      self.week?.append(Data("cut\n".utf8))
    }
    let (teams, parts) = teamsAndDetails(today)
    let report = root == nil ? nil : TeamReport.parse(teams, week: self.week, receivedAt: Date())
      .map { details.add(workParts(parts), look: looks, to: $0) }
    // They come one after the other, so only the first that did not arrive can have taken too long.
    let isLate = took >= .seconds(patience)
    if report == nil {
      if root != nil, isLate { teamsPause.begin() }
    } else {
      teamsPause = Pause()
      let isLateBefore = isLate && !isWeekBegun
      if !works.isEmpty { if isLateBefore { detailsPause.begin() } else { detailsPause = Pause() } }
      if week != nil { weekPause = Pause(until: .now + .seconds(weekLasts)) } else if asksForWeek, !isLateBefore { weekPause.begin() }
    }
    for piece in pieces where wanted.contains(piece.session) {
      tails[piece.session, default: TranscriptTail()].add(piece.bytes, from: piece.start)
    }
    let (read, before) = (wanted, active)
    active = agents.filter(\.isActive).map(\.id)
    // The ids go into a command line.
    wanted = Array((active + before).withoutRepeats
      .filter { $0.raw.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,63}/) != nil }.prefix(30))
    missesTranscripts = wanted.contains { active.contains($0) && !read.contains($0) }
    let listed = Set(agents.map(\.id))
    tails = tails.filter { listed.contains($0.key) }
    return Look(agents: agents, transcripts: tails.mapValues(\.state), teams: report)
  }

  /// What the script prints there, without anything a login shell says first. When the time is up it is what came until
  /// then: the sessions come before the teams and must not be lost with them.
  private func ask(_ places: [String], teamsIn root: String?, _ works: [TeamReport.Record], week: Bool) async -> Data? {
    let options = [
      "BatchMode=yes", "ConnectTimeout=5", "ClearAllForwardings=yes", "ForwardAgent=no", "ForwardX11=no",
      // A connection that we open for others to share would stay behind and hold on to our pipe.
      "ControlMaster=no",
      // What the owner's config starts for a person at a terminal, there and here.
      "RemoteCommand=none", "PermitLocalCommand=no",
      // Transcripts and records shrink to a small part.
      "Compression=yes",
    ]
    var environment = ProcessInfo.processInfo.environment
    // For a ProxyCommand such as cloudflared, when the app was opened from Finder.
    let folders = Paths.usualFolders(home: FileManager.default.homeDirectoryForCurrentUser.path)
    environment["PATH"] = ([environment["PATH"] ?? "/usr/bin:/bin"] + folders).joined(separator: ":")
    // The script goes in on stdin. As an argument the login shell would read it first, and not all of them take a line
    // break inside quotes. The places hold nothing that means something to any of them.
    let command = (["/bin/sh -s"] + places).joined(separator: " ")
    // There is some room for the first lines of the pieces, and for what a login shell says.
    let limit = mostAtOnce + mostOfTheTeams * (week ? 2 : 1) + (works.isEmpty ? 0 : mostOfTheDetails) + mostOfTheList + 65536
    let output = await run(
      ssh, ["-T"] + options.flatMap { ["-o", $0] } + ["--", host, command], environment, input: Data(hostScript(teamsIn: root, works, week: week).utf8),
      timeout: patience, keepsWhatCame: true, limit: limit)
    guard let output, let start = output.firstRange(of: Data((greeting + "\n").utf8)) else { return nil }
    return Data(output[start.upperBound...])
  }
}

/// For something that took so long that nothing else could follow. It must not keep that computer busy, and it goes on over
/// there after our ssh has ended, so the next time has to wait longer each time.
struct Pause {
  private(set) var end: ContinuousClock.Instant
  private var next = Duration.seconds(60)
  init(until end: ContinuousClock.Instant = .now) { self.end = end }
  var isOver: Bool { .now >= end }
  mutating func begin(at now: ContinuousClock.Instant = .now) { (end, next) = (now + next, min(next * 2, .seconds(3600))) }
}

/// Stands before the output that is meant for us.
private let greeting = "agent-huddle-reply"

/// How far back the first look into a transcript goes, and how much of all of them one look brings. The second has to be
/// larger than the single rows of 1 MB that a screenshot makes.
private let backlog = 512 << 10
private let mostAtOnce = 2 << 20
private let mostOfTheList = 256 << 10
private let mostDetails = 12
/// Each stands on a line of its own, before the list of the sessions and after it. The list is JSON, where no line can be
/// just a word.
private let listMark = "list"
private let teamsMark = "teams"

/// Plain sh, for macOS and Linux. It gets `<session>:<offset>` for each transcript and prints what `transcriptPieces`
/// reads, then the list, then the teams, the details of `works` and the week. A piece that no longer fits into this look comes with a
/// later one. A file shorter than the offset is a new one. The names of the folders start with a dash, hence the `./`.
/// Nothing in here may read stdin, where the rest of the script is.
func hostScript(teamsIn root: String?, _ works: [TeamReport.Record], week: Bool) -> String {
  """
  PATH="$PATH:\(Paths.usualFolders(home: "$HOME").joined(separator: ":"))"
  export PATH CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
  command -v claude >/dev/null || exit 1
  echo \(greeting)
  left=\(mostAtOnce)
  if cd "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects" 2>/dev/null; then
    for place; do
      for file in ./*/"${place%:*}.jsonl"; do
        [ -r "$file" ] || break
        from=${place#*:}
        size=$(($(wc -c <"$file")))
        most=\(mostAtOnce)
        [ "$from" -le "$size" ] || from=0
        [ "$from" -gt 0 ] || most=\(backlog)
        [ $((size - from)) -le "$most" ] || from=$((size - most))
        count=$((size - from))
        [ "$count" -gt 0 ] && [ "$count" -le "$left" ] || break
        left=$((left - count))
        echo "${place%:*} $from $count"
        tail -c "+$((from + 1))" "$file" </dev/null | head -c "$count"
        break
      done
    done
  fi
  list=$(cd / && claude agents --json --all </dev/null) || exit 1
  printf '%s\\n' \(listMark) "$list" \(teamsMark)
  \(root.map { teamScript(root: $0) + detailScript(works) + (week ? weekScript(root: $0) : "") } ?? "")

  """
}

/// Nil without both marks, which means that the list did not arrive as a whole.
func listAndTeams(_ reply: Data) -> (list: Data, teams: Data)? {
  let start = Data((listMark + "\n").utf8)
  guard reply.starts(with: start), let end = reply.firstRange(of: Data("\n\(teamsMark)\n".utf8)) else { return nil }
  return (Data(reply[(reply.startIndex + start.count)..<max(end.lowerBound, reply.startIndex + start.count)]), Data(reply[end.upperBound...]))
}

typealias TranscriptPiece = (session: SessionID, start: UInt64, bytes: Data)

/// A line `<session> <offset> <length>`, that many bytes, and so on, and what comes after the last of them. The bytes are
/// counted and not marked, because a transcript can contain any text.
func transcriptPieces(_ reply: Data) -> (pieces: [TranscriptPiece], rest: Data) {
  var pieces: [TranscriptPiece] = []
  var rest = reply[...]
  while let end = rest.firstIndex(of: UInt8(ascii: "\n")),
    // Few enough digits that adding to them cannot overflow.
    let head = String(decoding: rest[..<end], as: UTF8.self).wholeMatch(of: /([A-Za-z0-9-]+) ([0-9]{1,15}) ([0-9]{1,9})/),
    let start = UInt64(head.2), let length = Int(head.3)
  {
    let bytes = rest[(end + 1)...].prefix(length)
    pieces.append((SessionID(raw: String(head.1)), start, bytes))
    rest = rest[bytes.endIndex...]
  }
  return (pieces, Data(rest))
}
