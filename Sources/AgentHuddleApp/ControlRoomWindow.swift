import AppKit
import SwiftUI

/// The control room in a window of its own. Unlike the floating one it is an ordinary window: it takes the keyboard, other
/// windows can cover it, and while it is open the app has an icon in the Dock.
@MainActor
final class ControlRoomWindow: NSObject, NSWindowDelegate {
  /// The panel under the menu bar icon closes on a click elsewhere, and hears only of clicks in other apps by itself.
  private final class Window: NSWindow {
    var onClick: (() -> Void)?
    override func sendEvent(_ event: NSEvent) {
      if event.type == .leftMouseDown || event.type == .rightMouseDown { onClick?() }
      super.sendEvent(event)
    }
  }

  private(set) var window: NSWindow?
  private let store: HuddleStore
  private let level: NSWindow.Level

  /// Tests put it behind everything, and then it does not come to the front either.
  init(store: HuddleStore, level: NSWindow.Level = .normal) {
    self.store = store
    self.level = level
  }

  func refresh() {
    if store.roomOpen, window == nil { open() }
    if !store.roomOpen, let window { window.close() }
  }

  /// Also when it is open already, somewhere behind the others.
  func bringToFront() {
    guard let window else { return }
    if window.isMiniaturized { window.deminiaturize(nil) }
    if level == .normal {
      NSApp.activate()
      window.makeKeyAndOrderFront(nil)
    } else {
      window.orderFrontRegardless()
    }
  }

  private func open() {
    let window = Window(
      contentRect: CGRect(origin: .zero, size: ControlRoomView.usual),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.onClick = { [weak store] in store?.clickedElsewhere() }
    window.title = "ห้องควบคุม"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = NSColor(hex: 0x080D19)
    window.isReleasedWhenClosed = false
    window.level = level
    window.collectionBehavior = .fullScreenPrimary
    window.contentMinSize = ControlRoomView.smallest
    let host = NSHostingView(rootView: ControlRoomView(store: store))
    host.sizingOptions = []
    window.contentView = host
    window.center()
    if level == .normal {
      window.setFrameAutosaveName("controlRoom")
      NSApp.setActivationPolicy(.regular)
    }
    window.delegate = self
    self.window = window
    bringToFront()
  }

  func windowWillClose(_ notification: Notification) {
    window?.delegate = nil
    window = nil
    store.setRoomVisible(false)
    store.roomOpen = false
    if level == .normal {
      // Gives the keyboard back to the app that had it. The floating window would take it otherwise, and it stays in sight.
      if NSApp.isActive { NSApp.hide(nil) }
      NSApp.setActivationPolicy(.accessory)
    }
  }

  /// Covered or minimized, nobody looks at it, and the other computer is left in peace.
  func windowDidChangeOcclusionState(_ notification: Notification) {
    if let window { store.setRoomVisible(window.occlusionState.contains(.visible)) }
  }
}
