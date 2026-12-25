import Foundation

/// What the widget needs from one transcript, kept up to date line by line.
public struct TranscriptState: Sendable, Equatable {
  private struct Call: Sendable, Equatable {
    let use: ToolUse
    var startedAt: Date?
    var finishedAt: Date?
    var failed = false
  }

  public private(set) var steps = StepList()
  /// The latest tool call in a few words, such as "Edit Models.swift".
  public private(set) var lastAction: String?
  public private(set) var lastCommand: String?
  private var calls: [Call] = []

  public init() {}

  /// False for a transcript whose format is not understood, or which has no tool call yet.
  public var hasToolCalls: Bool { !calls.isEmpty }

  public mutating func apply(_ event: TranscriptEvent) {
    switch event {
    case .prompt:
      // A finished plan belongs to the turn before.
      if steps.finishedWhenIdle.isFinished { steps = StepList() }
    case .toolUse(let use):
      _ = index(adding: use)
      if use.name.hasSuffix("__update_plan") || use.name.hasSuffix("__wrap_up") { return }
      let input = parseObject(use.input) ?? [:]
      lastAction = describe(use.name, input)
      if use.name == "Bash" { lastCommand = input.string("command") }
    case .toolStarted(let use, let time):
      calls[index(adding: use)].startedAt = time
    case .toolResult(let id, let isError, let time):
      guard let index = index(of: id) else { return }
      calls[index].finishedAt = time
      calls[index].failed = isError
    case .step(let op):
      steps = reduce(steps, op)
    }
  }

  /// The call a request is about: the newest one with the same tool and input that was still unresolved at `since`.
  /// With `byNameOnly`, the single unresolved call of that tool, for when Claude rewrote the input for the hook.
  public func call(
    tool: String, input: Data, since: Date, excluding taken: Set<String>, byNameOnly: Bool = false
  ) -> String? {
    let named = calls.filter { $0.use.name == tool && !taken.contains($0.use.id) }
    let unresolved = named.filter { $0.finishedAt == nil }
    if byNameOnly { return unresolved.count == 1 ? unresolved[0].use.id : nil }
    return unresolved.last { $0.use.input == input }?.use.id
      ?? named.last { $0.use.input == input && $0.finishedAt! >= since }?.use.id
  }

  /// Whether the call ran, or nil while it is still unresolved. A start before `since` says nothing about the request.
  public func outcome(of id: String, since: Date) -> Bool? {
    guard let index = index(of: id) else { return nil }
    let call = calls[index]
    if let started = call.startedAt, started >= since { return true }
    return call.finishedAt == nil ? nil : !call.failed
  }

  private func index(of id: String) -> Int? { calls.lastIndex { $0.use.id == id } }

  private mutating func index(adding use: ToolUse) -> Int {
    if let known = index(of: use.id) { return known }
    calls.append(Call(use: use))
    // Inputs can be whole files. Calls that are still unresolved are the ones a request can be about.
    if calls.count > 50 { calls.remove(at: calls.firstIndex { $0.finishedAt != nil } ?? 0) }
    return calls.count - 1
  }
}

extension StepList {
  var isFinished: Bool { !steps.isEmpty && steps.allSatisfy { $0.status == .completed } }

  /// Claude leaves the last step in progress and Desktop checks it off when the turn ends. This does the same.
  var finishedWhenIdle: StepList {
    guard steps.last?.status == .inProgress, steps.dropLast().allSatisfy({ $0.status == .completed })
    else { return self }
    var list = self
    list.steps[steps.count - 1].status = .completed
    return list
  }
}

private func describe(_ tool: String, _ input: JSONObject) -> String {
  if let description = input.string("description"), !description.isEmpty { return description }
  let name = tool.hasPrefix("mcp__") ? tool.components(separatedBy: "__").last ?? tool : tool
  let path = input.string("file_path") ?? input.string("notebook_path")
  let detail = path.map { ($0 as NSString).lastPathComponent }
    ?? input.string("pattern") ?? input.string("query") ?? input.string("url") ?? input.string("skill")
  return detail.map { "\(name) \($0)" } ?? name
}
