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
  /// Something works or waits there whose transcript was not asked for yet, because this look is what found it.
  private(set) var isBehind = false

  /// `host` has passed `isHostName`.
  init(host: String, ssh: URL) {
    self.host = host
    self.ssh = ssh
  }

  /// The sessions, and what was added to the transcripts of those that worked or waited at the last look. One that has
  /// stopped is read once more, for how its turn ended. What cannot be read stays as it was.
  ///
  /// With the folder that holds the teams, they come as well.
  ///
  /// It is one connection for everything. Some servers turn away whoever opens six within half a minute.
  ///
  /// Nil when the computer does not answer, has no `claude`, or sends something else.
  func look(teamsIn root: String? = nil) async -> Look? {
    looks += 1
    // Each look starts with another session, or the first could use up what a look may bring every time.
    let first = wanted.isEmpty ? 0 : looks % wanted.count
    let places = (wanted[first...] + wanted[..<first]).map { "\($0.raw):\(tails[$0]?.offset ?? 0)" }
    guard let (pieces, rest) = await ask(places, teamsIn: root).map(transcriptPieces),
      let (teams, list) = teamsAndList(rest), let agents = AgentEntry.parseList(list, host: host)
    else { return nil }
    for piece in pieces where wanted.contains(piece.session) {
      tails[piece.session, default: TranscriptTail()].add(piece.bytes, from: piece.start)
    }
    let (asked, before) = (wanted, active)
    active = agents.filter(\.isActive).map(\.id)
    // The ids go into a command line.
    wanted = Array((active + before).withoutRepeats
      .filter { $0.raw.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,63}/) != nil }.prefix(30))
    isBehind = wanted.contains { active.contains($0) && !asked.contains($0) }
    let listed = Set(agents.map(\.id))
    tails = tails.filter { listed.contains($0.key) }
    return Look(
      agents: agents, transcripts: tails.mapValues(\.state),
      teams: root == nil ? nil : TeamReport.parse(teams, receivedAt: Date()))
  }

  /// What the script prints there, without anything a login shell says first.
  private func ask(_ places: [String], teamsIn root: String?) async -> Data? {
    let options = [
      "BatchMode=yes", "ConnectTimeout=5", "ClearAllForwardings=yes", "ForwardAgent=no", "ForwardX11=no",
      // A connection that we open for others to share would stay behind and hold on to our pipe.
      "ControlMaster=no",
      // What the owner's config starts for a person at a terminal, there and here.
      "RemoteCommand=none", "PermitLocalCommand=no",
    ]
    var environment = ProcessInfo.processInfo.environment
    // For a ProxyCommand such as cloudflared, when the app was opened from Finder.
    let folders = Paths.usualFolders(home: FileManager.default.homeDirectoryForCurrentUser.path)
    environment["PATH"] = ([environment["PATH"] ?? "/usr/bin:/bin"] + folders).joined(separator: ":")
    // The script goes in on stdin. As an argument the login shell would read it first, and not all of them take a line
    // break inside quotes. The places hold nothing that means something to any of them.
    let command = (["/bin/sh -s"] + places).joined(separator: " ")
    // There is some room for the first lines of the pieces, and for what a login shell says.
    let output = await run(
      ssh, ["-T"] + options.flatMap { ["-o", $0] } + ["--", host, command], environment, input: Data(script(teamsIn: root).utf8),
      timeout: 10, limit: mostAtOnce + mostOfTheTeams + mostOfTheList + 65536)
    guard let output, let start = output.firstRange(of: Data((greeting + "\n").utf8)) else { return nil }
    return Data(output[start.upperBound...])
  }
}

/// Stands before the output that is meant for us.
private let greeting = "agent-huddle-reply"

/// How far back the first look into a transcript goes, and how much of all of them one look brings. The second has to be
/// larger than the single rows of 1 MB that a screenshot makes.
private let backlog = 512 << 10
private let mostAtOnce = 2 << 20
private let mostOfTheList = 256 << 10
/// Stands on a line of its own before the list of the sessions. What the teams say comes before it.
private let listMark = "list"

/// Plain sh, for macOS and Linux. It gets `<session>:<offset>` for each transcript and prints what `transcriptPieces`
/// reads, then the list. A piece that no longer fits into this look comes with a later one. A file shorter than the offset
/// is a new one. The names of the folders start with a dash, hence the `./`. Nothing in here may read stdin, where the
/// rest of the script is.
private func script(teamsIn root: String?) -> String {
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
    \(root.map(teamScript) ?? "")
  fi
  cd / && echo \(listMark) && exec claude agents --json --all </dev/null

  """
}

/// Nil without the mark, which means that the script did not get that far.
func teamsAndList(_ reply: Data) -> (teams: Data, list: Data)? {
  let mark = Data((listMark + "\n").utf8)
  if reply.starts(with: mark) { return (Data(), Data(reply.dropFirst(mark.count))) }
  guard let found = reply.firstRange(of: Data("\n".utf8) + mark) else { return nil }
  return (Data(reply[..<found.lowerBound]), Data(reply[found.upperBound...]))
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
