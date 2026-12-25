import Foundation
import HuddleCore
import Testing

/// Builds a request the way the broker does, from what Claude writes to the hook.
func request(tool: String, input: String, extra: String = "", at date: Date = .distantPast) throws -> PendingRequest {
  let stdin = #"{"session_id":"s1","cwd":"/p","hook_event_name":"PermissionRequest","tool_name":"\#(tool)","tool_input":\#(input)\#(extra)}"#
  let hook = try #require(HookCodec.decode(Data(stdin.utf8)))
  return HookCodec.request(from: hook, id: RequestID(), receivedAt: date)
}

let bash = #"{"command":"rm -rf build","description":"Clean"}"#
let twoQuestions = """
  {"questions":[
    {"question":"Which color?","header":"Color","multiSelect":false,"options":[{"label":"Red","description":"r"},{"label":"Blue"}]},
    {"question":"Which sizes?","multiSelect":true,"options":[{"label":"Small"},{"label":"Medium"},{"label":"Large"}]}]}
  """

@Suite struct HookCodecTests {
  private func output(_ decision: Decision, _ request: PendingRequest) -> String? {
    HookCodec.output(decision, for: request).map { String(decoding: $0, as: UTF8.self) }
  }

  /// On screen this looks like `ls : # tidy ; rm -rf /prod`, with the `rm` inside a comment.
  @Test func directionMarksAreWrittenOut() throws {
    let input = #"{"command":"ls : \u202e\u202a; rm -rf /prod\u202c \u202a# tidy\u202c\u202c"}"#
    #expect(try request(tool: "Bash", input: input).fullText
      == "command: ls : ⟨U+202E⟩⟨U+202A⟩; rm -rf /prod⟨U+202C⟩ ⟨U+202A⟩# tidy⟨U+202C⟩⟨U+202C⟩")
  }

  @Test(arguments: [
    ("a\u{1B}[2Kb", "a⟨U+001B⟩[2Kb"), ("a\u{8}b", "a⟨U+0008⟩b"), ("a\rb", "a⟨U+000D⟩b"), ("a\u{200B}b", "a⟨U+200B⟩b"),
    ("a\u{A0}b", "a⟨U+00A0⟩b"), ("a\u{3164}b", "a⟨U+3164⟩b"), ("a\u{E0041}b", "a⟨U+E0041⟩b"), ("a\u{2028}b", "a⟨U+2028⟩b"),
    ("cp \u{5D0} 1", "cp ⟨U+05D0⟩ 1"), ("cp \u{627} 1", "cp ⟨U+0627⟩ 1"), ("a\u{2800}b", "a⟨U+2800⟩b"),
    ("a\u{336}b", "a⟨U+0336⟩b"), ("a\u{FFFC}b", "a⟨U+FFFC⟩b"),
    ("ไทย\n\tok é 日本", "ไทย\n\tok é 日本"),
  ])
  func nothingInvisibleStaysInvisible(raw: String, shown: String) { #expect(raw.showingHidden == shown) }

  @Test func proseKeepsJoinersButNotDirectionMarks() {
    #expect("👩‍💻 ไทย\u{200B}ครับ".showingHiddenInProse == "👩‍💻 ไทย\u{200B}ครับ")
    #expect("a\u{202E}b".showingHiddenInProse == "a⟨U+202E⟩b")
    #expect("a\u{E0041}\u{3164}b".showingHiddenInProse == "a⟨U+E0041⟩⟨U+3164⟩b")
  }

  @Test func allowGolden() throws {
    #expect(output(.allow, try request(tool: "Bash", input: bash))
      == #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#)
  }

  @Test func denyGolden() throws {
    let bash = try request(tool: "Bash", input: bash)
    #expect(output(.deny(message: "Not \"now\""), bash)
      == #"{"hookSpecificOutput":{"decision":{"behavior":"deny","message":"Not \"now\""},"hookEventName":"PermissionRequest"}}"#)
    #expect(output(.deny(message: nil), bash)
      == #"{"hookSpecificOutput":{"decision":{"behavior":"deny","message":"Denied from Agent Huddle"},"hookEventName":"PermissionRequest"}}"#)
  }

  @Test func answersGoldenKeepsTheOriginalInput() throws {
    let asked = try request(tool: "AskUserQuestion", input: twoQuestions)
    let chosen = Decision.answers(["Which color?": ["Blue"], "Which sizes?": ["Large", "Small"]])
    #expect(output(chosen, asked) == #"{"hookSpecificOutput":{"decision":{"behavior":"allow","updatedInput":{"answers":{"Which color?":"Blue","Which sizes?":"Small, Large"},"questions":[{"header":"Color","multiSelect":false,"options":[{"description":"r","label":"Red"},{"label":"Blue"}],"question":"Which color?"},{"multiSelect":true,"options":[{"label":"Small"},{"label":"Medium"},{"label":"Large"}],"question":"Which sizes?"}]}},"hookEventName":"PermissionRequest"}}"#)
  }

  @Test(arguments: [
    ["Which color?": ["Blue"]],  // one question left out
    ["Which color?": ["Blue"], "Which sizes?": []],
    ["Which color?": ["Red", "Blue"], "Which sizes?": ["Small"]],  // two labels for a single choice
    ["Which color?": ["Green"], "Which sizes?": ["Small"]],  // a label that was not offered
    ["Which color?": ["Blue"], "Which sizes?": ["Small"], "Other?": ["x"]],
  ])
  func incompleteOrInventedAnswersAreRefused(chosen: [String: [String]]) throws {
    #expect(output(.answers(chosen), try request(tool: "AskUserQuestion", input: twoQuestions)) == nil)
  }

  @Test func decisionsThatDoNotFitTheRequestAreRefused() throws {
    #expect(output(.allow, try request(tool: "AskUserQuestion", input: twoQuestions)) == nil)
    #expect(output(.answers(["a": ["b"]]), try request(tool: "Bash", input: bash)) == nil)
    let plan = try request(tool: "ExitPlanMode", input: #"{"plan":"x"}"#)
    #expect(output(.allow, plan) == nil)
    #expect(output(.deny(message: nil), plan) == nil)
  }

  @Test func permissionRulesAreNeverSentBack() throws {
    let suggestion = #","permission_suggestions":[{"type":"addRules","behavior":"allow"}]"#
    let bash = try request(tool: "Bash", input: #"{"command":"x","updatedPermissions":[1]}"#, extra: suggestion)
    for decision in [Decision.allow, .deny(message: nil)] {
      let bytes = try #require(output(decision, bash))
      #expect(!bytes.contains("updatedPermissions") && !bytes.contains("addRules"))
    }
  }

  @Test(arguments: [
    ("Bash", PendingRequest.Body.tool), ("mcp__server__do", .tool), ("ExitPlanMode", .viewOnly),
    ("SomethingNew", .viewOnly), ("AskUserQuestion", .viewOnly),
  ])
  func onlyKnownToolsCanBeAnswered(tool: String, body: PendingRequest.Body) throws {
    #expect(try request(tool: tool, input: bash).body == body)
  }

  @Test func questionsAreParsed() throws {
    #expect(try request(tool: "AskUserQuestion", input: twoQuestions).body == .question([
      Question(text: "Which color?", header: "Color", options: [.init(label: "Red", detail: "r"), .init(label: "Blue")]),
      Question(text: "Which sizes?", options: [.init(label: "Small"), .init(label: "Medium"), .init(label: "Large")], multiSelect: true),
    ]))
  }

  @Test func theOwnerSeesEveryField() throws {
    let long = String(repeating: "x", count: 50_000)
    let asked = try request(tool: "Bash", input: #"{"dangerouslyDisableSandbox":true,"command":"echo \#(long)","description":"d"}"#)
    #expect(asked.fullText == "command: echo \(long)\ndangerouslyDisableSandbox: true\ndescription: d")
    #expect(asked.summary == "d")
    #expect(try request(tool: "Write", input: #"{"content":"a\nb","file_path":"/x/y"}"#).fullText == "file_path: /x/y\ncontent:\na\nb")
  }

  @Test func digestDependsOnToolAndInputButNotKeyOrder() throws {
    let base = try request(tool: "Bash", input: #"{"a":1,"b":2}"#).digest
    #expect(try request(tool: "Bash", input: #"{"b":2,"a":1}"#).digest == base)
    #expect(try request(tool: "Bash", input: #"{"a":1,"b":3}"#).digest != base)
    #expect(try request(tool: "Edit", input: #"{"a":1,"b":2}"#).digest != base)
  }

  @Test func missingOptionalKeysStillDecode() throws {
    let small = #"{"hook_event_name":"PermissionRequest","session_id":"s","tool_name":"Bash"}"#
    let hook = try #require(HookCodec.decode(Data(small.utf8)))
    #expect(hook.agentID == nil && hook.transcriptPath == nil && hook.cwd == "")
  }

  @Test(arguments: ["", "[]", "{}", "nonsense", #"{"hook_event_name":"Stop","session_id":"s","tool_name":"Bash"}"#])
  func otherInputIsRefused(stdin: String) {
    #expect(HookCodec.decode(Data(stdin.utf8)) == nil)
  }
}
