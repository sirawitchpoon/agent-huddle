import Foundation
import HuddleCore
import Testing

@testable import HuddleBroker

/// What each piece of work did last and what came of it, read by the real script from real files. One after the other,
/// because there are many files and the tests beside them count seconds.
@Suite(.serialized) struct WorkTests {
  let sandbox: Sandbox
  let home: URL
  let base: String
  let poller: HostPoller

  init() throws {
    sandbox = try Sandbox()
    home = try sandbox.addHost("harbor", agents: "[]")
    for name in ["tovan", "suri"] {
      let folder = home.appending(path: "work/map/.claude/agents")
      try createPrivateFolder(folder)
      try "---\nname: \(name)\n---\n".write(to: folder.appending(path: name + ".md"), atomically: true, encoding: .utf8)
    }
    base = try #require(home.appending(path: "work/map").path.withCString { realpath($0, nil) }.map { String(cString: $0) })
    poller = HostPoller(host: "harbor", ssh: sandbox.paths.ssh, patience: 20)
    try #"[{"sessionId":"h1","status":"busy","cwd":"\#(base)"}]"#
      .write(to: home.appending(path: "agents.json"), atomically: true, encoding: .utf8)
    try write(#"{"controlRoom":{"host":"harbor","root":"~/work"}}"#, to: sandbox.paths.config)
    // Every script that reaches that computer is kept, one after the other.
    try addProgram("shell", #"tee -a "$HOME/scripts" | /bin/sh "$@""#)
    try home.appending(path: "bin/shell").path.write(to: home.appending(path: "login-shell"), atomically: true, encoding: .utf8)
  }

  private func write(_ text: String, to file: URL) throws {
    try createPrivateFolder(file.deletingLastPathComponent())
    try text.write(to: file, atomically: true, encoding: .utf8)
  }

  private func addProgram(_ name: String, _ script: String) throws {
    let file = home.appending(path: "bin/" + name)
    try write("#!/bin/sh\n\(script)\n", to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
  }

  private var session: URL {
    home.appending(path: ".claude/projects/" + base.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "-" }.joined() + "/h1/subagents")
  }

  /// `rows` is what Claude wrote there. The row after them tells the time, as the result of a call does.
  private func addWork(
    _ id: String, meta: String = #"{"agentType":"tovan"}"#, _ rows: [String], secondsAgo: Double = 0, below: String = ""
  ) throws {
    let folder = session.appending(path: below)
    let time = Date(timeIntervalSinceNow: -secondsAgo).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    let last = #"{"type":"user","message":{"content":"x"},"timestamp":"\#(time)","cwd":"\#(base)"}"#
    try write(meta, to: folder.appending(path: "agent-\(id).meta.json"))
    try write((rows + [last]).joined(separator: "\n") + "\n", to: folder.appending(path: "agent-\(id).jsonl"))
  }

  private static let finished = #"{"agentType":"tovan","finished":true}"#
  private static func row(_ block: String, type: String = "assistant") -> String { #"{"type":"\#(type)","message":{"content":[\#(block)]}}"# }
  private static func call(_ name: String, _ input: String) -> String { row(#"{"type":"tool_use","id":"t","name":"\#(name)","input":\#(input)}"#) }
  private static func handBack(_ text: String) -> String { call("SubagentHandback", #"{"message":"\#(text)"}"#) }
  private static func edit(_ file: String) -> String { call("Edit", #"{"file_path":"/w/\#(file)"}"#) }
  private static let thinking = row(#"{"type":"thinking","thinking":"Hm"}"#)

  /// The work of one more look, by its id.
  private func look() async throws -> [String: TeamReport.Record] {
    let report = try #require(await poller.look(teamsIn: "~/work")?.teams)
    return Dictionary(uniqueKeysWithValues: (report.folders[0].records + report.folders[0].older).map { ($0.id, $0) })
  }

  /// What each look asked for.
  private var asked: [[String]] {
    let scripts = (try? String(contentsOf: home.appending(path: "scripts"), encoding: .utf8)) ?? ""
    return scripts.components(separatedBy: "echo agent-huddle-reply\n").dropFirst().map { script in
      script.split(separator: "\n").filter { $0.hasPrefix("  work ./") }.map { String($0.split(separator: " ").last!) }
    }
  }

  @Test func theDetailsComeOneLookAfterTheWork() async throws {
    try addWork("on", [Self.edit("a.md"), Self.edit("Chart.swift"), Self.thinking])
    try addWork("over", meta: Self.finished, [Self.edit("a.md"), Self.handBack("All *good*")], secondsAgo: 90_000)
    let first = try await look()
    #expect(first["on"]?.action == nil && first["over"]?.result == nil && first.count == 2)
    #expect(await poller.isBehind)
    for _ in 0..<2 {
      let next = try await look()
      #expect(next["on"]?.action == "Edit Chart.swift" && next["on"]?.result == nil)
      #expect(next["over"]?.action == nil && next["over"]?.result == .text("All *good*"))
      #expect(await !poller.isBehind)
    }
    #expect(asked == [[], ["on", "over"], []])
  }

  /// What is known stays until the new details are there.
  @Test func workThatMovedIsReadAgain() async throws {
    try addWork("a", [Self.edit("one.md")], secondsAgo: 60)
    _ = try await look()
    #expect(try await look()["a"]?.action == "Edit one.md")
    try addWork("a", [Self.edit("two.md")], secondsAgo: 30)
    #expect(try await look()["a"]?.action == "Edit one.md")
    #expect(try await look()["a"]?.action == "Edit two.md")
    #expect(asked == [[], ["a"], [], ["a"]])
  }

  /// It stands beside the time of the last move. When the details are left alone for a while, it is from long before that.
  @Test func anOldActionIsNotToldAsTheLastOne() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func report(_ ago: Int) throws -> TeamReport {
      let record = #"record\t\#(1_800_000_000 - ago)\t-\t-\t-work\th1\ta\tdirect\t/work\t{"agentType":"tovan"}"#.replacing(#"\t"#, with: "\t")
      return try #require(TeamReport.parse(Data("now\t1800000000\nroot\t/work\n\(record)\nend\n".utf8), receivedAt: now))
    }
    var details = WorkDetails()
    let part: WorkPart = ("a", [Data(Self.edit("one.md").utf8)])
    #expect(details.add([part], look: 2, to: try report(100)).center.records[0].action == "Edit one.md")
    // It lies still, so that is the last thing however long nobody looks.
    #expect(details.add([], look: 9, to: try report(100)).center.records[0].action == "Edit one.md")
    #expect(try (3...6).map { details.add([], look: $0, to: try report(90 - $0)).center.records[0].action } == ["Edit one.md", "Edit one.md", nil, nil])
  }

  @Test func aRemarkOnTheWayIsNotTheResult() async throws {
    let remark = Self.row(#"{"type":"text","text":"Now the chart"}"#)
    try addWork("a", [remark], secondsAgo: 60)
    try addWork("b", [remark], secondsAgo: 50)
    _ = try await look()
    #expect(try await look().values.allSatisfy { $0.result == nil })
    // The first one has moved on before it ended. The second one ended with these words, and only the mark came later.
    try addWork("a", meta: Self.finished, [remark, Self.handBack("Ready")], secondsAgo: 30)
    try write(Self.finished, to: session.appending(path: "agent-b.meta.json"))
    let next = try await look()
    #expect(next["a"]?.result == nil && next["b"]?.result == .text("Now the chart"))
    #expect(try await look()["a"]?.result == .text("Ready"))
    #expect(asked == [[], ["b", "a"], [], ["a"]])
  }

  /// The owner stopped it, and then the head sent it on.
  @Test func whatWasSaidBeforeAStopIsNotTheResult() async throws {
    let remark = Self.row(#"{"type":"text","text":"Now the chart"}"#)
    try addWork("a", [remark], secondsAgo: 60)
    _ = try await look()
    _ = try await look()
    try write(#"{"agentType":"tovan","stoppedByUser":true}"#, to: session.appending(path: "agent-a.meta.json"))
    #expect(try await look()["a"]?.end == .stopped)
    try addWork("a", meta: Self.finished, [remark, Self.handBack("Ready")], secondsAgo: 30)
    #expect(try await look()["a"]?.result == nil)
    #expect(try await look()["a"]?.result == .text("Ready"))
  }

  /// Claude told it twice that a command had ended, and it had something to do and to say about that.
  @Test func repliesDoNotPushTheResultAway() async throws {
    let replies = [Self.thinking, Self.edit("typo.md"), Self.row(#"{"type":"text","text":"Fixed the typo."}"#)]
    let long = String(repeating: "x", count: 210_000)
    try addWork("a", meta: Self.finished, [Self.handBack("Old"), Self.handBack("The report")] + replies + replies)
    try addWork("b", meta: #"{"agentType":"suri","finished":true}"#, [replies[2], Self.handBack(long)])
    _ = try await look()
    let next = try await look()
    #expect(next["a"]?.result == .text("The report") && next["b"]?.end == .finished && next["b"]?.result == nil)
    #expect(await !poller.isBehind)
  }

  /// Once for what was said, and once for what is only marked in a journal.
  @Test func theResultOfAWorkflowIsFound() async throws {
    try addWork("w", [
      Self.call("StructuredOutput", #"{"pass":true}"#), Self.thinking,
      Self.call("StructuredOutput", #"{"pass":false,"notes":["x"],"summary":"Two gaps"}"#),
    ], below: "workflows/wf_1")
    try write(#"{"type":"result","agentId":"w"}"# + "\n", to: session.appending(path: "workflows/wf_1/journal.jsonl"))
    #expect(try await look()["w"]?.end == .finished)
    let fields: [WorkResult.Field] = [
      .init(name: "summary", value: .text("Two gaps")), .init(name: "pass", value: .flag(false)), .init(name: "notes", value: .count(1)),
    ]
    #expect(try await look()["w"]?.result == .fields(fields))
  }

  /// Both are marked there, but nobody wrote into the journal for two days and one of them has moved since.
  @Test func anOldJournalTellsAboutOldWork() async throws {
    let below = "workflows/wf_1", journal = session.appending(path: "workflows/wf_1/journal.jsonl")
    try addWork("over", [], secondsAgo: 180_000, below: below)
    try addWork("failed", [], secondsAgo: 180_001, below: below)
    try addWork("on", [], below: below)
    let marks = [#"{"type":"result","agentId":"over"}"#, #"{"type":"result","agentId":"on"}"#, #"{"type":"failed","agentId":"failed"}"#]
    try write(marks.joined(separator: "\n") + "\n", to: journal)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -180_000)], ofItemAtPath: journal.path)
    let ends = try await look().mapValues(\.end)
    #expect(ends == ["over": .finished, "failed": .failed, "on": nil])
  }

  /// Files of days ago for `count` pieces of work.
  private func addOldWork(_ count: Int, by type: String = "suri") throws {
    let long = Data(#"{"agentType":"\#(type)","finished":true,"description":"\#(String(repeating: "x", count: 1400))"}"#.utf8)
    for id in 0..<count {
      let file = session.appending(path: "agent-old\(id).meta.json").path, moved = Date(timeIntervalSinceNow: -100_000 - Double(id))
      #expect(FileManager.default.createFile(atPath: file, contents: long, attributes: [.modificationDate: moved]))
    }
  }

  /// More than one look may bring. What is older gives way, and the page can say so.
  @Test func aWeekFullOfWorkDoesNotCostToday() async throws {
    for id in 0..<20 { try addWork("new\(id)", []) }
    try addOldWork(400)
    let whole = try #require(await poller.look(teamsIn: "~/work")?.teams)
    #expect(whole.folders[0].older.count == 400 && whole.isWholeWeek)
    try addOldWork(1500)
    let report = try #require(await HostPoller(host: "harbor", ssh: sandbox.paths.ssh, patience: 20).look(teamsIn: "~/work")?.teams)
    #expect(report.folders[0].records.count == 20 && (500..<1000).contains(report.folders[0].older.count))
    #expect(report.folders[0].older.first?.id == "old0" && !report.isWholeWeek)
  }

  /// It is nearly all there is to send. What was read once stays on show until it is read again.
  @Test func theWeekIsReadOnce() async throws {
    try addWork("on", [])
    try addOldWork(3)
    for _ in 0..<3 {
      let work = try await look()
      #expect(Set(work.keys) == ["on", "old0", "old1", "old2"] && work["old2"]?.end == .finished)
    }
    let scripts = try String(contentsOf: home.appending(path: "scripts"), encoding: .utf8).components(separatedBy: "echo agent-huddle-reply\n")
    #expect(scripts.dropFirst().map { $0.contains("(week </dev/null)") } == [true, false, false])
  }

  /// The disk there is slow. What came before the week counts, and then the week is left alone for a while.
  @Test func aWeekThatTakesTooLongCostsNothingElse() async throws {
    try addWork("a", [Self.edit("a.md")])
    try addOldWork(1)
    let find = try #require(["/usr/bin/find", "/bin/find"].first(where: FileManager.default.isExecutableFile))
    try addProgram("find", #"case "$*" in *-mmin*+*) sleep 12;; esac; exec \#(find) "$@""#)
    let poller = HostPoller(host: "harbor", ssh: sandbox.paths.ssh, patience: 4)
    let clock = ContinuousClock(), start = clock.now
    let late = try #require(await poller.look(teamsIn: "~/work"))
    #expect(clock.now - start > .seconds(3.9))
    #expect(late.agents.map(\.id.raw) == ["h1"] && late.teams?.folders[0].records.count == 1 && late.teams?.isWholeWeek == false)
    let next = try #require(await poller.look(teamsIn: "~/work")?.teams)
    #expect(next.folders[0].records.map(\.action) == ["Edit a.md"] && next.folders[0].older.isEmpty && !next.isWholeWeek)
    #expect(clock.now - start < .seconds(7) && asked == [[], ["a"]])
  }

  /// Something may have turned a day old since the last time.
  @Test func aWeekThatCouldNotBeReadAgainIsNoLongerWhole() async throws {
    try addWork("a", [])
    try addOldWork(2)
    let poller = HostPoller(host: "harbor", ssh: sandbox.paths.ssh, patience: 20, weekLasts: 0)
    #expect(await poller.look(teamsIn: "~/work")?.teams?.isWholeWeek == true)
    let broken = home.appending(path: "bin/head")
    try addProgram("head", #"/usr/bin/head "$@" | sed 's/^end$/oops/; /^now/,$ { s/^oops$/end/; }'"#)
    let teams = try #require(await poller.look(teamsIn: "~/work")?.teams)
    #expect(teams.folders[0].older.count == 2 && !teams.isWholeWeek)
    try FileManager.default.removeItem(at: broken)
    #expect(await poller.look(teamsIn: "~/work")?.teams?.isWholeWeek == false)
  }

  @Test func eachPauseIsLongerThanTheOneBefore() {
    let start = ContinuousClock.now
    var pause = Pause()
    #expect(pause.isOver)
    let ends = (0..<8).map { _ in
      pause.begin(at: start)
      return (pause.end - start) / .seconds(60)
    }
    #expect(ends == [1, 2, 4, 8, 16, 32, 60, 60] && !pause.isOver)
  }

  /// The rows are looked for as plain text first, and there can be a lot around them.
  @Test func onlyWhatClaudeSaidLastCounts() async throws {
    let filler = String(repeating: "x", count: 150_000), nested = Self.edit("nested.md")
    let requests = ["api-request", "api-request-end", "api-request"].map { #"{"type":"\#($0)","messages":[\#(nested)]}"# }
    try addWork("request", [Self.edit("a.md")] + requests)
    try addWork("inside", [Self.edit("a.md"), #"{"type":"attachment","of":\#(nested)}"#, "not \(nested)"])
    try addWork("long", [Self.edit("a.md"), Self.call("Write", #"{"file_path":"/w/long.md","content":"\#(filler)\#(filler)"}"#)])
    try addWork("large", [Self.edit("a.md")] + Array(repeating: Self.row(#"{"text":"\#(filler)"}"#, type: "user"), count: 5))
    try addWork("larger", [Self.edit("a.md")] + Array(repeating: Self.row(#"{"text":"\#(filler)"}"#, type: "user"), count: 9))
    try addWork("many", ["a.md", "b.md", "c.md", "d.md"].map(Self.edit) + [Self.thinking])
    // The first line of what is read is the rest of a row, and here it looks like a whole one.
    func addCut(_ size: Int) throws -> Int? {
      try addWork("cut", ["y" + Self.edit("cut.md"), Self.row(#"{"text":"\#(String(repeating: "x", count: size))"}"#, type: "user")])
      return try FileManager.default.attributesOfItem(atPath: session.appending(path: "agent-cut.jsonl").path)[.size] as? Int
    }
    let around = try #require(try addCut(0))
    #expect(try addCut((1 << 20) + 1 - around) == (1 << 20) + 1)
    var found = try await look()
    for _ in 0..<7 where await poller.isBehind { found = try await look() }
    #expect(found.mapValues(\.action) == [
      "request": "Edit a.md", "inside": "Edit a.md", "long": "Write", "large": "Edit a.md", "larger": nil, "many": "Edit d.md", "cut": nil,
    ])
  }

  @Test func whereNothingIsFoundNobodyLooksAgain() async throws {
    try addWork("a", [Self.thinking])
    // After /clear there is only this file until the next row.
    try write(#"{"agentType":"suri"}"#, to: session.appending(path: "agent-b.meta.json"))
    for _ in 0..<4 { #expect(try await look().values.allSatisfy { $0.action == nil && $0.result == nil }) }
    #expect(asked.map { Set($0) } == [[], ["a", "b"], [], []])
    #expect(await !poller.isBehind)
  }

  /// Of what is over only the last thing of every member. No page tells what came of the work of a helper, and what broke
  /// off days ago is not worth a look.
  @Test func whatIsReadIsWhatThePageShows() async throws {
    let day = 86400.0
    try addWork("new", meta: Self.finished, [], secondsAgo: 10)
    try addWork("old", meta: Self.finished, [], secondsAgo: 20)
    try addWork("suri", meta: #"{"agentType":"suri","finished":true}"#, [], secondsAgo: 3 * day)
    try addWork("helper", meta: #"{"agentType":"Explore","finished":true}"#, [], secondsAgo: 40)
    try addWork("stopped", meta: #"{"agentType":"tovan","stoppedByUser":true}"#, [], secondsAgo: 50)
    try addWork("lost", [], secondsAgo: 2 * day)
    try addWork("on", [], secondsAgo: 60)
    #expect(try await look().count == 7)
    _ = try await look()
    #expect(asked[1] == ["new", "on", "suri"])
  }

  /// Three rows of 150 KB for each, and one look brings a megabyte.
  @Test func whatDoesNotFitIsAskedForAgain() async throws {
    let long = String(repeating: "x", count: 150_000)
    for id in 0..<6 {
      try addWork("a\(id)", ["x", "y", "\(id)"].map { Self.call("Read", #"{"pad":"\#(long)","file_path":"/w/\#($0).md"}"#) })
    }
    #expect(try await look().count == 6)
    var known: [Int] = []
    for _ in 0..<4 {
      let work = try await look()
      #expect(work.count == 6)
      known.append(work.values.count { $0.action != nil })
      for (id, record) in work where record.action != nil { #expect(record.action == "Read \(id.dropFirst()).md") }
    }
    #expect(known[0] > 0 && known[0] < 6 && known.last == 6, "\(known)")
    // One is asked for again only when all others had their turn.
    #expect(asked[2].count < 6 && Set(asked[1]).isSuperset(of: asked[2]))
  }

  /// The disk there is slow. What came before the details counts, and then they are left alone for a while.
  @Test func detailsThatTakeTooLongCostNothingElse() async throws {
    try addWork("a", [Self.edit("a.md")])
    try addProgram("wc", "sleep 12")
    let poller = HostPoller(host: "harbor", ssh: sandbox.paths.ssh, patience: 5)
    #expect(await poller.look(teamsIn: "~/work")?.teams?.folders[0].records.count == 1)
    #expect(await poller.isBehind)
    let clock = ContinuousClock(), start = clock.now
    let late = try #require(await poller.look(teamsIn: "~/work"))
    #expect(clock.now - start > .seconds(4.9))
    #expect(late.agents.map(\.id.raw) == ["h1"] && late.teams?.folders[0].records.map(\.action) == [nil])
    #expect(await !poller.isBehind)
    #expect(await poller.look(teamsIn: "~/work")?.teams?.folders[0].records.count == 1)
    #expect(asked == [[], ["a"], []])
  }

  /// It was seen going on after its end, so what was read before does not belong to the new one.
  @Test func anOldResultIsNotToldAsTheNewOne() throws {
    func report(_ ago: Int, _ end: String = "") throws -> TeamReport {
      let record = "record\t\(1_800_000_000 - ago)\t-\t-\t-work\th1\ta\tdirect\t/work\t{\"agentType\":\"tovan\"\(end)}"
      return try #require(TeamReport.parse(
        Data("now\t1800000000\nroot\t/work\n\(record)\nend\n".utf8), receivedAt: Date(timeIntervalSince1970: 1_800_000_000)))
    }
    let finished = #","finished":true"#
    for between in ["", #","stoppedByUser":true"#] {
      var details = WorkDetails()
      func result(_ look: Int, _ report: TeamReport, _ parts: [WorkPart] = []) -> WorkResult? {
        details.add(parts, look: look, to: report).center.records[0].result
      }
      #expect(try result(2, report(100, finished), [("a", [Data(Self.handBack("First").utf8)])]) == .text("First"))
      // Its reply to something that came late.
      #expect(try result(3, report(90, finished)) == .text("First"))
      #expect(try result(4, report(80, between)) == nil)
      #expect(try result(5, report(70, finished)) == nil)
      #expect(try result(6, report(70, finished), [("a", [Data(Self.handBack("Second").utf8)])]) == .text("Second"))
    }
  }

  /// A quote or a space means something to xargs. A program that syncs can put a name with both beside the right one.
  @Test func anOddNameHidesNobody() async throws {
    try addWork("a", [Self.edit("a.md")])
    let odd = ["it's", "a\"b", "a\\b", "a (Mira's conflicted copy)"]
    for id in odd { try addWork(id, [], secondsAgo: 90_000) }
    for id in odd { try addWork(id + "2", []) }
    let found = try await look()
    #expect(found["a"]?.end == nil && Set(found.keys).isSuperset(of: ["a", "it's", "a\"b", "a\\b", "it's2", "a\"b2", "a\\b2"]), "\(found.keys)")
  }

  /// Another computer can name its files as it likes.
  @Test func anOddNameNeverReachesTheScript() async throws {
    for id in ["$(touch${IFS}hit)", "a;touch${IFS}hit", "`touch${IFS}hit`", "a*", "ก", String(repeating: "a", count: 200) + ".b"] {
      try addWork(id, [Self.edit("a.md")])
    }
    try addWork("plain_1-x", [Self.edit("a.md")])
    let other = session.deletingLastPathComponent().deletingLastPathComponent().appending(path: "h$(touch${IFS}hit)/subagents")
    try write(#"{"agentType":"suri"}"#, to: other.appending(path: "agent-c.meta.json"))
    try write("{}\n", to: other.appending(path: "agent-c.jsonl"))
    #expect(try await look().count == 8)
    #expect(try await look().values.count { $0.action != nil } == 1)
    #expect(asked == [[], ["plain_1-x"]])
    let scripts = try String(contentsOf: home.appending(path: "scripts"), encoding: .utf8)
    #expect(!scripts.contains("hit") && !scripts.contains("ก"))
    let files = try #require(FileManager.default.enumerator(atPath: home.path)).compactMap { $0 as? String }
    #expect(!files.contains { ($0 as NSString).lastPathComponent == "hit" })
  }

  /// They write something between any two looks, and the result is older than all of that.
  @Test func workThatMovesAllTheTimeDoesNotKeepAResultFromItsTurn() async throws {
    try addWork("over", meta: #"{"agentType":"suri","finished":true}"#, [Self.handBack("Found it")], secondsAgo: 5000)
    var result: WorkResult?
    for number in 0..<40 where result == nil {
      for id in 0..<30 { try addWork("on\(id)", [Self.edit("\(number).md")], secondsAgo: 100 - Double(number)) }
      result = try await look()["over"]?.result
    }
    #expect(result == .text("Found it"))
    let before = asked.joined().prefix { $0 != "over" }
    #expect(before.count == 30 && Set(before).count == 30 && asked.allSatisfy { $0.count <= 12 })
  }

  /// Over a slow line each look asks for half as much as the one before, and for more again when it gets better. The first
  /// one was slow for reasons of its own.
  @Test func aSlowComputerIsAskedForLess() async throws {
    let poller = HostPoller(host: "harbor", ssh: sandbox.paths.ssh, patience: 4)
    for (number, pause) in [2.2, 2.2, 2.2, 1.2, 1.2, 0, 0].enumerated() {
      try addProgram("claude", #"sleep \#(pause); cat "$HOME/agents.json""#)
      for id in 0..<20 { try addWork("a\(id)", [Self.edit("a.md")], secondsAgo: 100 - Double(number)) }
      #expect(await poller.look(teamsIn: "~/work") != nil)
    }
    #expect(asked.map(\.count) == [0, 12, 6, 3, 4, 5, 10])
  }

  /// The script is written into a pipe before anybody reads it, and more than 64 KB would wait there for ever.
  @Test func theLongestScriptFitsIntoThePipe() throws {
    let name = String(repeating: "n", count: 255)
    let lines = (0..<20).map {
      "record\t1800000000\t-\t-\t-work-\(name.dropFirst(6))\t\(name)\t\(name.dropLast(2))\($0 + 10)\tdirect\t/work\t" + #"{"agentType":"tovan"}"#
    }
    let text = (["now\t1800000000", "root\t/work"] + lines + ["end", ""]).joined(separator: "\n")
    var details = WorkDetails()
    _ = details.add([], look: 1, to: try #require(TeamReport.parse(Data(text.utf8), receivedAt: Date(timeIntervalSince1970: 1_800_000_000))))
    #expect(details.missing.count == 20)
    let script = hostScript(teamsIn: "/" + String(repeating: "r", count: 1000), Array(details.missing.prefix(12)), week: true)
    #expect(script.utf8.count < 32768 && script.contains("\(name) \(name.dropLast(2))"), "\(script.utf8.count)")
    #expect(!hostScript(teamsIn: "~/work", [], week: false).contains("work ./"))
  }

  /// What does not fit into the pipe would hold up the look before ssh has even started, and then nothing ends it.
  @Test(.timeLimit(.minutes(1))) func workOfAWholeDayIsNotTooMuch() async throws {
    for id in 100..<400 { try addWork("\(id)" + String(repeating: "x", count: 200), [Self.edit("a.md")]) }
    let work = try #require(await sandbox.broker().teams()).room.teams[0].members[1].work
    #expect(work.count { $0.action != nil } > 50 && sandbox.sshCalls.count == 2)
  }

  /// Some computers turn away whoever opens six connections within half a minute.
  @Test func thereIsOnlyOneQuickLookHoweverMuchIsMissing() async throws {
    for id in 0..<40 { try addWork("a\(id)", [Self.edit("a.md")]) }
    let broker = sandbox.broker(poll: 30)
    try await broker.start()
    let room = try await broker.first { $0.controlRoom?.teams.first?.members[1].work.contains { $0.action != nil } == true }.controlRoom
    #expect(room?.teams[0].members[1].work.count == 40)
    try await Task.sleep(for: .seconds(2.5))
    #expect(sandbox.sshCalls.count == 2)
    await broker.stop()
  }

  @Test func theTeamsAreReadWithWhatCameOfTheirWork() async throws {
    try addWork("a", meta: Self.finished, [Self.handBack("Ready")], secondsAgo: 7200)
    let found = try #require(await sandbox.broker().teams()).room.teams[0].members[1]
    #expect(found.id == "tovan" && found.state == .idle && found.work.map(\.result) == [.text("Ready")])
    #expect(sandbox.sshCalls.count == 2)
    for id in 0..<40 { try addWork("a\(id)", [Self.edit("a.md")]) }
    #expect(try #require(await sandbox.broker().teams()).room.teams[0].members[1].work.count { $0.action != nil } == 40)
    #expect(sandbox.sshCalls.count == 4)
    _ = await sandbox.broker().teams(withResults: false)
    #expect(sandbox.sshCalls.count == 5)
  }

  /// It prints no teams, so nothing is read about them.
  @Test func theListOfTheSessionsLeavesTheTeamsAlone() async throws {
    try addWork("a", meta: Self.finished, [Self.handBack("Ready")])
    try write(#"[{"sessionId":"h1","status":"idle","cwd":"\#(base)"}]"#, to: home.appending(path: "agents.json"))
    try write(#"{"hosts":["harbor"],"controlRoom":{"host":"harbor","root":"~/work"}}"#, to: sandbox.paths.config)
    #expect(await sandbox.broker().list().map(\.id.raw) == ["h1"])
    #expect(sandbox.sshCalls.count == 1 && asked == [[]])
    #expect(try !String(contentsOf: home.appending(path: "scripts"), encoding: .utf8).contains("teams()"))
  }

  /// The second look only adds to the first one.
  @Test func whatTheFirstLookFoundOutlivesTheSecond() async throws {
    try addWork("a", [Self.edit("a.md")])
    try addProgram("claude", #"[ -e "$HOME/once" ] && exit 1; touch "$HOME/once"; cat "$HOME/agents.json""#)
    let room = try #require(await sandbox.broker().teams()).room
    #expect(room.trouble == nil && room.teams[0].members[1].work.map(\.id) == ["a"] && sandbox.sshCalls.count == 2)
  }
}
