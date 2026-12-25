import AppKit
import SwiftUI

/// A display as the window sees it.
struct Display: Equatable, Identifiable {
  /// Stays the same when the display is unplugged and comes back, or the Mac restarts.
  let id: String
  let name: String
  let frame: CGRect
  /// Without the menu bar and the Dock.
  let area: CGRect

  @MainActor static func connected() -> [Display] { NSScreen.screens.compactMap(Display.init) }
}

extension Display {
  @MainActor init?(_ screen: NSScreen) {
    guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
      let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue()
    else { return nil }
    id = CFUUIDCreateString(nil, uuid) as String
    (name, frame, area) = (screen.localizedName, screen.frame, screen.visibleFrame)
  }
}

/// The display the owner tied the window to. The name is kept to say which one is missing.
struct DisplayLock: Codable, Equatable {
  let id: String
  let name: String
}

extension HuddleStore {
  /// What can be chosen, the locked one also while it is not connected.
  var displayChoices: [(lock: DisplayLock?, title: String)] {
    let connected = displays.map { (lock: Optional(DisplayLock(id: $0.id, name: $0.name)), title: $0.name) }
    let missing = displayLock.flatMap { lock in
      displays.contains { $0.id == lock.id } ? nil : (lock: Optional(lock), title: "\(lock.name) (ไม่ได้ต่ออยู่)")
    }
    return [(nil, "จอที่ลากไปไว้")] + connected + [missing].compactMap(\.self)
  }

  /// With one display there is nothing to choose, unless the window is tied to one that is away.
  var canChooseDisplay: Bool { displays.count > 1 || displayLock != nil }
}

struct DisplayPicker: View {
  let store: HuddleStore

  var body: some View {
    if store.canChooseDisplay {
      let choice = Binding { store.displayLock?.id } set: { id in
        store.displayLock = store.displayChoices.first { $0.lock?.id == id }?.lock
      }
      Picker("แสดงที่จอ", selection: choice) {
        ForEach(store.displayChoices, id: \.lock?.id) { Text($0.title).tag($0.lock?.id) }
      }
    }
  }
}
