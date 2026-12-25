import AppKit
import HuddleCore
import SwiftUI

/// The colours offered for a tile. None may read as red, because red means that a session is waiting.
enum TilePalette {
  static let presets: [(name: String, color: TileColor)] = [
    ("น้ำเงิน", TileColor(hex: 0x2563EB)),
    ("ฟ้า", TileColor(hex: 0x0EA5E9)),
    ("เขียวหัวเป็ด", TileColor(hex: 0x0F766E)),
    ("เขียว", TileColor(hex: 0x16A34A)),
    ("เหลือง", TileColor(hex: 0xF59E0B)),
    ("ม่วง", TileColor(hex: 0x7C3AED)),
    ("น้ำตาล", TileColor(hex: 0x8B5E3C)),
    ("เทา", TileColor(hex: 0x64748B)),
    ("ดำ", TileColor(hex: 0x111827)),
    ("ขาว", TileColor(hex: 0xF1F2F5)),
  ]

  /// The first preset that nobody uses, or the one used least when all of them are taken.
  static func free(besides taken: [TileColor]) -> TileColor {
    let counts = presets.map { preset in taken.count { $0 == preset.color } }
    return presets[counts.firstIndex(of: counts.min()!)!].color
  }
}

extension TileColor {
  static let lightInk = TileColor(hex: 0xFFFFFF)
  static let darkInk = TileColor(hex: 0x0B0B0D)

  /// White or near-black for artwork on this colour, whichever stands out more.
  var ink: TileColor { contrast(to: .lightInk) >= contrast(to: .darkInk) ? .lightInk : .darkInk }

  /// 1...21, as WCAG defines it.
  func contrast(to other: TileColor) -> Double {
    let (one, two) = (luminance, other.luminance)
    return (max(one, two) + 0.05) / (min(one, two) + 0.05)
  }

  private var luminance: Double {
    func linear(_ shift: Int) -> Double {
      let value = Double(hex >> shift & 0xFF) / 255
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
  }

  var nsColor: NSColor { NSColor(hex: hex) }

  /// The nearest sRGB colour, for one that comes from the system's colour panel.
  init?(_ color: Color) {
    guard let color = NSColor(color).usingColorSpace(.sRGB) else { return nil }
    func byte(_ part: CGFloat) -> Int { Int((min(max(part, 0), 1) * 255).rounded()) }
    self.init(hex: byte(color.redComponent) << 16 | byte(color.greenComponent) << 8 | byte(color.blueComponent))
  }
}
