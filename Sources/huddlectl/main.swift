import Foundation
import HuddleBroker
import HuddleCore

let usage = """
  huddlectl serve          run the broker without the app. Prints one JSON line per change, reads commands from stdin:
                             allow <id> <digest>
                             deny <id> <digest> [message]
                             answer <id> <digest> {"Question text": ["Label"]}
                             dismiss <id>
                             quit
  huddlectl serve --list   print the sessions once and exit
  huddlectl teams          print the teams of the control room once and exit. Results are only counted
  huddlectl doctor         say which sources can be read, in counts only
  """

setvbuf(stdout, nil, _IOLBF, 0)
switch Array(CommandLine.arguments.dropFirst()) {
case ["serve"]: await serve()
case ["serve", "--list"]: await list()
case ["teams"]: await teams()
case ["doctor"]: await doctor()
default:
  print(usage)
  exit(2)
}

func serve() async {
  let broker = Broker()
  do { try await broker.start() } catch {
    printJSON(["type": "error", "error": "\(error)"])
    exit(1)
  }
  let snapshots = broker.snapshots()
  Task { for await snapshot in snapshots { printJSON(describe(snapshot)) } }
  printJSON(["type": "ready", "socket": Paths().socket.path])

  // stdin is read on its own thread, because readLine blocks.
  let lines = AsyncStream<String> { continuation in
    Thread.detachNewThread {
      while let line = readLine() { continuation.yield(line) }
      continuation.finish()
    }
  }
  for await line in lines {
    if line == "quit" { break }
    await run(line, on: broker)
  }
  await broker.stop()
}

func run(_ line: String, on broker: Broker) async {
  let words = line.split(separator: " ", maxSplits: 3).map(String.init)
  guard words.count >= 2, let uuid = UUID(uuidString: words[1]) else {
    return printJSON(["type": "error", "error": "cannot read: \(line)"])
  }
  let id = RequestID(raw: uuid)
  if words[0] == "dismiss" { return await broker.dismiss(id) }

  let rest = words.count > 3 ? words[3] : nil
  let decision: Decision? = switch words[0] {
  case "allow": .allow
  case "deny": .deny(message: rest)
  case "answer":
    rest.flatMap { try? JSONDecoder().decode([String: [String]].self, from: Data($0.utf8)) }.map { .answers($0) }
  default: nil
  }
  guard let decision, words.count >= 3 else {
    return printJSON(["type": "error", "error": "cannot read: \(line)"])
  }
  let result = await broker.answer(id, decision, seenDigest: words[2])
  printJSON(["type": "answer", "id": words[1], "result": "\(result)"])
}

func list() async {
  let sessions = await Broker().list()
  for session in sessions {
    let progress = session.steps.progress.map { "\($0.done)/\($0.total)" } ?? "-"
    let place = session.host.map { "on \($0)" } ?? ""
    // They can come from another computer and hold something that a terminal would obey.
    let (state, title) = ("\(session.state)".showingHiddenInProse, session.title.showingHiddenInProse)
    let folder = session.projectRoot.showingHiddenInProse
    print("\(state)\t\(progress)\t\(title)\t\(folder)\t\(describe(session.open))\t\(place)")
  }
  let linked = sessions.count { if case .deepLink = $0.open { true } else { false } }
  let remote = sessions.count { $0.host != nil }
  print("\(sessions.count) sessions, \(linked) with a Desktop title and link, \(remote) on other computers")
}

