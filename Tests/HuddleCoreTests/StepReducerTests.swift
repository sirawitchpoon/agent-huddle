import HuddleCore
import Testing

@Suite struct StepReducerTests {
  private func list(_ statuses: Step.Status...) -> StepList {
    StepList(steps: statuses.enumerated().map { Step(text: "s\($0.offset + 1)", status: $0.element) })
  }
  private func statuses(_ list: StepList) -> [Step.Status] { list.steps.map(\.status) }

  @Test func replaceDropsTheOldList() {
    let new = [Step(text: "a", status: .inProgress)]
    #expect(reduce(list(.completed, .pending), .replace(new)).steps == new)
  }

  @Test(arguments: [
    // The running step finishes and the next pending one starts.
    ([Step.Status.inProgress, .pending, .pending], [Step.Status.completed, .inProgress, .pending]),
    // Nothing is running: the first pending one starts.
    ([.completed, .pending, .pending], [.completed, .inProgress, .pending]),
    // Nothing is pending after the running one: the first pending one starts.
    ([.pending, .completed, .inProgress], [.inProgress, .completed, .completed]),
    ([.completed, .inProgress], [.completed, .completed]),
    ([.completed, .completed], [.completed, .completed]),
    ([], []),
  ])
  func advance(before: [Step.Status], after: [Step.Status]) {
    let list = StepList(steps: before.map { Step(text: "x", status: $0) })
    #expect(statuses(reduce(list, .advance)) == after)
  }

  @Test func markCountsFromOne() {
    #expect(statuses(reduce(list(.inProgress, .pending, .pending), .mark(done: [1, 2], start: 3)))
      == [.completed, .completed, .inProgress])
  }

  @Test func markIgnoresNumbersOutsideTheList() {
    let before = list(.inProgress, .pending)
    for number in [0, -1, 3, Int.min, Int.max] {
      #expect(reduce(before, .mark(done: [number], start: number)) == before)
    }
  }

  @Test func tasksAreFoundByID() {
    var steps = StepList()
    steps = reduce(steps, .taskCreate(id: "7", text: "first"))
    steps = reduce(steps, .taskCreate(id: "9", text: "second"))
    steps = reduce(steps, .taskUpdate(id: "9", .completed))
    steps = reduce(steps, .taskUpdate(id: "missing", .completed))
    #expect(steps.steps.map(\.text) == ["first", "second"])
    #expect(statuses(steps) == [.pending, .completed])
    #expect(statuses(reduce(steps, .taskDelete(id: "7"))) == [.completed])
  }

  @Test func progress() {
    #expect(StepList().progress == nil)
    let progress = list(.completed, .inProgress, .pending).progress
    #expect(progress?.done == 1 && progress?.total == 3)
  }
}
