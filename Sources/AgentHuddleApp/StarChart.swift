import CoreGraphics

/// Where everybody stands on the chart of the control room: the centre in the middle, the teams around it, and the
/// members around their head. Worked out from how many there are, so a new team finds a place by itself. No name lies on
/// another one.
struct StarChart: Equatable {
  /// How much somebody has to be seen when there is no room for all. What is not worth a place is only counted.
  enum Weight: Int, Comparable {
    case resting, news, atWork, trouble
    static func < (one: Weight, other: Weight) -> Bool { one.rawValue < other.rawValue }
  }
  struct Star: Equatable {
    let member: Int
    let at: CGPoint
  }
  struct Team: Equatable {
    let index: Int
    let head: CGPoint
    let members: [Star]
  }

  static let mostTeams = 4
  /// The room that a name takes, under the picture.
  static let label = CGSize(width: 100, height: 38)
  /// The name of the team and up to two lines about who is not drawn.
  static let teamLabel = CGSize(width: 184, height: 54)
  /// Up to two lines under the name of the centre.
  static let centerNote = CGSize(width: 150, height: 34)
  static let gap: CGFloat = 4

  let center: CGPoint
  let teams: [Team]
  /// Teams without a place on the chart. They get a line below it.
  let others: [Int]
  /// Whoever rests is counted and not drawn.
  let isDense: Bool

  var memberSize: CGFloat { Self.memberSize(isDense) }
  var headSize: CGFloat { Self.headSize(isDense) }
  var centerSize: CGFloat { Self.centerSize(isDense) }
  private static func memberSize(_ dense: Bool) -> CGFloat { dense ? 36 : 40 }
  private static func headSize(_ dense: Bool) -> CGFloat { dense ? 52 : 60 }
  private static func centerSize(_ dense: Bool) -> CGFloat { dense ? 64 : 80 }

  /// `teams` holds the weight of every member, and `heads` that of everything else in each team. Whether all are drawn depends only on how many there are, so the chart
  /// does not change its shape when somebody starts to work, as long as there is room for everybody.
  init(_ teams: [[Weight]], heads: [Weight] = [], in size: CGSize) {
    let urgent = teams.indices.sorted {
      func weight(_ team: Int) -> Weight { max(teams[team].max() ?? .resting, heads.indices.contains(team) ? heads[team] : .resting) }
      let (one, other) = (weight($0), weight($1))
      return one == other ? $0 < $1 : one > other
    }
    // Each has a place of its own, and takes another one only while two teams on show have the same.
    var slots = [Int?](repeating: nil, count: min(teams.count, Self.mostTeams))
    let chosen = urgent.prefix(Self.mostTeams).sorted()
    for team in chosen where slots[team % slots.count] == nil { slots[team % slots.count] = team }
    for team in chosen where !slots.contains(team) { slots[slots.firstIndex(of: nil)!] = team }
    let drawn = slots.compactMap(\.self)
    others = teams.indices.filter { !drawn.contains($0) }
    let place = Self.places(for: drawn.count, in: size)
    center = place.center

    let everyone = others.isEmpty
      ? Self.fill(drawn.map { ($0, Array(teams[$0].indices)) }, place, in: size, dense: false, mayLeaveOut: false) : nil
    isDense = everyone == nil
    self.teams = everyone ?? Self.fill(
      drawn.map { index in
        // The most important ones first. The last ones go when it gets tight.
        (index, teams[index].indices.filter { teams[index][$0] != .resting }
          .sorted { (teams[index][$1], $0) < (teams[index][$0], $1) })
      }, place, in: size, dense: true, mayLeaveOut: true) ?? []
  }

  private typealias Places = (center: CGPoint, heads: [CGPoint], reach: CGSize)

