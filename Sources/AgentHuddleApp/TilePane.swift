import AppKit
import HuddleCore
import SwiftUI

/// The tile under a cut-out: a pane in one colour with light on its edge, and the artwork a little above it.
///
/// It is drawn, not the system's glass. Tinted glass turns grey in a window that is not key, which ours never is, and the
/// clear kind takes on the wallpaper, so that a session would change its colour with whatever lies behind it.
@MainActor enum TilePane {
  /// How much white the colour has at the top, and how much black at the bottom.
  private static let (sheen, shade): (CGFloat, CGFloat) = (0.16, 0.10)
  /// White on the edge, from the top left corner to the bottom right one.
  private static let rim: [(at: CGFloat, alpha: CGFloat)] = [(0, 0.70), (0.35, 0.10), (0.68, 0.05), (1, 0.35)]
  private static func rimWidth(_ size: CGFloat) -> CGFloat { max(0.75, size * 0.018) }

  static func outline(_ box: CGRect) -> CGPath {
    RoundedRectangle(cornerRadius: box.width * 0.24, style: .continuous).path(in: box).cgPath
  }

  /// Fills the whole square, so the caller cuts the corners. Counts from the top left.
  static func draw(_ tile: TileColor, size: CGFloat, in context: CGContext) {
    func gradient(_ stops: [(at: CGFloat, color: NSColor)]) -> CGGradient {
      CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.color.cgColor) as CFArray,
        locations: stops.map(\.at))!
    }
    context.drawLinearGradient(
      gradient([
        (0, tile.mixed(with: 0xFF, sheen).nsColor), (0.5, tile.nsColor), (1, tile.mixed(with: 0x00, shade).nsColor),
      ]), start: .zero, end: CGPoint(x: 0, y: size), options: [])
    let width = rimWidth(size)
    context.saveGState()
    context.addPath(outline(CGRect(x: 0, y: 0, width: size, height: size).insetBy(dx: width / 2, dy: width / 2)))
    context.setLineWidth(width)
    context.replacePathWithStrokedPath()
    context.clip()
    context.drawLinearGradient(
      gradient(rim.map { ($0.at, NSColor(hex: 0xFFFFFF).withAlphaComponent($0.alpha)) }),
      start: .zero, end: CGPoint(x: size, y: size), options: [])
    context.restoreGState()
  }

  private static let cache = NSCache<NSString, CGImage>()

  /// Sharp enough for a display with two pixels per point and a picture that the pointer has made larger.
  static func image(_ tile: TileColor, size: CGFloat) -> CGImage? {
    let key = "\(tile.text) \(size)" as NSString
    if let hit = cache.object(forKey: key) { return hit }
    let scale: CGFloat = 4
    guard let context = CGContext.bitmap(width: Int(size * scale), height: Int(size * scale)) else { return nil }
    context.translateBy(x: 0, y: size * scale)
    context.scaleBy(x: scale, y: -scale)
    draw(tile, size: size, in: context)
    guard let image = context.makeImage() else { return nil }
    cache.setObject(image, forKey: key)
    return image
  }

  /// What lifts the artwork off the pane. Dark artwork needs less of it.
  static func lift(_ tile: TileColor, size: CGFloat) -> (alpha: CGFloat, radius: CGFloat, drop: CGFloat) {
    (tile.ink == .lightInk ? 0.28 : 0.12, size * 0.022, size * 0.018)
  }

  /// What lifts the pane off the window.
  static func ground(size: CGFloat) -> (alpha: CGFloat, radius: CGFloat, drop: CGFloat) { (0.18, size * 0.04, size * 0.025) }
}

extension TileColor {
  /// With some white (0xFF) or black (0x00) in it. `NSColor.blended` works in another colour space and goes further.
  fileprivate func mixed(with grey: Int, _ share: CGFloat) -> TileColor {
    func channel(_ shift: Int) -> Int {
      let value = CGFloat(hex >> shift & 0xFF)
      return Int((value + (CGFloat(grey) - value) * share).rounded()) << shift
    }
    return TileColor(hex: channel(16) | channel(8) | channel(0))
  }
}
