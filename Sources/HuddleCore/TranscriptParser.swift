import Foundation

public struct ToolUse: Sendable, Equatable {
  public let id: String
  public let name: String
  /// Canonical JSON, so it can be compared with a hook's tool input.
  public let input: Data
}

public enum TranscriptEvent: Sendable, Equatable {
  /// The owner sent a new message.
  case prompt
  case toolUse(ToolUse)
  /// The tool began to run, so nobody is being asked about it any more. A long command starts minutes before
  /// its result is written. This row can come before the row of the tool call itself.
  case toolStarted(ToolUse, at: Date)
  case toolResult(id: String, isError: Bool, at: Date)
  case step(StepOp)
}

/// Reads one JSONL line. Unknown lines and shapes give no events.
public func parseTranscriptLine(_ line: Data) -> [TranscriptEvent] {
  // These rows repeat whole API requests and make up most of a transcript, so they are not worth parsing.
  if line.starts(with: Data(#"{"type":"api-request"#.utf8)) { return [] }
  guard let row = parseObject(line) else { return [] }
  let time = row.string("timestamp").flatMap(parseTime) ?? .distantPast

  switch row.string("type") {
  case "call-started":
    return toolUse(row, idKey: "toolUseId").map { [.toolStarted($0, at: time)] } ?? []

  case "assistant":
    return (row.object("message")?.objects("content") ?? []).flatMap { block -> [TranscriptEvent] in
      guard block.string("type") == "tool_use", let use = toolUse(block, idKey: "id") else { return [] }
      return [.toolUse(use)] + planOps(use.name, block.object("input") ?? [:]).map { .step($0) }
    }

  case "user":
    let content = row.object("message")?["content"]
    let results = (content as? [JSONObject] ?? []).filter { $0.string("type") == "tool_result" }
    if results.isEmpty {
      return row["isMeta"] as? Bool == true ? [] : [.prompt]
    }
    return results.compactMap { result in
      result.string("tool_use_id").map {
        .toolResult(id: $0, isError: result["is_error"] as? Bool ?? false, at: time)
      }
    } + taskOps(row.object("toolUseResult")).map { .step($0) }

  default:
    return []
  }
}

private func toolUse(_ object: JSONObject, idKey: String) -> ToolUse? {
  guard let id = object.string(idKey), let name = object.string("name") else { return nil }
  return ToolUse(id: id, name: name, input: canonicalJSON(object.object("input") ?? [:]) ?? Data())
}

private func parseTime(_ text: String) -> Date? {
  try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
}

private let statuses: [String: Step.Status] = [
  "pending": .pending, "in_progress": .inProgress, "completed": .completed,
]

/// Claude Desktop's update_plan, and TodoWrite in older command line sessions.
private func planOps(_ tool: String, _ input: JSONObject) -> [StepOp] {
  func steps(_ items: [JSONObject]) -> [Step] {
    items.compactMap { item in
      item.string("content").map { Step(text: $0, status: statuses[item.string("status") ?? ""] ?? .pending) }
    }
  }
  if tool == "TodoWrite" { return input["todos"] == nil ? [] : [.replace(steps(input.objects("todos")))] }
  guard tool.hasSuffix("__update_plan") else { return [] }
  // Desktop ignores the other fields when items is sent.
  if input["items"] != nil { return [.replace(steps(input.objects("items")))] }

  var ops: [StepOp] = []
  let done = input["done"] as? [Int] ?? []
  let start = input["start"] as? Int
  if !done.isEmpty || start != nil { ops.append(.mark(done: done, start: start)) }
  if input["advance"] as? Bool == true || input.string("advance") == "true" { ops.append(.advance) }
  return ops
}

/// The task tools are read from their results: only there does a new task have its id, and refused calls have none.
private func taskOps(_ result: JSONObject?) -> [StepOp] {
  guard let result else { return [] }
  // TaskGet returns a task too, but with its status.
  if let task = result.object("task"), task["status"] == nil,
    let id = task.string("id"), let text = task.string("subject")
  {
    return [.taskCreate(id: id, text: text)]
  }
  if let id = result.string("taskId"), let new = result.object("statusChange")?.string("to") {
    if let status = statuses[new] { return [.taskUpdate(id: id, status)] }
    if new == "deleted" { return [.taskDelete(id: id)] }
  }
  return []
}
