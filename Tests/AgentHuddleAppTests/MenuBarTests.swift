import AppKit
import HuddleCore
import SwiftUI
import Testing

@testable import AgentHuddleApp

@MainActor @Suite(.serialized)
struct MenuBarTests {
  /// A 1440 x 900 display whose menu bar is 30 high.
  private let area = CGRect(x: 0, y: 0, width: 1440, height: 870)
  private let size = CGSize(width: 348, height: 500)

  /// Without the clear room for the shadow.
  private func visible(_ frame: CGRect) -> CGRect { frame.insetBy(dx: Glass.bleed, dy: Glass.bleed) }

  @Test func thePanelHangsUnderTheIcon() {
    let icon = CGRect(x: 1000, y: 870, width: 40, height: 30)
    let frame = WindowController.frame(size: size, in: area, mode: .hidden, saved: nil, icon: icon)
    #expect(frame.midX == icon.midX && frame.maxY == 866 + Glass.bleed && frame.size == size)
  }

  @Test(arguments: [0, 1400] as [CGFloat]) func thePanelStaysOnTheDisplay(x: CGFloat) {
    let icon = CGRect(x: x, y: 870, width: 40, height: 30)
    let frame = WindowController.frame(size: size, in: area, mode: .hidden, saved: nil, icon: icon)
    #expect(area.contains(visible(frame)))
  }

  /// The menu bar can be too full for the icon. The panel then opens where the floating one starts.
  @Test func withoutAnIconThePanelOpensInTheCorner() {
    let frame = WindowController.frame(size: size, in: area, mode: .hidden, saved: nil, icon: nil)
    #expect(visible(frame).maxX == area.maxX - 16 && area.contains(visible(frame)))
  }

  @Test func theFloatingPanelKeepsItsPlace() {
    let frame = WindowController.frame(size: size, in: area, mode: .panel, saved: CGPoint(x: 700, y: 600), icon: nil)
    #expect(visible(frame).maxX == 700 && visible(frame).maxY == 600)
  }

  /// The real window under a stand-in icon.
  @Test func thePanelFollowsTheIconAndLocksWhenItMoves() async throws {
    let display = try #require(NSScreen.main).visibleFrame
    var icon = CGRect(x: display.midX, y: display.maxY, width: 40, height: 24)
    let store = HuddleStore(broker: RecordingBroker([.bash("one", "make build")]))
    store.mode = .hidden
    let controller = WindowController(store: store) { icon }
    controller.window.keepOutOfTheWay()
    store.onChange = { controller.refresh() }
    let following = Task { await store.follow() }
    defer {
      following.cancel()
      controller.window.orderOut(nil)
    }
    controller.refresh()
    #expect(!controller.window.isVisible)
    store.iconClicked()
    try await Task.sleep(for: .seconds(0.4))
    #expect(controller.window.isVisible && abs(controller.window.frame.midX - icon.midX) <= 1)

    let before = store.windowTop
    icon.origin.x -= 60
    controller.refresh()
    #expect(abs(controller.window.frame.midX - icon.midX) <= 1 && store.windowTop != before)

    // Moved by something else, such as a window manager.
    let placed = store.windowTop
    controller.window.setFrameOrigin(CGPoint(x: controller.window.frame.minX - 100, y: controller.window.frame.minY))
    try await Task.sleep(for: .seconds(0.1))
    #expect(store.windowTop != placed)

    store.iconClicked()
    #expect(!controller.window.isVisible)
  }

  /// The real window, on a display that is played by the two halves of the one we have.
  @MainActor private final class Halves {
    let left: Display, right: Display
    let store = HuddleStore(broker: RecordingBroker([.bash("one", "make build")]))
    var connected: [Display]
    var isDragging = false
    private(set) var controller: WindowController!
    private var following: Task<Void, Never>?

    init(mode: HuddleStore.Mode = .strip) async throws {
      let whole = try #require(NSScreen.main).visibleFrame
      let (one, two) = whole.divided(atDistance: whole.width / 2, from: .minXEdge)
      left = Display(id: "left", name: "Left", frame: one, area: one)
      right = Display(id: "right", name: "Right", frame: two, area: two)
      connected = [left, right]
      Self.forget()
      store.displayLock = nil
      store.mode = mode
      controller = WindowController(store: store, displays: { [unowned self] in connected }, isDragging: { [unowned self] in isDragging }) { nil }
      controller.window.keepOutOfTheWay()
      store.onChange = { [weak self] in self?.controller.refresh() }
      following = Task { [store] in await store.follow() }
      controller.refresh()
      try await Task.sleep(for: .seconds(0.4))
    }

    isolated deinit {
      following?.cancel()
      controller.window.orderOut(nil)
      store.displayLock = nil
      Self.forget()
    }

