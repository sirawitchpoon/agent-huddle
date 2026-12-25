import AppKit
import HuddleCore
import SwiftUI

/// The app's own mark: four sessions lean their heads together. `Resources/AppIcon.icon` is the same drawing for the
/// Finder, where the system turns it into glass. This one is for places inside the app.
@MainActor enum HuddleMark {
  /// Places and sizes as parts of the side, from the top left. The last one lies on top.
  private static let cards: [(x: CGFloat, y: CGFloat, turn: CGFloat, color: Int)] = [
    (0.668, 0.668, -14, 0x8B5CF6), (0.332, 0.668, 14, 0x12A594), (0.668, 0.332, 14, 0xFFB020), (0.332, 0.332, -14, 0x2F6BFF),
  ]
  private static let card: CGFloat = 0.357

  /// `fit` makes the cards larger where there is no pane around them.
  private static func outline(_ index: Int, size: CGFloat, fit: CGFloat) -> CGPath {
    let (x, y, turn, _) = cards[index]
    let side = card * size * fit
    var place = CGAffineTransform(translationX: size * (0.5 + (x - 0.5) * fit), y: size * (0.5 + (y - 0.5) * fit))
      .rotated(by: turn * .pi / 180)
    let box = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
    return CGPath(roundedRect: box, cornerWidth: side * 0.27, cornerHeight: side * 0.27, transform: &place)
  }

  /// One colour, for the menu bar. A gap keeps the cards apart that the colours keep apart elsewhere.
  static func glyph(size: CGFloat) -> NSImage {
    let image = NSImage(size: CGSize(width: size, height: size), flipped: true) { _ in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      for index in cards.indices {
        let path = outline(index, size: size, fit: 1.32)
        context.setBlendMode(.clear)
        context.addPath(path)
        context.setLineWidth(size * 0.13)
        context.strokePath()
        context.setBlendMode(.normal)
        context.setFillColor(.black)
        context.addPath(path)
        context.fillPath()
      }
      return true
    }
    image.isTemplate = true
    return image
  }

  /// In colour, on its dark pane.
  static func image(size: CGFloat) -> NSImage {
    NSImage(size: CGSize(width: size, height: size), flipped: true) { box in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      context.addPath(TilePane.outline(box))
      context.clip()
      TilePane.draw(TileColor(hex: 0x151926), size: size, in: context)
      for index in cards.indices {
        context.addPath(outline(index, size: size, fit: 1))
        context.setFillColor(NSColor(hex: cards[index].color).withAlphaComponent(0.93).cgColor)
        context.fillPath()
      }
      return true
    }
  }
}
