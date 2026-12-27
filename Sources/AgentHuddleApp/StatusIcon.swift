import AppKit
import HuddleCore

/// The icon in the menu bar. It is always there; in the hidden mode it is all there is.
@MainActor
final class StatusIcon: NSObject {
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private let store: HuddleStore
  private let quit: () -> Void
  /// macOS moves the icon a moment after its width changes, and whenever other icons come and go.
  var onMove: (() -> Void)?
  private var drawnLook: AppLook?
  private var picture: NSImage?
  private let glyph = HuddleMark.glyph(size: 18)

  init(store: HuddleStore, quit: @escaping () -> Void) {
    self.store = store
    self.quit = quit
    super.init()
    for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(moved), name: name, object: item.button?.window)
    }
    item.button?.target = self
    item.button?.action = #selector(clicked)
    item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
  }

  /// On screen, or nil when the menu bar has no room for the icon and macOS parks it outside.
  var frame: CGRect? {
    guard let window = item.button?.window, window.frame.width > 0,
      NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) })
    else { return nil }
    return window.frame
  }

  func refresh() {
    guard let button = item.button else { return }
    let look = store.snapshot.look
    let count = store.waiting.count
    if drawnLook != look {
      drawnLook = look
      picture = look.image(size: 18)
    }
    if let picture {
      button.image = picture
      button.contentTintColor = nil
    } else {
      button.image = glyph
      button.contentTintColor = count > 0 ? Theme.alertNS : nil
    }
    button.imagePosition = count > 0 ? .imageLeading : .imageOnly
    button.attributedTitle = NSAttributedString(
      string: count > 0 ? " \(count)" : "",
      attributes: [.foregroundColor: Theme.alertNS, .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)])
    button.toolTip = count > 0 ? "\(look.name): มี \(count) ห้องรอคุณ" : look.name
    button.setAccessibilityLabel(button.toolTip)
  }

  @objc private func clicked() {
    let event = NSApp.currentEvent
    if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
      store.setBarOpen(false)
      item.menu = menu()
      item.button?.performClick(nil)
      item.menu = nil
    } else {
      store.iconClicked()
    }
  }

  func menu() -> NSMenu {
    let menu = NSMenu()
    if store.snapshot.controlRoom != nil {
      menu.addItem(withTitle: "เปิดห้องควบคุม", action: #selector(openRoomChosen), keyEquivalent: "").target = self
      menu.addItem(.separator())
    }
    for (title, mode) in [("แผงลอย", HuddleStore.Mode.panel), ("แถบบน", .strip), ("อยู่บน menu bar", .hidden)] {
      let item = menu.addItem(withTitle: title, action: #selector(pickMode), keyEquivalent: "")
      item.target = self
      item.representedObject = mode.rawValue
      item.state = store.mode == mode ? .on : .off
    }
    if store.canChooseDisplay {
      let displays = NSMenu()
      for (lock, title) in store.displayChoices {
        let item = displays.addItem(withTitle: title, action: #selector(pickDisplay), keyEquivalent: "")
        item.target = self
        item.representedObject = lock
        item.state = store.displayLock?.id == lock?.id ? .on : .off
      }
      menu.addItem(withTitle: "แสดงที่จอ", action: nil, keyEquivalent: "").submenu = displays
    }
    menu.addItem(.separator())
    let active = menu.addItem(
      withTitle: "แสดงเฉพาะห้องที่ทำงาน", action: #selector(toggleOnlyActive), keyEquivalent: "")
    active.target = self
    active.state = store.onlyActive ? .on : .off
    menu.addItem(withTitle: "ตั้งค่า…", action: #selector(editLook), keyEquivalent: ",").target = self
    menu.addItem(.separator())
    menu.addItem(
      withTitle: "ออกจาก \(store.snapshot.look.name)", action: #selector(quitChosen), keyEquivalent: "q").target = self
    return menu
  }

  @objc private func pickMode(_ item: NSMenuItem) {
    if let raw = item.representedObject as? String, let mode = HuddleStore.Mode(rawValue: raw) { store.mode = mode }
  }

  @objc private func pickDisplay(_ item: NSMenuItem) { store.displayLock = item.representedObject as? DisplayLock }

  @objc private func editLook() { store.editLook() }
  @objc private func toggleOnlyActive() { store.onlyActive.toggle() }
  @objc private func openRoomChosen() { store.showRoom() }
  @objc private func quitChosen() { quit() }
  @objc private func moved() { onMove?() }
}

/// Gives the app bundle the owner's picture, so Finder, Spotlight and Login Items show it too.
@MainActor
enum FinderIcon {
  /// The file that a custom icon leaves in a bundle. A freshly installed copy does not have it.
  private static let marker = "Icon\r"

  static func apply(_ look: AppLook, to bundle: URL = Bundle.main.bundleURL, defaults: UserDefaults = .standard) {
    guard bundle.pathExtension == "app" else { return }
    // A picture that cannot be read counts as none, or this would write to the bundle again and again.
    let image = look.image(size: 512)
    let wanted = image.flatMap { _ in look.picture }.map {
      "\($0.url.lastPathComponent) \($0.crop.centerX) \($0.crop.centerY) \($0.crop.zoom)" + ($0.tile.map { " \($0.text)" } ?? "")
    }
    let isSet = FileManager.default.fileExists(atPath: bundle.appending(path: marker).path)
    if wanted == defaults.string(forKey: "finderIcon"), isSet == (wanted != nil) { return }
    NSApp.applicationIconImage = image
    if NSWorkspace.shared.setIcon(image, forFile: bundle.path) { defaults.set(wanted, forKey: "finderIcon") }
  }
}
