import Foundation
import Testing

@testable import HuddleCore

/// What is read out of the last rows of a piece of work.
@Suite struct WorkDetailTests {
  private func row(_ blocks: String..., type: String = "assistant") -> Data {
    Data(#"{"type":"\#(type)","message":{"role":"assistant","content":[\#(blocks.joined(separator: ","))]}}"#.utf8)
  }
  private func use(_ name: String, _ input: String) -> String { #"{"type":"tool_use","id":"t","name":"\#(name)","input":\#(input)}"# }
  private func text(_ text: String) -> String { #"{"type":"text","text":"\#(text)"}"# }
  private let thinking = #"{"type":"thinking","thinking":"Hm"}"#
  private func fields(_ input: String) -> [WorkResult.Field] {
    if case .fields(let fields) = WorkDetail(rows: [row(use("StructuredOutput", input))]).result { fields } else { [] }
  }

  @Test func itsResultIsWhatItHandedOver() {
    let detail = WorkDetail(rows: [
      row(use("Edit", #"{"file_path":"/w/Chart.swift"}"#)), row(thinking), row(use("SubagentHandback", ##"{"message":"# Done\n\nAll *three*"}"##)),
    ])
    #expect(detail.action == "Edit Chart.swift" && detail.result == .text("# Done\n\nAll *three*"))
  }

  /// The first answer was refused.
  @Test func ofTwoAnswersTheLastOneCounts() {
    let rows = [row(use("StructuredOutput", #"{"pass":true}"#)), row(thinking), row(use("StructuredOutput", #"{"pass":false}"#))]
    #expect(WorkDetail(rows: rows).result == .fields([.init(name: "pass", value: .flag(false))]))
  }

  /// Everything can lie in one object, and then its parts are all there is to tell. What came before is not the answer.
  @Test func anAnswerThatHoldsOnlyObjectsIsStillTheAnswer() {
    let before = [row(text("Now the last file")), row(use("StructuredOutput", #"{"pass":true}"#))]
    func result(_ input: String) -> WorkResult? { WorkDetail(rows: before + [row(use("StructuredOutput", input))]).result }
    #expect(result(#"{"verdict":{"pass":false,"why":"Two gaps","deep":{"x":1}}}"#) == .fields([
      .init(name: "verdict.why", value: .text("Two gaps")), .init(name: "verdict.pass", value: .flag(false)),
    ]))
    #expect(result("{}") == nil && result(#"{"verdict":{}}"#) == nil && result(#"{"a":{"b":{"c":1}}}"#) == nil)
    #expect(WorkDetail(rows: before + [row(use("SubagentHandback", #"{"message":" "}"#))]).result == nil)
  }

  /// Older versions of Claude end with a text, and a block can come in a row of its own or with others.
  @Test func withoutAHandBackTheLastTextIsTheResult() {
    #expect(WorkDetail(rows: [row(text("First")), row(text("Last"), thinking)]).result == .text("Last"))
    #expect(WorkDetail(rows: [row(text("Last")), row(text(" \\n")), row(use("Bash", "{}"))]).result == .text("Last"))
  }

  /// Claude told it that a command had ended, and it had nothing to add.
  @Test func aReplyAfterTheHandBackIsNotTheResult() {
    let rows = [row(use("SubagentHandback", #"{"message":"The report"}"#)), row(thinking), row(text("Noted."))]
    #expect(WorkDetail(rows: rows).result == .text("The report"))
  }

  @Test func whatItDoesNowIsItsLastCall() {
    let rows = [row(use("Read", #"{"file_path":"/w/a.md"}"#)), row(use("Bash", #"{"command":"make","description":"Build it"}"#)), row(thinking)]
    #expect(WorkDetail(rows: rows) == WorkDetail(rows: Array(rows.dropFirst())) && WorkDetail(rows: rows).action == "Build it")
    #expect(WorkDetail(rows: [row(use("mcp__harbor__tide", #"{"query":"high\u202E"}"#))]).action == "tide high⟨U+202E⟩")
    #expect(WorkDetail(rows: [row(use("Bash", #"{"description":"\#(String(repeating: "x", count: 900))"}"#))]).action?.count == 300)
  }

  @Test func onlyRowsOfClaudeThatMakeSenseCount() {
    let odd = [
      row(use("Bash", "{}"), type: "attachment"), Data(#"{"type":"assistant","message":"x"}"#.utf8), Data(#"{"type":"assistant","mess"#.utf8),
      Data("[]".utf8), Data(), row(use("SubagentHandback", #"{"message":3}"#)), row(use("StructuredOutput", "[1]")), row(#"{"type":"text"}"#),
    ]
    #expect(WorkDetail(rows: odd) == WorkDetail(rows: []) && WorkDetail(rows: odd).action == nil && WorkDetail(rows: odd).result == nil)
  }

  @Test func fieldsWithTheMostToReadComeFirst() {
    let found = fields(#"""
      {"b":2,"a":1.5,"zero":0,"one":1,"pass":true,"agree":false,"must_fix":["x","y"],"left":[],"note":"short","summary":"a longer text",
       "aside":"short","inside":{"x":1},"none":null,"blank":" ","endless":-1e999}
      """#)
    #expect(found == [
      .init(name: "summary", value: .text("a longer text")), .init(name: "aside", value: .text("short")), .init(name: "note", value: .text("short")),
      .init(name: "agree", value: .flag(false)), .init(name: "pass", value: .flag(true)),
      .init(name: "a", value: .number(1.5)), .init(name: "b", value: .number(2)), .init(name: "one", value: .number(1)),
      .init(name: "zero", value: .number(0)),
      .init(name: "left", value: .count(0)), .init(name: "must_fix", value: .count(2)),
    ])
    #expect(fields("{}").isEmpty && WorkDetail(rows: [row(use("StructuredOutput", #"{"x":{}}"#))]).result == nil)
  }

  @Test func aLongResultIsCut() throws {
    let long = String(repeating: "ก", count: 40000)
    let result = WorkDetail(rows: [row(use("SubagentHandback", #"{"message":"\#(long)"}"#))]).result
    #expect(result == .text(long.prefix(29999) + "…"))
    let whole = String(long.prefix(30000))
    #expect(WorkDetail(rows: [row(text(whole))]).result == .text(whole))
  }

  /// One long part does not cost the short ones their words.
  @Test func longPartsShareWhatTheShortOnesLeave() {
    let long = String(repeating: "x", count: 25000), name = String(repeating: "n", count: 900)
    let found = fields(#"{"a":"\#(long)","b":"\#(long)","\#(name)":"All of it"}"#)
    let texts = found.map { if case .text(let text) = $0.value { text } else { "" } }
    #expect(found.map(\.name) == ["a", "b", String(name.prefix(300))])
    #expect(texts.map(\.count).reduce(0, +) == 30000 && texts[0].hasSuffix("x…") && texts[1].hasSuffix("x…") && texts[2] == "All of it")
  }

  @Test func nothingInAResultStaysHidden() {
    #expect(WorkDetail(rows: [row(use("SubagentHandback", #"{"message":"a\u202Eb\u0007"}"#))]).result == .text("a⟨U+202E⟩b⟨U+0007⟩"))
    #expect(fields(#"{"\u202Ename":"\u2066x"}"#) == [.init(name: "⟨U+202E⟩name", value: .text("⟨U+2066⟩x"))])
  }
}
