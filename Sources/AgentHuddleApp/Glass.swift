import AppKit
import SwiftUI

/// The window is glass, and what the owner decides on is not: a command and its buttons lie on a solid surface, so they
/// read the same over any wallpaper.
enum Glass {
  /// Empty room around every surface, for the shadow that glass casts.
  static let bleed: CGFloat = 14
}

extension View {
  func glassSurface(_ shape: some InsettableShape) -> some View {
    font(.system(size: 13)).foregroundStyle(Theme.text).modifier(GlassSurface(shape: shape))
  }

  /// For whatever has to be read before a click.
  func solidSurface(radius: CGFloat = 14) -> some View {
    padding(12)
      .background(Theme.background.opacity(0.94), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
  }
}

private struct GlassSurface<S: InsettableShape>: ViewModifier {
  let shape: S
  func body(content: Content) -> some View {
    if #available(macOS 26, *) {
      // The tint keeps text readable over a white window in dark mode and over a black one in light mode.
      content.background(Theme.background.opacity(0.5)).clipShape(shape).glassEffect(.regular, in: shape)
    } else {
      content.background(.ultraThinMaterial, in: shape).clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }
  }
}

/// Follows the pointer in a window that is neither key nor in the active app, where SwiftUI's own hover is unreliable.
struct PointerReader: NSViewRepresentable {
  /// The place in this view, counted from the top left, or nil when the pointer has left.
  let onMove: (CGPoint?) -> Void

  func makeNSView(context: Context) -> PointerView { PointerView() }
  func updateNSView(_ view: PointerView, context: Context) { view.onMove = onMove }
}

final class PointerView: NSView {
  var onMove: ((CGPoint?) -> Void)?
  /// Where the pointer is in window coordinates. Tests and `--render` put their own here.
  lazy var pointer: () -> CGPoint? = { [weak self] in self?.window?.mouseLocationOutsideOfEventStream }
  private var last: CGPoint?
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(
      rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    // When the bar moves or shrinks under a pointer that stands still, no event says so.
    guard last != nil, let place = pointer().map({ convert($0, from: nil) }) else { return }
    report(bounds.contains(place) ? place : nil)
  }

  private func report(_ place: CGPoint?) {
    if place == last { return }
    last = place
    onMove?(place)
  }

  func pretendPointer(at place: CGPoint) {
    let inWindow = convert(place, to: nil)
    pointer = { inWindow }
    report(place)
  }

  override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
  override func mouseMoved(with event: NSEvent) { report(convert(event.locationInWindow, from: nil)) }
  override func mouseExited(with event: NSEvent) { report(nil) }
}

/// The Dock's arithmetic: pictures grow with the pointer, their neighbours a little less, and the spot under the
/// pointer stays under the pointer.
struct DockMath: Equatable {
  struct Slot: Equatable {
    var x: CGFloat
    var scale: CGFloat
  }
  static let growth: CGFloat = 0.6
  static let reach: CGFloat = 110

  let slots: [Slot]
  let left: CGFloat
  let right: CGFloat

  /// `widths` are the widths at rest, gaps included. `pointer` is counted from the left edge at rest, and `lift` (0...1)
  /// fades the effect in and out.
  init(widths: [CGFloat], pointer: CGFloat, lift: CGFloat) {
    var start: CGFloat = 0
    var grown: CGFloat = 0
    var pinned: CGFloat = 0
    var slots: [Slot] = []
    for width in widths {
      let middle = start + width / 2
      let near = max(0, 1 - abs(pointer - middle) / Self.reach)
      // Smoothstep, so that growth starts and ends without a kink.
      let scale = 1 + Self.growth * lift * near * near * (3 - 2 * near)
      if pointer >= start { pinned = grown + min(pointer - start, width) * scale }
      slots.append(Slot(x: grown + width * scale / 2, scale: scale))
      start += width
      grown += width * scale
    }
    let shift = min(max(pointer, 0), start) - pinned
    self.slots = slots.map { Slot(x: $0.x + shift, scale: $0.scale) }
    left = shift
    right = grown + shift
  }
}
