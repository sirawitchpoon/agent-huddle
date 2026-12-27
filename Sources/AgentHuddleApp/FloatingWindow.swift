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
    // Command-H and the closing control room hide the app, and requests have to stay in sight.
    canHide = false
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
  private let displays: @MainActor () -> [Display]
  private let isDragging: () -> Bool
  private var returning: Task<Void, Never>?

  init(
    store: HuddleStore, displays: @escaping @MainActor () -> [Display] = Display.connected,
    isDragging: @escaping () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }, iconFrame: @escaping () -> CGRect?
  ) {
    self.store = store
    self.displays = displays
    self.isDragging = isDragging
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
    // When a display comes or goes, macOS moves the window itself. That is not where the owner put it.
    guard store.mode != .hidden, displays().map(\.frame) == store.displays.map(\.frame) else { return }
    let top = window.frame.maxY - Glass.bleed
    let anchor = CGPoint(x: store.mode == .strip ? window.frame.midX : window.frame.maxX - Glass.bleed, y: top)
    if let locked = lockedDisplay {
      if locked.frame.contains(anchor) { save(anchor, on: locked) }
      // Also when only a part of it hangs over. A window that is in place stays where it is.
      bringBack()
    } else {
      save(anchor, on: nil)
    }
  }

  /// Nil also while that display is not connected. The window then goes where it would go without a lock, and returns
  /// when the display does.
  private var lockedDisplay: Display? { store.displays.first { $0.id == store.displayLock?.id } }

  /// Moved while it is tied to a display. It goes back when the button is let go, not from under the pointer.
  private func bringBack() {
    returning?.cancel()
    returning = Task { [weak self] in
      repeat { try? await Task.sleep(for: .milliseconds(50)) } while !Task.isCancelled && self?.isDragging() == true
      if Task.isCancelled { return }
      self?.returning = nil
      self?.place()
    }
  }

  /// Every display has a place of its own for a window that is tied to it, counted from the corner of that display, so
  /// that it survives a new arrangement.
  private func anchorKey(on display: Display?) -> String {
    "anchor.\(store.mode.rawValue)" + (display.map { "." + $0.id } ?? "")
  }

  private func save(_ anchor: CGPoint, on display: Display?) {
    let corner = display?.frame.origin ?? .zero
    UserDefaults.standard.set(
      NSStringFromPoint(CGPoint(x: anchor.x - corner.x, y: anchor.y - corner.y)), forKey: anchorKey(on: display))
  }

  private func savedAnchor(on display: Display?) -> CGPoint? {
    let corner = display?.frame.origin ?? .zero
    return UserDefaults.standard.string(forKey: anchorKey(on: display)).map(NSPointFromString)
      .map { CGPoint(x: $0.x + corner.x, y: $0.y + corner.y) }
  }

  /// The panel hangs from its top right corner, the strip from its top centre, and both from the icon in the menu bar.
  private func place() {
    let connected = displays()
    if store.displays != connected { store.displays = connected }
    guard store.showsWindow, size != .zero else { return }
    let icon = store.mode == .hidden ? iconFrame() : nil
    // Under the icon the panel belongs to the menu bar that was clicked, whatever display that is on.
    let locked = icon == nil ? lockedDisplay : nil
    // Without a place of its own on that display the window takes the free one, if that is there.
    let saved = store.mode == .hidden ? nil : locked.flatMap(savedAnchor) ?? savedAnchor(on: nil)
    let wanted = icon.map { CGPoint(x: $0.midX, y: $0.midY) } ?? saved
    let display = locked ?? wanted.flatMap { point in connected.first { $0.frame.insetBy(dx: -1, dy: -1).contains(point) } }
      ?? NSScreen.main.flatMap(Display.init).flatMap { main in connected.first { $0.id == main.id } } ?? connected.first
    guard let area = display?.area else { return }
    if store.roomHeight != area.height - 20 { store.roomHeight = area.height - 20 }
    if store.roomWidth != area.width { store.roomWidth = area.width }
    // News from a session must not pull the window away in the middle of a drag.
    if returning != nil, isDragging() { return }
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
