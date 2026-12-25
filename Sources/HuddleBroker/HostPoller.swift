import Foundation
import HuddleCore

/// Reads the sessions of another computer over the owner's own ssh. The commands only read, and nothing that comes back
/// is run, here or there. What is read of a transcript stays in memory.
actor HostPoller {
  private let host: String
  private let ssh: URL
  private var tails: [SessionID: TranscriptTail] = [:]
  /// The sessions that worked or waited at the last look.
  private var active: [SessionID] = []
  private var looks = 0

  /// `host` has passed `isHostName`.
  init(host: String, ssh: URL) {
    self.host = host
    self.ssh = ssh
  }

  /// Nil when the computer does not answer, has no `claude`, or sends something else.
  func list() async -> [AgentEntry]? {
    await ask(listScript, limit: 1 << 20).flatMap { AgentEntry.parseList($0, host: host) }
  }

  /// Reads on in the transcripts of the sessions that work or wait. One that has just stopped is read once more, for how
  /// its turn ended. What cannot be read stays as it was.
  func transcripts(of agents: [AgentEntry]) async -> [SessionID: TranscriptState] {
    let before = active
    active = agents.filter(\.isActive).map(\.id)
    // The ids go into a command line as well.
    let wanted = (active + before).withoutRepeats
      .filter { $0.raw.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,63}/) != nil }.prefix(30)
    if !wanted.isEmpty {
      // Each look starts with another one, or the first could use up what a look may bring every time.
      looks += 1
      let first = looks % wanted.count
      let places = (wanted[first...] + wanted[..<first]).map { "\($0.raw):\(tails[$0]?.offset ?? 0)" }
      let reply = await ask(transcriptScript, places, limit: mostAtOnce)
      for piece in transcriptPieces(reply ?? Data()) where wanted.contains(piece.session) {
        tails[piece.session, default: TranscriptTail()].add(piece.bytes, from: piece.start)
      }
    }
    let listed = Set(agents.map(\.id))
    tails = tails.filter { listed.contains($0.key) }
    return tails.mapValues(\.state)
  }

  /// What the script prints there, without anything a login shell says first.
  private func ask(_ script: String, _ arguments: [String] = [], limit: Int) async -> Data? {
    // ControlMaster: a connection that we open for others to share would stay behind and hold on to our pipe.
    let options = ["BatchMode=yes", "ConnectTimeout=5", "ControlMaster=no", "ClearAllForwardings=yes", "ForwardAgent=no"]
    // The login shell gets this command, whichever shell that is. They all leave what is in single quotes alone.
    let command = (["/bin/sh -c '\(script)' huddle"] + arguments).joined(separator: " ")
    var environment = ProcessInfo.processInfo.environment
    // For a ProxyCommand such as cloudflared, when the app was opened from Finder.
    let folders = Paths.usualFolders(home: FileManager.default.homeDirectoryForCurrentUser.path)
    environment["PATH"] = ([environment["PATH"] ?? "/usr/bin:/bin"] + folders).joined(separator: ":")
    // There is some room for the first lines of the pieces, and for what a login shell says.
    let output = await run(
      ssh, ["-T"] + options.flatMap { ["-o", $0] } + ["--", host, command], environment, timeout: 10, limit: limit + 65536)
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

// The scripts are plain sh, for macOS and Linux, and must not contain a single quote.

private let listScript = """
  PATH="$PATH:\(Paths.usualFolders(home: "$HOME").joined(separator: ":"))"
  export PATH CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
  command -v claude >/dev/null || exit 1
  echo \(greeting)
  exec claude agents --json --all </dev/null
  """

/// Gets `<session>:<offset>` for each transcript and prints what `transcriptPieces` reads. One that no longer fits into
/// this look comes with a later one. A file shorter than the offset is a new one. The names of the folders start with
/// a dash, hence the `./`.
private let transcriptScript = """
  cd "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects" || exit 1
  echo \(greeting)
  left=\(mostAtOnce)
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
      tail -c "+$((from + 1))" "$file" | head -c "$count"
      break
    done
  done
  """

/// A line `<session> <offset> <length>`, that many bytes, and so on. They are counted and not marked, because a
/// transcript can contain any text.
func transcriptPieces(_ reply: Data) -> [(session: SessionID, start: UInt64, bytes: Data)] {
  var pieces: [(session: SessionID, start: UInt64, bytes: Data)] = []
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
  return pieces
}
