import CoreGraphics
import Testing

@testable import AgentHuddleApp

/// Who gets a place on the chart, and that no name lies on another.
@Suite struct StarChartTests {
  /// Next to the column on the left, in the window as it opens and in the smallest one.
  static let sizes = [CGSize(width: 1066, height: 846), CGSize(width: 806, height: 706), CGSize(width: 1900, height: 1100)]

  private func isClean(_ chart: StarChart, in size: CGSize) -> Bool {
    let boxes = chart.boxes
    for (index, one) in boxes.enumerated() {
      if !CGRect(origin: .zero, size: size).contains(one) { return false }
      if boxes[(index + 1)...].contains(where: { $0.insetBy(dx: 0, dy: 0.5).intersects(one) }) { return false }
    }
    return true
  }

  @Test(arguments: sizes) func noNameLiesOnAnother(size: CGSize) {
    for teams in 0...7 {
      for members in 0...14 {
        for weight in [StarChart.Weight.resting, .atWork] {
          let chart = StarChart(Array(repeating: Array(repeating: weight, count: members), count: teams), in: size)
          #expect(isClean(chart, in: size), "\(teams) teams of \(members), \(weight)")
          #expect(chart.teams.count == min(teams, StarChart.mostTeams) && chart.others.count == max(0, teams - StarChart.mostTeams))
        }
      }
    }
  }

  @Test func theWindowAsItOpensShowsEverybodyInUpToThreeTeams() {
    for teams in [[8, 6], [10, 10], [8, 6, 7], [10]] {
      let chart = StarChart(teams.map { Array(repeating: .resting, count: $0) }, in: Self.sizes[0])
      #expect(!chart.isDense && chart.teams.map(\.members.count) == teams, "\(teams)")
    }
  }

  /// Somebody who works or whose work broke off is worth a place before somebody who is done.
  @Test func whenItGetsTightTheImportantOnesStay() {
    let team = [StarChart.Weight.news, .resting, .atWork, .news, .trouble, .resting, .atWork, .news, .news, .news, .news, .news]
    let chart = StarChart(Array(repeating: team, count: 4), in: Self.sizes[1])
    #expect(chart.isDense)
    for drawn in chart.teams {
      let shown = drawn.members.map(\.member)
      #expect(!shown.contains(1) && !shown.contains(5))
      #expect(Set([2, 4, 6]).isSubset(of: shown) || shown.count < 3 && shown.first == 4, "\(shown)")
    }
  }

  /// The owner learns where everybody is.
  @Test func nobodyMovesWhenSomebodyStartsToWork() {
    let resting = [Array(repeating: StarChart.Weight.resting, count: 8), Array(repeating: .resting, count: 6)]
    var busy = resting
    busy[0][3] = .atWork
    busy[1][0] = .trouble
    #expect(StarChart(resting, in: Self.sizes[0]) == StarChart(busy, in: Self.sizes[0]))
    let four = Array(repeating: Array(repeating: StarChart.Weight.resting, count: 8), count: 4)
    var some = four
    some[2][1] = .atWork
    #expect(StarChart(four, in: Self.sizes[0]).teams.map(\.head) == StarChart(some, in: Self.sizes[0]).teams.map(\.head))
  }

  @Test func ofManyTeamsTheOnesWithNewsAreDrawn() {
    var teams = Array(repeating: [StarChart.Weight.resting], count: 6)
    teams[4] = [.atWork]
    teams[5] = [.trouble]
    let chart = StarChart(teams, in: Self.sizes[0])
    #expect(Set(chart.teams.map(\.index)) == [0, 1, 4, 5] && chart.others == [2, 3])
    let heads = [StarChart.Weight.resting, .resting, .resting, .trouble, .resting, .resting]
    #expect(StarChart(teams, heads: heads, in: Self.sizes[0]).teams.map(\.index).sorted() == [0, 3, 4, 5])
  }

  /// One of the four that rest makes room for the fifth, and the other three stay where they are.
  @Test(arguments: [[4], [3, 4], [1, 2, 4]]) func aTeamWithNewsTakesOnePlace(busy: [Int]) {
    var teams = Array(repeating: [StarChart.Weight.resting], count: 5)
    let before = StarChart(teams, in: Self.sizes[0])
    for team in busy { teams[team] = [.atWork] }
    let after = StarChart(teams, in: Self.sizes[0])
    func places(_ chart: StarChart) -> [Int: CGPoint] { Dictionary(uniqueKeysWithValues: chart.teams.map { ($0.index, $0.head) }) }
    let kept = Set(places(before).keys).intersection(places(after).keys)
    #expect(kept.count == 3 && kept.allSatisfy { places(before)[$0] == places(after)[$0] })
  }
}
