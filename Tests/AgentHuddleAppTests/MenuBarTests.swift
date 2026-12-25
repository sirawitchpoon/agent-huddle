import AppKit
import HuddleCore
import Testing

@testable import AgentHuddleApp

@MainActor @Suite(.serialized)
struct MenuBarTests {
  /// A 1440 x 900 display whose menu bar is 30 high.
  private let area = CGRect(x: 0, y: 0, width: 1440, height: 870)
  private let size = CGSize(width: 348, height: 500)

  @Test func thePanelHangsUnderTheIcon() {
    let icon = CGRect(x: 1000, y: 870, width: 40, height: 30)
    let frame = WindowController.frame(size: size, in: area, mode: .hidden, saved: nil, icon: icon)
    #expect(frame.midX == icon.midX && frame.maxY == 866 && frame.size == size)
  }

  @Test(arguments: [0, 1400] as [CGFloat]) func thePanelStaysOnTheDisplay(x: CGFloat) {
    let icon = CGRect(x: x, y: 870, width: 40, height: 30)
    let frame = WindowController.frame(size: size, in: area, mode: .hidden, saved: nil, icon: icon)
    #expect(area.contains(frame))
  }

  /// The menu bar can be too full for the icon. The panel then opens where the floating one starts.
  @Test func withoutAnIconThePanelOpensInTheCorner() {
    let frame = WindowController.frame(size: size, in: area, mode: .hidden, saved: nil, icon: nil)
    #expect(frame.maxX == area.maxX - 16 && area.contains(frame))
  }

  @Test func theFloatingPanelKeepsItsPlace() {
    let frame = WindowController.frame(size: size, in: area, mode: .panel, saved: CGPoint(x: 700, y: 600), icon: nil)
    #expect(frame.maxX == 700 && frame.maxY == 600)
  }

  /// The real window under a stand-in icon.
  @Test func thePanelFollowsTheIconAndLocksWhenItMoves() async throws {
    let display = try #require(NSScreen.main).visibleFrame
    var icon = CGRect(x: display.midX, y: display.maxY, width: 40, height: 24)
    let store = HuddleStore(broker: RecordingBroker([.bash("one", "make build")]))
    store.mode = .hidden
    let controller = WindowController(store: store) { icon }
    controller.window.alphaValue = 0.01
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

  @Test func theIconShowsTheChosenPartOfThePicture() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = try picture(in: folder)
    func middle(_ centerX: Double) throws -> CGFloat {
      let image = try #require(AppLook(picture: file, crop: AvatarCrop(centerX: centerX)).image(size: 18))
      let data = try #require(image.tiffRepresentation)
      let bitmap = try #require(NSBitmapImageRep(data: data))
      let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
      return try #require(color).redComponent
    }
    #expect(try middle(0.2) < 0.1)
    #expect(try middle(0.8) > 0.9)
    #expect(AppLook(picture: folder.appending(path: "gone.png")).image(size: 18) == nil)
  }

  @Test func theBundleGetsThePictureAndCanGiveItBack() throws {
    let folder = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let bundle = folder.appending(path: "Test.app")
    try FileManager.default.createDirectory(at: bundle.appending(path: "Contents"), withIntermediateDirectories: true)
    let defaults = try #require(UserDefaults(suiteName: "ah-test-\(UUID().uuidString)"))
    let marker = bundle.appending(path: "Icon\r").path
    FinderIcon.apply(AppLook(picture: try picture(in: folder)), to: bundle, defaults: defaults)
    #expect(FileManager.default.fileExists(atPath: marker))
    FinderIcon.apply(AppLook(), to: bundle, defaults: defaults)
    #expect(!FileManager.default.fileExists(atPath: marker))

    // A picture that is gone counts as none, and is not tried again with every snapshot.
    let lost = AppLook(picture: folder.appending(path: "gone.png"))
    FinderIcon.apply(lost, to: bundle, defaults: defaults)
    #expect(!FileManager.default.fileExists(atPath: marker) && defaults.string(forKey: "finderIcon") == nil)
  }
}