func teams() async {
  guard let (room, unreadable) = await Broker().teams() else { return print("no controlRoom in config.json") }
  if let trouble = room.trouble { return print("\(room.host): \(trouble)") }
  for team in [room.center] + room.teams {
    let head = team.head.map { "\($0.state)".showingHiddenInProse } ?? "not open"
    print("\(team.name.showingHiddenInProse)\t\(team.id.showingHiddenInProse)\t\(head)\t\(team.sessions.count) sessions, \(team.helpers.count) helpers")
    for work in team.broken { print("  broken: \(work.member.id.showingHiddenInProse)\t\(work.member.task ?? "")") }
    for member in team.members {
      print("  \(member.id)\t\(member.state)\t\(member.task ?? "")")
      if let work = member.work.first { print("    " + describe(work)) }
    }
  }
  print("\(room.teams.count) teams, \(room.teams.map(\.members.count).reduce(0, +)) members, \(unreadable) records cannot be read")
}

/// The words of a result are private, and this is made to be pasted somewhere.
func describe(_ work: ControlRoom.Work) -> String {
  let told = switch work.result {
  case .text(let text): "result of \(text.count) characters"
  case .fields(let fields):
    "result of \(fields.count) parts, \(fields.map { if case .text(let text) = $0.value { text.count } else { 0 } }.reduce(0, +)) characters"
  case nil: work.action ?? "nothing more known"
  }
  return "\(work.state)\tstarted \(work.startedAt.map { "\($0)" } ?? "-")\t\(told)"
}

func doctor() async {
  let paths = Paths()
  let report = await Broker(paths: paths).diagnose()
  print("claude command          \(paths.claude?.path ?? "not found")")
  print("claude agents --json    \(report.sessions.map { "\($0) sessions" } ?? "cannot be read")")
  print("Desktop session files   \(report.desktopFiles) files, \(report.desktopMatches) match a listed session")
  print("transcripts             \(report.transcripts) found, \(report.transcriptsWithCalls) with tool calls that can be read")
  for host in report.hosts {
    let name = host.name.padding(toLength: max(17, host.name.count), withPad: " ", startingAt: 0)
    print("host \(name)  \(host.sessions.map { "\($0) sessions" } ?? "cannot be read")")
  }
  if let (room, unreadable) = await Broker(paths: paths).teams(withResults: false) {
    let members = room.teams.map(\.members.count).reduce(0, +)
    let read = "\(room.teams.count) teams, \(members) members, \(unreadable) records cannot be read"
    print("control room            \(room.trouble.map { "\($0)" } ?? read)")
  }
  print("broker                  \(report.brokerRunning ? "running" : "not running")")
  let hook = paths.support.appending(path: "bin/huddle-hook").path
  print("gate log                \(report.gateLogReadable.map { $0 ? "readable" : "cannot be read" } ?? "not set")")
  print("hook program            \(FileManager.default.isExecutableFile(atPath: hook) ? "installed" : "not installed")")
}

// MARK: JSON output

func describe(_ snapshot: Snapshot) -> [String: Any] {
  [
    "type": "snapshot", "revision": snapshot.revision,
    "sessions": snapshot.sessions.map { session in
      [
        "id": session.id.raw, "kind": "\(session.kind)", "title": session.title, "projectRoot": session.projectRoot,
        "state": "\(session.state)", "nowDoing": session.nowDoing ?? "", "lastCommand": session.lastCommand ?? "",
        "steps": session.steps.steps.map { "\($0.status) \($0.text)" }, "open": describe(session.open),
        "host": session.host ?? "",
      ] as [String: Any]
    },
    "requests": snapshot.requests.map { request in
      [
        "id": request.id.raw.uuidString, "session": request.session.raw, "agentType": request.agentType ?? "",
        "tool": request.toolName, "summary": request.summary ?? "", "fullText": request.fullText,
        "digest": request.digest, "phase": "\(request.phase)", "matched": request.matchedToolUseID != nil,
      ] as [String: Any]
    },
  ]
}

func describe(_ target: OpenTarget) -> String {
  switch target {
  case .deepLink(let url): url.absoluteString
  case .terminalAttach(let job): "claude attach \(job)"
  case .none: ""
  }
}

func printJSON(_ object: [String: Any]) {
  let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
  print(String(decoding: data, as: UTF8.self))
}
