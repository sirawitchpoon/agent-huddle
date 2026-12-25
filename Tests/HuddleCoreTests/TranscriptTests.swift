import Foundation
import HuddleCore
import Testing

/// Fixtures were cut from runs of the real `claude` against the fake API.
private func replay(_ fixture: String, upTo stop: String? = nil) throws -> TranscriptState {
  let url = try #require(Bundle.module.url(forResource: "Fixtures/\(fixture)", withExtension: "jsonl"))
  var state = TranscriptState()
  for line in try Data(contentsOf: url).split(separator: UInt8(ascii: "\n")) {
    if let stop, String(decoding: line, as: UTF8.self).contains(stop) { break }
    parseTranscriptLine(Data(line)).forEach { state.apply($0) }
  }
  return state
}

private func state(_ lines: String...) -> TranscriptState {
  var state = TranscriptState()
  for line in lines { parseTranscriptLine(Data(line.utf8)).forEach { state.apply($0) } }
  return state
}

private func use(_ id: String, _ name: String, _ input: String) -> String {
  #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]}}"#
}
private func result(_ id: String, at time: String, error: Bool = false) -> String {
  #"{"type":"user","timestamp":"\#(time)","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","is_error":\#(error)}]}}"#
}
private func date(_ text: String) throws -> Date {
  try Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
}

@Suite struct TranscriptTests {
  private let command = Data(#"{"command":"touch /tmp/demo/z; sleep 1","description":"scripted"}"#.utf8)

  @Test func aPendingCallIsFoundAndUnresolved() throws {
    let state = try replay("bash-allowed", upTo: "call-started")
    let call = try #require(state.call(tool: "Bash", input: command, since: .distantPast, excluding: []))
    #expect(state.outcome(of: call, since: .distantPast) == nil)
    #expect(state.lastCommand == "touch /tmp/demo/z; sleep 1")
    #expect(state.call(tool: "Bash", input: command, since: .distantPast, excluding: [call]) == nil)
    #expect(state.call(tool: "Bash", input: Data("{}".utf8), since: .distantPast, excluding: []) == nil)
    #expect(state.call(tool: "Bash", input: Data("{}".utf8), since: .distantPast, excluding: [], byNameOnly: true) == call)
  }

  @Test func anAllowedCallCountsAsRunFromItsStart() throws {
    let state = try replay("bash-allowed", upTo: "tool_result")
    let call = try #require(state.call(tool: "Bash", input: command, since: .distantPast, excluding: []))
    #expect(state.outcome(of: call, since: .distantPast) == true)
    // Started before the request arrived: this start does not answer it.
    #expect(state.outcome(of: call, since: .distantFuture) == nil)
  }

  @Test func aDeniedCallDidNotRun() throws {
    let state = try replay("bash-denied")
    let call = try #require(state.call(tool: "Bash", input: command, since: .distantPast, excluding: []))
    #expect(state.outcome(of: call, since: .distantPast) == false)
  }

  @Test func anEarlierEqualCallIsNotTheOneBeingAsked() throws {
    let lines = [use("old", "Bash", "{}"), result("old", at: "2026-01-01T00:00:00.000Z")]
    let input = Data("{}".utf8)
    let before = state(lines[0], lines[1])
    #expect(before.call(tool: "Bash", input: input, since: try date("2026-01-01T00:00:05.000Z"), excluding: []) == nil)
    let after = state(lines[0], lines[1], use("new", "Bash", "{}"))
    #expect(after.call(tool: "Bash", input: input, since: try date("2026-01-01T00:00:05.000Z"), excluding: []) == "new")
  }

  @Test func anOpenCallIsKeptHoweverManyFollow() {
    var state = state(use("open", "Bash", #"{"command":"wait"}"#))
    for index in 0..<300 {
      for line in [use("t\(index)", "Read", "{}"), result("t\(index)", at: "2026-01-01T00:00:00.000Z")] {
        parseTranscriptLine(Data(line.utf8)).forEach { state.apply($0) }
      }
    }
    let input = Data(#"{"command":"wait"}"#.utf8)
    #expect(state.call(tool: "Bash", input: input, since: .distantPast, excluding: []) == "open")
  }

  @Test func theStartRowCanComeFirst() throws {
    let state = state(
      #"{"type":"call-started","timestamp":"2026-01-01T00:00:00.000Z","toolUseId":"a","name":"Bash","input":{}}"#,
      use("a", "Bash", "{}"))
    #expect(state.outcome(of: "a", since: .distantPast) == true)
  }

  @Test func taskToolsBuildTheStepList() throws {
    let steps = try replay("tasks").steps.steps
    #expect(steps.map(\.text) == ["First task", "Second task"])
    #expect(steps.map(\.status) == [.completed, .pending])
  }

  @Test func desktopPlanUpdates() {
    let plan = #"{"items":[{"content":"One","status":"in_progress"},{"content":"Two","status":"pending"},{"content":"Three","status":"pending"}]}"#
    let tool = "mcp__ccd_turn__update_plan"
    func statuses(_ updates: String...) -> [Step.Status] {
      var state = state(use("0", tool, plan))
      for (index, update) in updates.enumerated() {
        parseTranscriptLine(Data(use("\(index + 1)", tool, update).utf8)).forEach { state.apply($0) }
      }
      return state.steps.steps.map(\.status)
    }
    #expect(statuses() == [.inProgress, .pending, .pending])
    #expect(statuses(#"{"advance":true}"#) == [.completed, .inProgress, .pending])
    #expect(statuses(#"{"advance":"true"}"#) == [.completed, .inProgress, .pending])
    #expect(statuses(#"{"done":[1,2],"start":3}"#) == [.completed, .completed, .inProgress])
    #expect(statuses(#"{"done":"x","start":[],"advance":null}"#) == [.inProgress, .pending, .pending])
  }

  @Test func todoWriteReplacesTheList() {
    let state = state(use("1", "TodoWrite", #"{"todos":[{"content":"A","status":"completed"},{"content":"B","status":"new kind"},{"x":1}]}"#))
    #expect(state.steps.steps == [Step(text: "A", status: .completed), Step(text: "B", status: .pending)])
  }

  @Test func aNewMessageClearsOnlyAFinishedPlan() {
    let prompt = #"{"type":"user","message":{"content":"next"}}"#
    func after(_ statuses: String...) -> Int {
      let todos = statuses.map { #"{"content":"x","status":"\#($0)"}"# }.joined(separator: ",")
      return state(use("1", "TodoWrite", #"{"todos":[\#(todos)]}"#), prompt).steps.steps.count
    }
    #expect(after("completed", "completed") == 0)
    #expect(after("completed", "in_progress") == 0)
    #expect(after("completed", "pending") == 2)
  }

  @Test(arguments: [
    "", "null", "[]", "{", #"{"type":"assistant"}"#, #"{"type":"assistant","message":{"content":"text"}}"#,
    #"{"type":"user","message":{"content":[{"type":"tool_result"}]}}"#, #"{"type":"call-started"}"#,
    #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":1,"name":"Bash"}]}}"#,
    #"{"type":"brand-new","message":{"content":[{"type":"tool_use","id":"a","name":"Bash"}]}}"#,
  ])
  func unknownShapesGiveNoEvents(line: String) {
    #expect(parseTranscriptLine(Data(line.utf8)).isEmpty)
  }
}