  /// The middle of each team, and how far its members may go from there.
  private static func places(for count: Int, in size: CGSize) -> Places {
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: size.width * x, y: size.height * y) }
    switch count {
    case 0: return (point(0.5, 0.5), [], .zero)
    case 1: return (point(0.14, 0.5), [point(0.6, 0.48)], CGSize(width: size.width * 0.3, height: size.height * 0.36))
    case 2:
      return (point(0.5, 0.5), [point(0.265, 0.34), point(0.745, 0.655)], CGSize(width: size.width * 0.2, height: size.height * 0.27))
    default:
      return (point(0.5, 0.5), [point(0.25, 0.25), point(0.75, 0.25), point(0.25, 0.75), point(0.75, 0.75)],
        CGSize(width: size.width * 0.195, height: size.height * 0.175))
    }
  }

  /// Nil when somebody would lie on somebody else and nobody may be left out.
  private static func fill(
    _ teams: [(index: Int, members: [Int])], _ places: Places, in size: CGSize, dense: Bool, mayLeaveOut: Bool
  ) -> [Team]? {
    var taken = centerBoxes(places.center, dense)
    for (slot, _) in teams.enumerated() { taken += headBoxes(places.heads[slot], dense) }
    if clash(taken, [], in: size) && !mayLeaveOut { return nil }
    var result: [Team] = []
    for (slot, team) in teams.enumerated() {
      let head = places.heads[slot]
      var members = team.members
      while true {
        let ring = ring(members.count, around: head, from: places.center, reach: places.reach, taken: taken, size: size, dense: dense)
        if let ring {
          taken += ring.map { box($0, memberSize(dense), label) }
          result.append(Team(index: team.index, head: head, members: zip(members, ring).map { Star(member: $0, at: $1) }))
          break
        }
        if !mayLeaveOut { return nil }
        members.removeLast()
      }
    }
    return result
  }

  /// Around the head, with an opening towards the centre. Tries some openings and turns until every name is free.
  private static func ring(
    _ count: Int, around head: CGPoint, from center: CGPoint, reach: CGSize, taken: [CGRect], size: CGSize, dense: Bool
  ) -> [CGPoint]? {
    if count == 0 { return [] }
    let towards = atan2(center.y - head.y, center.x - head.x)
    for scale in [1, 1.1, 0.9] {
      for opening in [0.42, 0.3, 0.55, 0.2, 0.7] {
        for turn in [0, 0.12, -0.12, 0.25, -0.25, 0.4, -0.4] {
          let points = (0..<count).map { index -> CGPoint in
            let part = count > 1 ? CGFloat(index) / CGFloat(count - 1) : 0.5
            let angle = towards + turn + opening + (2 * .pi - 2 * opening) * part
            return CGPoint(x: head.x + cos(angle) * reach.width * scale, y: head.y + sin(angle) * reach.height * scale)
          }
          if !clash(points.map { box($0, memberSize(dense), label) }, taken, in: size) { return points }
        }
      }
    }
    return nil
  }

  /// A picture with the name below it. `point` is the middle of the picture.
  private static func box(_ point: CGPoint, _ picture: CGFloat, _ label: CGSize) -> CGRect {
    CGRect(x: point.x - label.width / 2, y: point.y - picture / 2, width: label.width, height: picture + gap + label.height)
  }

  private static func centerBoxes(_ point: CGPoint, _ dense: Bool) -> [CGRect] {
    let person = box(point, centerSize(dense), label)
    return [person, CGRect(x: point.x - centerNote.width / 2, y: person.maxY, width: centerNote.width, height: centerNote.height)]
  }

  private static func headBoxes(_ point: CGPoint, _ dense: Bool) -> [CGRect] {
    let person = box(point, headSize(dense), label)
    return [person, CGRect(x: point.x - teamLabel.width / 2, y: person.maxY, width: teamLabel.width, height: teamLabel.height)]
  }

  private static func clash(_ boxes: [CGRect], _ taken: [CGRect], in size: CGSize) -> Bool {
    let area = CGRect(origin: .zero, size: size)
    for (index, one) in boxes.enumerated() {
      if !area.contains(one) || taken.contains(where: one.intersects) { return true }
      // A head and the name of its team touch, and that is no clash.
      if boxes[(index + 1)...].contains(where: { $0.insetBy(dx: 0, dy: 0.5).intersects(one) }) { return true }
    }
    return false
  }

  /// Everything that shows a name, for the tests.
  var boxes: [CGRect] {
    Self.centerBoxes(center, isDense) + teams.flatMap { team in
      Self.headBoxes(team.head, isDense) + team.members.map { Self.box($0.at, memberSize, Self.label) }
    }
  }
}