    /// Places that an earlier test left behind.
    private static func forget() {
      for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("anchor.") {
        UserDefaults.standard.removeObject(forKey: key)
      }
    }

    var middle: CGPoint { CGPoint(x: controller.window.frame.midX, y: controller.window.frame.maxY - 20) }
    func lock(_ display: Display?) { store.displayLock = display.map { DisplayLock(id: $0.id, name: $0.name) } }
    func move(x: CGFloat, y: CGFloat = 0) async throws {
      let old = controller.window.frame.origin
      controller.window.setFrameOrigin(CGPoint(x: old.x + x, y: old.y + y))
      try await Task.sleep(for: .seconds(0.3))
    }
  }

  @Test(arguments: [HuddleStore.Mode.strip, .panel]) func aLockedWindowStaysOnItsDisplay(mode: HuddleStore.Mode) async throws {
    let halves = try await Halves(mode: mode)
    halves.lock(halves.left)
    #expect(halves.left.frame.contains(halves.middle))
    halves.lock(halves.right)
    #expect(halves.right.frame.contains(halves.middle))
    // Dragged away, it comes back.
    try await halves.move(x: -halves.left.frame.width)
    #expect(halves.right.frame.contains(halves.middle))
    // Free again, it goes where it is put.
    halves.lock(nil)
    try await halves.move(x: halves.left.frame.midX - halves.middle.x)
    #expect(halves.left.frame.contains(halves.middle))
  }

  /// Its top right corner is still on its display, and nearly all the rest of it is not.
  @Test func aLockedWindowThatHangsOverTheEdgeComesBackToo() async throws {
    let halves = try await Halves(mode: .panel)
    halves.lock(halves.right)
    let edge = halves.right.frame.minX
    try await halves.move(x: edge + 40 - (halves.controller.window.frame.maxX - Glass.bleed))
    #expect(halves.controller.window.frame.minX + Glass.bleed >= edge)
  }

  /// A session has something new while the owner is still dragging.
  @Test func newsDoesNotPullTheWindowOutOfADrag() async throws {
    let halves = try await Halves()
    halves.lock(halves.right)
    halves.isDragging = true
    try await halves.move(x: -halves.left.frame.width)
    let dragged = halves.middle
    halves.store.onChange?()
    #expect(halves.middle == dragged && halves.left.frame.contains(dragged))
    halves.isDragging = false
    try await Task.sleep(for: .seconds(0.3))
    #expect(halves.right.frame.contains(halves.middle))
  }

  /// macOS moves the window when its display goes, and may do so before it tells about the displays.
  @Test func aMoveByMacOSDoesNotReplaceThePlaceOnTheDisplayThatLeft() async throws {
    let halves = try await Halves()
    halves.lock(halves.right)
    try await halves.move(x: 0, y: -60)
    let place = halves.middle
    halves.connected = [halves.left]
    try await halves.move(x: 30, y: -90)
    halves.controller.refresh()
    halves.connected = [halves.left, halves.right]
    halves.controller.refresh()
    #expect(abs(halves.middle.x - place.x) <= 1 && abs(halves.middle.y - place.y) <= 1)
  }

  @Test func aLockedWindowRemembersItsPlaceOnEachDisplay() async throws {
    let halves = try await Halves()
    halves.lock(halves.right)
    try await halves.move(x: 0, y: -60)
    let place = halves.middle
    halves.lock(halves.left)
    #expect(halves.left.frame.contains(halves.middle))
    halves.lock(halves.right)
    #expect(abs(halves.middle.x - place.x) <= 1 && abs(halves.middle.y - place.y) <= 1)
  }

  /// The lock is kept while the display is away, and the menu says which one is missing.
  @Test func theWindowMovesOverWhileItsDisplayIsAwayAndComesBack() async throws {
    let halves = try await Halves()
    halves.lock(halves.right)
    halves.connected = [halves.left]
    halves.controller.refresh()
    #expect(halves.left.frame.contains(halves.middle))
    #expect(halves.store.displayChoices.map(\.title) == ["จอที่ลากไปไว้", "Left", "Right (ไม่ได้ต่ออยู่)"])
    halves.connected = [halves.left, halves.right]
    halves.controller.refresh()
    #expect(halves.right.frame.contains(halves.middle))
  }

  @Test func theLockSurvivesARestartAndOneDisplayOffersNoChoice() async throws {
    let halves = try await Halves()
    #expect(halves.store.canChooseDisplay)
    halves.lock(halves.right)
    #expect(HuddleStore(broker: RecordingBroker([])).displayLock?.id == "right")
    halves.lock(nil)
    #expect(HuddleStore(broker: RecordingBroker([])).displayLock == nil)
    halves.connected = [halves.left]
    halves.controller.refresh()
    #expect(!halves.store.canChooseDisplay)
  }

