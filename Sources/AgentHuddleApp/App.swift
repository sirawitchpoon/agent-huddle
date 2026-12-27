import AppKit
import HuddleBroker
import HuddleCore

@main
enum Main {
  @MainActor static func main() {
    let arguments = CommandLine.arguments
    if let index = arguments.firstIndex(of: "--render"), arguments.indices.contains(index + 1) {
      return Renderer.run(into: URL(filePath: arguments[index + 1]))
    }
    let app = NSApplication.shared
    let delegate = AppDelegate(demo: arguments.contains("--demo"))
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private let demo: Bool
  private var broker: Broker?
  private var store: HuddleStore!
  private var windowController: WindowController!
  private var statusIcon: StatusIcon!
  private var controlRoom: ControlRoomWindow!
  private var terminator: DispatchSourceSignal?

  init(demo: Bool) { self.demo = demo }

  func applicationDidFinishLaunching(_ notification: Notification) {
    if demo {
      store = HuddleStore(broker: DemoBroker(Demo.snapshot))
    } else {
      let broker = Broker()
      self.broker = broker
      store = HuddleStore(broker: broker)
      Task {
        do {
          let hook = Bundle.main.bundleURL.appending(path: "Contents/Helpers/huddle-hook")
          if FileManager.default.fileExists(atPath: hook.path) { try installHookProgram(from: hook) }
          try await broker.start()
        } catch { showStartFailure(error) }
      }
    }
    NSApp.mainMenu = mainMenu()
    quitOnSignal()
    controlRoom = ControlRoomWindow(store: store)
    let icon = StatusIcon(store: store, quit: { [weak self] in self?.quit() })
    statusIcon = icon
    windowController = WindowController(store: store) { [weak icon] in icon?.frame }
    icon.onMove = { [weak self] in self?.windowController.refresh() }
    store.onChange = { [weak self] in self?.refresh() }
    store.onShowRoom = { [weak self] in self?.controlRoom.bringToFront() }
    refresh()
    Task { await store.follow() }
  }

  /// Opening the app again is the way back when the menu bar is too full to show the icon. A click in the Dock, where the
  /// app is only while the control room is open, means that window.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if store.roomOpen { controlRoom.bringToFront() }
    if !store.roomOpen || statusIcon.frame == nil { store.setBarOpen(true) }
    return false
  }

  @objc private func quitChosen() { quit() }

  /// Gives open requests back to Claude and ends the app. `terminate` alone would hang when it is called from the main
  /// queue: it then waits for `stop()`, which needs that same queue.
  private func quit() {
    Task {
      await broker?.stop()
      broker = nil
      NSApp.terminate(nil)
    }
  }

  /// For a logout or a shutdown, which do not come through `quit()`.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let broker else { return .terminateNow }
    Task {
      await broker.stop()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  private func refresh() {
    statusIcon.refresh()
    windowController.refresh()
    controlRoom.refresh()
    // Before the first snapshot the look is only the standard one, not the owner's.
    if !demo, store.snapshot.revision > 0 { FinderIcon.apply(store.snapshot.look) }
  }

  /// Visible only while the control room is open, but Command-V in a text field works only through a menu.
  private func mainMenu() -> NSMenu {
    let app = NSMenu()
    app.addItem(withTitle: "ซ่อน", action: #selector(NSApplication.hide), keyEquivalent: "h")
    app.addItem(withTitle: "ออก", action: #selector(quitChosen), keyEquivalent: "q").target = self
    let window = NSMenu(title: "Window")
    window.addItem(withTitle: "ปิดหน้าต่าง", action: #selector(NSWindow.performClose), keyEquivalent: "w")
    window.addItem(withTitle: "ย่อหน้าต่าง", action: #selector(NSWindow.performMiniaturize), keyEquivalent: "m")
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
    let main = NSMenu()
    for menu in [app, edit, window] { main.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu }
    return main
  }

  /// `kill` and `scripts/install-app.sh` end the app the same way as Quit.
  private func quitOnSignal() {
    signal(SIGTERM, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.quit() } }
    source.resume()
    terminator = source
  }

  private func showStartFailure(_ error: any Error) {
    let alert = NSAlert()
    alert.messageText = "\(store.snapshot.look.name) เริ่มทำงานไม่ได้"
    alert.informativeText = "\(error)\n\nClaude Code ยังถามและตอบได้ตามปกติ"
    NSApp.activate()
    alert.runModal()
    quit()
  }
}
