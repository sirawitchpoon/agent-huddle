import AppKit
import SwiftUI

/// Always-on-top window that never takes focus from the app the owner is working in.
final class FloatingWindow: NSPanel {
  init() {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    hidesOnDeactivate = false
    becomesKeyOnlyIfNeeded = true
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    // Glass casts its own shadow, and one around the clear edge would show as a box.
    hasShadow = false
    animationBehavior = .none
  }

  override var canBecomeKey: Bool { true }

  /// AppKit would push the clear edge of the window out from under the menu bar. `WindowController.frame` keeps what
  /// shows on the display.
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

extension NSWindow.Level {
  /// Just above the desktop and its icons, for windows nobody should notice while something is tested.
  static let behindEverything = NSWindow.Level(Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
}

private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
  /// The window is rarely key, so without this the first click on a button would be swallowed.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Sizes the window to its content and keeps the top edge still while the content grows or shrinks.
@MainActor
final class WindowController: NSObject, NSWindowDelegate {
  let window = FloatingWindow()
  private let store: HuddleStore
  private var size = CGSize.zero
  private var placing = false
  private var clickMonitor: Any?
  private var wasEditingLook = false
  /// Where the menu bar icon is on screen, or nil when the menu bar has no room for it.
  private let iconFrame: () -> CGRect?

  init(store: HuddleStore, iconFrame: @escaping () -> CGRect?) {
    self.store = store
    self.iconFrame = iconFrame
    super.init()
    window.delegate = self
    let root = RootView(store: store) { [weak self] in self?.resize(to: $0) }
    let host = FirstClickHostingView(rootView: root)
    host.sizingOptions = []
    window.contentView = host
    NotificationCenter.default.addObserver(
      self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }

  func refresh() {
    watchClicks(store.barOpen)
    if wasEditingLook, store.route != .look, window.isKeyWindow {
      // The name field took the keyboard. This gives it back to the app the owner was working in.
      window.orderOut(nil)
    }
    wasEditingLook = store.route == .look
    if store.showsWindow {
      if !window.isVisible { window.orderFrontRegardless() }
      place()
    } else {
      window.orderOut(nil)
    }
  }

  /// Tells the store about clicks in other apps while the panel hangs under the icon.
  private func watchClicks(_ on: Bool) {
    if on, clickMonitor == nil {
      clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
        MainActor.assumeIsolated {
          // The icon handles its own clicks. Closing here as well would make that click open the panel again.
          guard let self, self.iconFrame()?.insetBy(dx: -2, dy: -4).contains(NSEvent.mouseLocation) != true else { return }
          self.store.clickedElsewhere()
        }
      }
    } else if !on, let monitor = clickMonitor {
      NSEvent.removeMonitor(monitor)
      clickMonitor = nil
    }
  }

  private func resize(to size: CGSize) {
    guard size != self.size, size.width > 0, size.height > 0 else { return }
    self.size = size
    place()
  }

  @objc private func screensChanged() { place() }

  private func noteTop() {
    let top = CGPoint(x: window.frame.minX.rounded(), y: window.frame.maxY.rounded())
    if store.windowTop != top { store.windowTop = top }
  }

  func windowDidMove(_ notification: Notification) {
    guard !placing else { return }
    noteTop()
    guard store.mode != .hidden else { return }
    let top = window.frame.maxY - Glass.bleed
    let anchor = CGPoint(x: store.mode == .strip ? window.frame.midX : window.frame.maxX - Glass.bleed, y: top)
    UserDefaults.standard.set(NSStringFromPoint(anchor), forKey: anchorKey)
  }

  private var anchorKey: String { "anchor.\(store.mode.rawValue)" }

  /// The panel hangs from its top right corner, the strip from its top centre, and both from the icon in the menu bar.
  private func place() {
    guard store.showsWindow, size != .zero else { return }
    let icon = store.mode == .hidden ? iconFrame() : nil
    let saved = store.mode == .hidden ? nil : UserDefaults.standard.string(forKey: anchorKey).map(NSPointFromString)
    let wanted = icon.map { CGPoint(x: $0.midX, y: $0.midY) } ?? saved
    let screen = wanted.flatMap { point in NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(point) } }
      ?? NSScreen.main ?? NSScreen.screens.first
    guard let area = screen?.visibleFrame else { return }
    if store.roomHeight != area.height - 20 { store.roomHeight = area.height - 20 }
    if store.roomWidth != area.width { store.roomWidth = area.width }
    let slack = store.mode == .strip ? StripView.slack(window: size.width, cardOpen: store.stripCardOpen) : (side: 0, bottom: 0)
    let frame = Self.frame(size: size, in: area, mode: store.mode, saved: saved, icon: icon, slack: slack)
    placing = true
    window.setFrame(frame, display: true)
    placing = false
    noteTop()
  }

  static func frame(
    size: CGSize, in area: CGRect, mode: HuddleStore.Mode, saved: CGPoint?, icon: CGRect?,
    slack: (side: CGFloat, bottom: CGFloat) = (0, 0)
  ) -> CGRect {
    // The window is larger than what shows by the room for the shadow, so that room may hang over the edges.
    let edge = Glass.bleed
    let left: CGFloat
    let top: CGFloat
    if let icon {
      left = min(icon.midX - size.width / 2, area.maxX - size.width - 8 + edge)
      top = min(area.maxY, icon.minY) - 4 + edge
    } else {
      let home = mode == .strip ? CGPoint(x: area.midX, y: area.maxY - 6) : CGPoint(x: area.maxX - 16, y: area.maxY - 14)
      let anchor = saved.map { area.insetBy(dx: -1, dy: -1).contains($0) ? $0 : home } ?? home
      left = mode == .strip ? anchor.x - size.width / 2 : anchor.x - size.width + edge
      top = anchor.y + edge
    }
    let side = edge + slack.side
    // The left end wins when it does not fit: that is where the waiting sessions are.
    return CGRect(
      x: max(min(left, area.maxX - size.width + side), area.minX - side),
      y: max(top - size.height, area.minY - edge - slack.bottom), width: size.width, height: size.height)
  }
}

struct RootView: View {
  let store: HuddleStore
  let onResize: (CGSize) -> Void

  var body: some View {
    Group {
      switch store.mode {
      case .panel: PanelView(store: store)
      case .strip: StripView(store: store)
      case .hidden: if store.barOpen { PanelView(store: store) }
      }
    }
    .fixedSize()
    .onGeometryChange(for: CGSize.self) { $0.size } action: { onResize($0) }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}