  /// The empty room beside the bar may hang over the edge of the display, what shows may not.
  @Test(arguments: [false, true]) func theStripReachesTheSides(cardOpen: Bool) {
    let window = CGSize(width: 900, height: 300)
    let slack = StripView.slack(window: window.width, cardOpen: cardOpen)
    for x in [area.minX, area.maxX] {
      let frame = WindowController.frame(
        size: window, in: area, mode: .strip, saved: CGPoint(x: x, y: 800), icon: nil, slack: slack)
      let shows = visible(frame).insetBy(dx: slack.side, dy: 0)
      #expect(x == area.minX ? shows.minX == area.minX : shows.maxX == area.maxX)
    }
    // With a small bar the card is the widest thing, and it has to stay on the display.
    #expect(StripView.slack(window: Theme.dropWidth + 2 * Glass.bleed + 20, cardOpen: true).side == 10)
  }

  /// The empty room under the bar is as high as the clamp believes. The reader is a few points lower than the bar.
  @Test func theStripReachesTheBottom() throws {
    let host = NSHostingView(rootView: StripView(store: HuddleStore(broker: RecordingBroker([]))))
    host.frame.size = host.fittingSize
    host.layoutSubtreeIfNeeded()
    let reader = try #require(Screen.reader(in: host))
    let below = host.bounds.maxY - reader.convert(reader.bounds, to: host).maxY - Glass.bleed
    #expect(abs(below - StripView.slack(window: host.bounds.width, cardOpen: false).bottom) < 6)
  }

  @Test func aStripThatIsTooWideKeepsItsLeftEnd() {
    let frame = WindowController.frame(
      size: CGSize(width: 2000, height: 100), in: area, mode: .strip, saved: nil, icon: nil, slack: (60, 60))
    #expect(visible(frame).minX + 60 == area.minX)
  }

  /// AppKit used to push the window down, because its clear edge lies under the menu bar.
  @Test func theWindowGoesWhereItIsPut() throws {
    let window = FloatingWindow()
    window.keepOutOfTheWay()
    // AppKit leaves a window alone until it is on screen.
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    let top = try #require(NSScreen.main).visibleFrame.maxY
    let frame = CGRect(x: 100, y: top - 90, width: 200, height: 100)
    window.setFrame(frame, display: true)
    #expect(window.frame == frame)
  }

  private func picture(in folder: URL) throws -> URL {
    // Left half black, right half white, twice as wide as high.
    let bitmap = try #require(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let black = NSColor(deviceRed: 0, green: 0, blue: 0, alpha: 1)
    let white = NSColor(deviceRed: 1, green: 1, blue: 1, alpha: 1)
    for x in 0..<200 { for y in 0..<100 { bitmap.setColor(x < 100 ? black : white, atX: x, y: y) } }
    let file = folder.appending(path: "\(UUID().uuidString).png")
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try png.write(to: file)
    return file
  }

  private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ah-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  /// Four cards with a gap between them, in one colour that macOS can turn into white or red.
  @Test func theMarkInTheMenuBarIsFourCards() throws {
    let glyph = HuddleMark.glyph(size: 18)
    #expect(glyph.isTemplate && glyph.size == CGSize(width: 18, height: 18))
    let pixels = try #require(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 90, pixelsHigh: 90, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: pixels)
    glyph.draw(in: CGRect(x: 0, y: 0, width: 90, height: 90))
    NSGraphicsContext.restoreGraphicsState()
    // Counts the areas that hang together.
    var left = Set((0..<8100).filter { (pixels.colorAt(x: $0 % 90, y: $0 / 90)?.alphaComponent ?? 0) > 0.5 })
    var sizes: [Int] = []
    while let start = left.popFirst() {
      var (open, size) = ([start], 0)
      while let at = open.popLast() {
        size += 1
        for next in [at - 1, at + 1, at - 90, at + 90] where left.remove(next) != nil { open.append(next) }
      }
      sizes.append(size)
    }
    #expect(sizes.count == 4 && sizes.allSatisfy { $0 > 900 }, "\(sizes)")
  }

