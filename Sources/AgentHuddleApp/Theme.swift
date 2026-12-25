import AppKit
import SwiftUI

/// Black, white and one red. Red means exactly one thing: a session is waiting for the owner.
enum Theme {
  static let background = Color(light: 0xFFFFFF, dark: 0x18191C)
  static let text = Color(light: 0x0B0B0D, dark: 0xF3F4F6)
  /// Part of the text colour, not a grey of its own: on glass a grey can meet the same grey from the wallpaper.
  static let secondary = text.opacity(0.74)
  static let line = Color(light: 0xDFE1E6, dark: 0x34363C)
  static let fill = Color(light: 0xF1F2F5, dark: 0x26282D)
  static let code = Color(light: 0xF1F2F5, dark: 0x0F1012)
  static let alert = Color(light: 0xE6002D, dark: 0xFF4A66)
  static let alertNS = NSColor(light: 0xE6002D, dark: 0xFF4A66)

  static let panelWidth: CGFloat = 348
  static let dropWidth: CGFloat = 392
  static let easeOut = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.2)
}

extension NSColor {
  convenience init(hex: Int) {
    self.init(
      srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
      blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
  }

  convenience init(light: Int, dark: Int) {
    self.init(name: nil) { appearance in
      NSColor(hex: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
    }
  }
}

extension Color {
  init(light: Int, dark: Int) { self.init(nsColor: NSColor(light: light, dark: dark)) }
}

/// Buttons answer the press at once: a slight shrink, no hover animation.
struct PressStyle: ButtonStyle {
  enum Look { case solid, outline, plain }
  var look: Look = .plain
  var fullWidth = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .frame(maxWidth: fullWidth ? .infinity : nil)
      .padding(.vertical, look == .plain ? 0 : 7)
      .padding(.horizontal, look == .plain ? 0 : 12)
      .foregroundStyle(look == .solid ? Theme.background : Theme.text)
      .background {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        switch look {
        case .solid: shape.fill(Theme.text)
        case .outline: shape.fill(Theme.text.opacity(0.08))
        case .plain: Color.clear
        }
      }
      .contentShape(Rectangle())
      .scaleEffect(configuration.isPressed ? 0.97 : 1)
      .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.14), value: configuration.isPressed)
  }
}

/// A picture that rises to meet the pointer. The view that draws it lets clicks through, so the shape is what takes them.
struct LiftStyle: ButtonStyle {
  @State private var hovering = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .contentShape(Rectangle())
      .scaleEffect(configuration.isPressed ? 0.95 : hovering ? 1.14 : 1)
      .animation(.spring(duration: 0.25, bounce: 0.35), value: hovering)
      .animation(.spring(duration: 0.2), value: configuration.isPressed)
      .onHover { hovering = $0 }
      .zIndex(hovering ? 1 : 0)
  }
}

struct ProgressLine: View {
  let done: Int
  let total: Int

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule().fill(Theme.text.opacity(0.16))
        Capsule().fill(Theme.text)
          .frame(width: geometry.size.width * CGFloat(done) / CGFloat(max(total, 1)))
      }
    }
    .frame(height: 3)
    .animation(Theme.easeOut, value: done)
    .accessibilityElement()
    .accessibilityLabel("ทำแล้ว \(done) จาก \(total) ขั้น")
  }
}
