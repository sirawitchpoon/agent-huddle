import CoreGraphics

/// Where everybody stands on the page of one team: the head in the middle and the members around it, the first one at the
/// top. Worked out from how many there are. No name lies on another one.
struct TeamRing: Equatable {
  static let headSize: CGFloat = 96
  static let memberSize: CGFloat = 60
  static let gap: CGFloat = 5
  /// A name, a role, and up to two lines about the work.
  static let labelHeight: CGFloat = 70
  private static let widths: [CGFloat] = [200, 170, 140]

  let head: CGPoint
  let members: [CGPoint]
  let labelWidth: CGFloat

  /// Nil when they do not all fit. Then a list has to do.
  init?(_ count: Int, in size: CGSize) {
    let head = CGPoint(x: size.width / 2, y: (size.height - Self.gap - Self.labelHeight) / 2)
    let area = CGRect(origin: .zero, size: size)
    for width in Self.widths {
      let reach = CGSize(width: (size.width - width) / 2 - 1, height: head.y - Self.memberSize / 2 - 1)
      guard reach.width > 0, reach.height > 0 else { continue }
      // A large window needs no larger ring than this, and whoever belongs together stays close.
      let ring = CGSize(width: min(reach.width, 430), height: min(reach.height, 350))
      let points = (0..<count).map { index -> CGPoint in
        let angle = 2 * CGFloat.pi * CGFloat(index) / CGFloat(max(count, 1)) - .pi / 2
        return CGPoint(x: head.x + cos(angle) * ring.width, y: head.y + sin(angle) * ring.height)
      }
      let boxes = [Self.box(head, Self.headSize, width)] + points.map { Self.box($0, Self.memberSize, width) }
      let isFree = boxes.indices.allSatisfy { one in
        area.contains(boxes[one]) && !boxes[(one + 1)...].contains { $0.intersects(boxes[one]) }
      }
      if isFree {
        self.head = head
        members = points
        labelWidth = width
        return
      }
    }
    return nil
  }

  /// A picture with the text below it. `point` is the middle of the picture.
  static func box(_ point: CGPoint, _ picture: CGFloat, _ width: CGFloat) -> CGRect {
    CGRect(x: point.x - width / 2, y: point.y - picture / 2, width: width, height: picture + gap + labelHeight)
  }
}