  @Test func theIconShowsTheChosenPartOfThePicture() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = try picture(in: folder)
    func middle(_ centerX: Double) throws -> CGFloat {
      let image = try #require(AppLook(picture: Picture(url: file, crop: AvatarCrop(centerX: centerX))).image(size: 18))
      let data = try #require(image.tiffRepresentation)
      let bitmap = try #require(NSBitmapImageRep(data: data))
      let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
      return try #require(color).redComponent
    }
    #expect(try middle(0.2) < 0.1)
    #expect(try middle(0.8) > 0.9)
    #expect(AppLook(picture: Picture(url: folder.appending(path: "gone.png"))).image(size: 18) == nil)
  }

  @Test func theBundleGetsThePictureAndCanGiveItBack() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let bundle = folder.appending(path: "Test.app")
    try FileManager.default.createDirectory(at: bundle.appending(path: "Contents"), withIntermediateDirectories: true)
    let defaults = try #require(UserDefaults(suiteName: "ah-test-\(UUID().uuidString)"))
    let marker = bundle.appending(path: "Icon\r").path
    FinderIcon.apply(AppLook(picture: Picture(url: try picture(in: folder))), to: bundle, defaults: defaults)
    #expect(FileManager.default.fileExists(atPath: marker))
    FinderIcon.apply(AppLook(), to: bundle, defaults: defaults)
    #expect(!FileManager.default.fileExists(atPath: marker))

    // A picture that is gone counts as none, and is not tried again with every snapshot.
    let lost = AppLook(picture: Picture(url: folder.appending(path: "gone.png")))
    FinderIcon.apply(lost, to: bundle, defaults: defaults)
    #expect(!FileManager.default.fileExists(atPath: marker) && defaults.string(forKey: "finderIcon") == nil)
  }
}

@Suite struct UsageTextTests {
  private let bangkok = TimeZone(identifier: "Asia/Bangkok")!
  private func date(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

  /// Minutes under ten used to lose their zero.
  @Test(arguments: [("2026-12-25T09:00:00Z", "16:00 น."), ("2026-12-25T02:05:00Z", "09:05 น."), ("2026-12-25T06:50:00Z", "13:50 น.")])
  func timesOfToday(utc: String, shown: String) {
    #expect(UsageText.when(date(utc), now: date("2026-12-25T03:00:00Z"), timeZone: bangkok) == shown)
  }

  @Test func anotherDayIsNamed() {
    let text = UsageText.when(date("2026-12-27T09:00:00Z"), now: date("2026-12-25T03:00:00Z"), timeZone: bangkok)
    #expect(text.hasSuffix("16:00 น.") && text.contains("27") && text.contains("ธ.ค."))
  }

  @Test func onlyOldFiguresSaySo() {
    let usage = PlanUsage(at: date("2026-12-25T03:00:00Z"), limits: [])
    #expect(UsageText.age(of: usage, at: date("2026-12-25T03:29:00Z")) == nil)
    #expect(UsageText.age(of: usage, at: date("2026-12-25T03:31:00Z"))?.hasPrefix("ตัวเลขเมื่อ") == true)
  }
}

@Suite struct DockMathTests {
  private let widths = Array(repeating: CGFloat(50), count: 9)

  @Test func atRestEverythingIsInPlace() {
    let math = DockMath(widths: widths, pointer: 220, lift: 0)
    #expect(math.slots.map(\.x) == (0..<9).map { CGFloat($0) * 50 + 25 })
    #expect(math.slots.allSatisfy { $0.scale == 1 } && math.left == 0 && math.right == 450)
  }

  /// The picture under the pointer must not slide away from it.
  @Test(arguments: [1, 25, 49, 220, 449] as [CGFloat]) func theSpotUnderThePointerStays(pointer: CGFloat) throws {
    let math = DockMath(widths: widths, pointer: pointer, lift: 1)
    let index = Int(pointer / 50)
    let slot = math.slots[index]
    let inside = (pointer - CGFloat(index) * 50 - 25) * slot.scale
    #expect(abs(slot.x + inside - pointer) < 0.001)
  }

  @Test func thePictureUnderThePointerIsTheLargest() {
    let scales = DockMath(widths: widths, pointer: 225, lift: 1).slots.map(\.scale)
    #expect(scales.max() == scales[4] && abs(scales[4] - 1.6) < 0.001)
    #expect(scales[3] == scales[5] && scales[3] < scales[4] && scales[0] == 1)
  }

  @Test(arguments: [0, 100, 225, 450] as [CGFloat]) func picturesNeverOverlapOrLeaveTheirRoom(pointer: CGFloat) {
    let math = DockMath(widths: widths, pointer: pointer, lift: 1)
    for (one, next) in zip(math.slots, math.slots.dropFirst()) {
      #expect(abs(next.x - one.x - 25 * (one.scale + next.scale)) < 0.001)
    }
    #expect(math.left >= -60 && math.right <= 510)
  }

  @Test func anEmptyBarIsFine() {
    let math = DockMath(widths: [], pointer: 10, lift: 1)
    #expect(math.slots.isEmpty && math.left == 0 && math.right == 0)
  }
}
