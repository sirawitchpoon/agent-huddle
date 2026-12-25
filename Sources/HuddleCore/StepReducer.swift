public enum StepOp: Sendable, Equatable {
  case replace([Step])
  case advance
  /// Step numbers count from 1, as the tool sends them.
  case mark(done: [Int], start: Int?)
  case taskCreate(id: String, text: String)
  case taskUpdate(id: String, Step.Status)
  case taskDelete(id: String)
}

public func reduce(_ list: StepList, _ op: StepOp) -> StepList {
  var steps = list.steps
  switch op {
  case .replace(let new):
    steps = new

  // Same rule as Claude Desktop: finish the running step, start the next pending one after it,
  // or the first pending one if there is none after it.
  case .advance:
    let running = steps.firstIndex { $0.status == .inProgress }
    if let running { steps[running].status = .completed }
    let after = running.map { $0 + 1 } ?? 0
    let next = steps[after...].firstIndex { $0.status == .pending }
      ?? steps.firstIndex { $0.status == .pending }
    if let next { steps[next].status = .inProgress }

  case .mark(let done, let start):
    for number in done where steps.indices.contains(number &- 1) { steps[number - 1].status = .completed }
    if let start, steps.indices.contains(start &- 1) { steps[start - 1].status = .inProgress }

  case .taskCreate(let id, let text):
    if let index = steps.firstIndex(where: { $0.taskID == id }) {
      steps[index].text = text
    } else {
      steps.append(Step(text: text, status: .pending, taskID: id))
    }

  case .taskUpdate(let id, let status):
    if let index = steps.firstIndex(where: { $0.taskID == id }) { steps[index].status = status }

  case .taskDelete(let id):
    steps.removeAll { $0.taskID == id }
  }
  return StepList(steps: steps)
}
