import CryptoKit
import Foundation

/// What Claude Code writes to a PermissionRequest hook's stdin.
public struct HookInput: Sendable, Equatable {
  public let session: SessionID
  public let transcriptPath: String?
  public let cwd: String
  /// Both set when a subagent asks.
  public let agentID: String?
  public let agentType: String?
  public let toolName: String
  public let inputJSON: Data
}

public enum HookCodec {
  public static func decode(_ stdin: Data) -> HookInput? {
    guard let hook = parseObject(stdin), hook.string("hook_event_name") == "PermissionRequest",
      let session = hook.string("session_id"), let tool = hook.string("tool_name"),
      let input = canonicalJSON(hook.object("tool_input") ?? [:])
    else { return nil }
    return HookInput(
      session: SessionID(raw: session), transcriptPath: hook.string("transcript_path"),
      cwd: hook.string("cwd") ?? "", agentID: hook.string("agent_id"),
      agentType: hook.string("agent_type"), toolName: tool, inputJSON: input)
  }

  /// Laying out more than this freezes the window for a moment, and nobody reads it in a widget.
  static let longestText = 200_000

  public static func request(
    from hook: HookInput, id: RequestID, receivedAt: Date, warning: String? = nil
  ) -> PendingRequest {
    let input = parseObject(hook.inputJSON) ?? [:]
    var text = fullText(input).showingHidden
    var body = body(tool: hook.toolName, input: input)
    if text.utf8.count > longestText {
      // Text that is not shown whole must not be approved here.
      text = String(text.prefix(5000)) + "\n…"
      body = .viewOnly
    }
    return PendingRequest(
      id: id, session: hook.session, agentType: hook.agentType, toolName: hook.toolName,
      fullText: text, summary: input.string("description"), body: body,
      digest: digest(tool: hook.toolName, inputJSON: hook.inputJSON),
      inputJSON: hook.inputJSON, receivedAt: receivedAt, cwd: hook.cwd, warning: warning)
  }

  /// The exact bytes the hook prints, or nil when this request cannot take this decision.
  /// `updatedPermissions` is never part of it.
  public static func output(_ decision: Decision, for request: PendingRequest) -> Data? {
    let body: JSONObject
    switch (decision, request.body) {
    case (_, .viewOnly), (.allow, .question), (.answers, .tool):
      return nil
    case (.allow, .tool):
      body = ["behavior": "allow"]
    case (.deny(let message), _):
      body = ["behavior": "deny", "message": message ?? "Denied from Agent Huddle"]
    case (.answers(let chosen), .question(let questions)):
      guard var input = parseObject(request.inputJSON), let answers = join(chosen, questions) else { return nil }
      input["answers"] = answers
      body = ["behavior": "allow", "updatedInput": input]
    }
    return canonicalJSON(["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": body]])
  }

  /// Every question needs an answer made only of its listed labels, and one label unless it is multi-select.
  private static func join(_ chosen: [String: [String]], _ questions: [Question]) -> [String: String]? {
    guard chosen.count == questions.count else { return nil }
    var answers: [String: String] = [:]
    for question in questions {
      let picked = Set(chosen[question.text] ?? [])
      let labels = question.options.map(\.label).filter(picked.contains)
      guard !labels.isEmpty, labels.count == picked.count, question.multiSelect || labels.count == 1
      else { return nil }
      answers[question.text] = labels.joined(separator: ", ")
    }
    return answers
  }

  /// Tools for which a plain allow or deny is the whole answer. Any other built-in tool may expect
  /// something more, as ExitPlanMode does, so it is only shown.
  private static let plainTools: Set<String> = [
    "Agent", "Bash", "Edit", "Glob", "Grep", "LSP", "Monitor", "MultiEdit", "NotebookEdit", "PowerShell",
    "Read", "Skill", "Task", "WebFetch", "WebSearch", "Workflow", "Write",
  ]

  private static func body(tool: String, input: JSONObject) -> PendingRequest.Body {
    if tool == "AskUserQuestion" { return questions(input).map { .question($0) } ?? .viewOnly }
    return plainTools.contains(tool) || tool.hasPrefix("mcp__") ? .tool : .viewOnly
  }

  private static func questions(_ input: JSONObject) -> [Question]? {
    let raw = input.objects("questions")
    let parsed = raw.compactMap { item -> Question? in
      let options = item.objects("options").compactMap { option in
        option.string("label").map { Question.Option(label: $0, detail: option.string("description")) }
      }
      guard let text = item.string("question"), !options.isEmpty,
        options.count == item.objects("options").count, Set(options.map(\.label)).count == options.count
      else { return nil }
      return Question(
        text: text, header: item.string("header"), options: options,
        multiSelect: item["multiSelect"] as? Bool ?? false)
    }
    // Answers are keyed by question text, so two equal texts cannot be told apart.
    guard !parsed.isEmpty, parsed.count == raw.count, Set(parsed.map(\.text)).count == parsed.count
    else { return nil }
    return parsed
  }

  private static func digest(tool: String, inputJSON: Data) -> String {
    // The zero byte keeps "ab" + "c" apart from "a" + "bc".
    SHA256.hash(data: Data(tool.utf8) + [0] + inputJSON).map { String(format: "%02x", $0) }.joined()
  }

  /// All fields, the one that matters most first. Nothing is dropped: the owner decides on this text.
  private static func fullText(_ input: JSONObject) -> String {
    let first = ["command", "file_path", "notebook_path", "url", "query", "pattern", "skill"]
    let keys = first.filter { input[$0] != nil } + input.keys.filter { !first.contains($0) }.sorted()
    return keys.map { key in
      if let text = input[key] as? String {
        return text.contains("\n") ? "\(key):\n\(text)" : "\(key): \(text)"
      }
      let json = (try? JSONSerialization.data(
        withJSONObject: input[key]!, options: [.fragmentsAllowed, .prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
      return "\(key): \(json.map { String(decoding: $0, as: UTF8.self) } ?? "\(input[key]!)")"
    }.joined(separator: "\n")
  }
}
