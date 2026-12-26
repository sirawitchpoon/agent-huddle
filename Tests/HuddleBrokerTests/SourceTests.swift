import Foundation
import HuddleCore
import Testing

@testable import HuddleBroker

private func toolUse(_ id: String, _ command: String = "ls") -> String {
  #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"Bash","input":{"command":"\#(command)"}}]}}"#
}

@Suite struct TranscriptTailerTests {
  let sandbox: Sandbox
  let file: URL
  let tailer: TranscriptTailer
  init() throws {
    sandbox = try Sandbox()
    file = sandbox.paths.claudeConfig.appending(path: "projects/-p/s1.jsonl")
    try createPrivateFolder(file.deletingLastPathComponent())
    tailer = TranscriptTailer(claudeConfig: sandbox.paths.claudeConfig)
  }
  private func append(_ text: String) throws {
    if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
  }
  private func lastCommand() async -> String? {
    await tailer.read([SessionID(raw: "s1")])[SessionID(raw: "s1")]?.lastCommand
  }

  @Test func newLinesAreReadAsTheyComplete() async throws {
    #expect(await lastCommand() == nil)
    try append(toolUse("a", "one") + "\n")
    #expect(await lastCommand() == "one")
    let next = toolUse("b", "two") + "\n"
    try append(String(next.prefix(40)))
    #expect(await lastCommand() == "one")
    try append(String(next.dropFirst(40)))
    #expect(await lastCommand() == "two")
  }

  @Test func onlyTheEndOfAHugeTranscriptIsRead() async throws {
    try append(toolUse("a", "early") + "\n")
    let filler = #"{"type":"system","text":"\#(String(repeating: "x", count: 1 << 20))"}"# + "\n"
    try append(String(repeating: filler, count: 9))
    #expect(await lastCommand() == nil)
    try append(toolUse("b", "late") + "\n")
    #expect(await lastCommand() == "late")
  }

  @Test func aReplacedTranscriptIsReadFromTheStart() async throws {
    try append(toolUse("a", "a long first command") + "\n" + toolUse("b") + "\n")
    #expect(await lastCommand() == "ls")
    try (toolUse("c", "new") + "\n").write(to: file, atomically: false, encoding: .utf8)
    #expect(await lastCommand() == "new")
  }

  @Test func aSessionIDCannotNameAnotherFile() async throws {
    try append(toolUse("a") + "\n")
    #expect(await tailer.read([SessionID(raw: "../-p/s1")]).isEmpty)
  }
}

@Suite struct DesktopSessionIndexTests {
  let sandbox: Sandbox
  init() throws { sandbox = try Sandbox() }

  private func write(_ name: String, _ json: String, age: TimeInterval = 0) throws {
    let file = sandbox.paths.desktopSessions.appending(path: "account/org/\(name)")
    try createPrivateFolder(file.deletingLastPathComponent())
    try json.write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.path)
  }

  @Test func findsSessionsAndFollowsChanges() async throws {
    let index = DesktopSessionIndex(folder: sandbox.paths.desktopSessions)
    let wanted: Set = [SessionID(raw: "a"), SessionID(raw: "missing")]
    #expect(await index.find(wanted).isEmpty)
    try write("local_1.json", #"{"sessionId":"local_1","cliSessionId":"a","title":"Old"}"#, age: 100)
    try write("local_2.json", "broken", age: 50)
    try write("notes.json", #"{"sessionId":"local_3","cliSessionId":"a","title":"Not a session file"}"#)
    #expect(await index.find(wanted).mapValues(\.title) == [SessionID(raw: "a"): "Old"])
    try write("local_1.json", #"{"sessionId":"local_1","cliSessionId":"a","title":"New"}"#, age: 10)
    #expect(await index.find(wanted).mapValues(\.title) == [SessionID(raw: "a"): "New"])
  }
}

@Suite struct PathsTests {
  @Test func claudeIsFoundWithTheBarePathOfAFinderApp() throws {
    let sandbox = try Sandbox()
    let bin = sandbox.folder.appending(path: ".local/bin")
    try createPrivateFolder(bin)
    let claude = bin.appending(path: "claude")
    try "#!/bin/sh\n".write(to: claude, atomically: true, encoding: .utf8)
    // Not executable yet, so it does not count.
    #expect(Paths.findClaude(path: "/usr/bin:/bin", home: sandbox.folder)?.path != claude.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
    #expect(Paths.findClaude(path: bin.path, home: URL(filePath: "/none"))?.path == claude.path)
    let found = Paths.findClaude(path: "/usr/bin:/bin", home: sandbox.folder)?.path
    #expect(found == claude.path || found == "/opt/homebrew/bin/claude")
  }
}
