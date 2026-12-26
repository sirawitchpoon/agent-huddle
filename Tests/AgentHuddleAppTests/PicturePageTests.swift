import AppKit
import HuddleCore
import SwiftUI
import Testing

@testable import AgentHuddleApp

/// Inside `ClickTests`, so that they take turns: they share the main thread, and what is tested is a matter of time.
extension ClickTests {
  /// The picture page, used with real clicks.
  @MainActor @Suite struct PicturePageTests {
    private let folder: ImageFolder
    init() throws { folder = try ImageFolder() }

    private let one = SessionID(raw: "one")
    private let blue = TilePalette.presets[0].color
    private let sky = TilePalette.presets[1].color

    private func session(_ id: String, _ avatar: AvatarRef = .initials("XX"), owner: PictureOwner? = nil) -> Session {
      Session(
        id: SessionID(raw: id), kind: .terminal, title: "Session \(id)", cwd: "/x/shop", projectRoot: "/x/shop",
        state: .working, avatar: avatar, pictureOwner: owner)
    }

    /// Opens the page of session "one".
    private func open(
      _ sessions: [Session], library: [URL] = [], mode: HuddleStore.Mode = .panel, roomHeight: CGFloat = 860
    ) async -> Screen {
      let screen = Screen(requests: [], mode: mode)
      await screen.settle(0.3)
      var next = screen.store.snapshot
      next.sessions = sessions
      next.library = library.map { LibraryPicture(name: $0.deletingPathExtension().lastPathComponent, url: $0) }
      screen.store.roomHeight = roomHeight
      screen.store.apply(next)
      screen.store.route = .picture(one)
      // The pictures of the library are read in the background.
      for file in library { await PictureCache.load(file) }
      await screen.settle(0.5)
      return screen
    }

    /// The pictures themselves are the way here, and to a session that rests.
    @Test func picturesInTheListAnswerClicks() async throws {
      var resting = session("two")
      resting.state = .idle
      let screen = await open([session("one"), resting])
      screen.store.route = .home
      await screen.settle(0.3)
      try screen.click("เปลี่ยนรูปของ Session one")
      await screen.settle(0.2)
      #expect(screen.store.route == .picture(one))
      screen.store.route = .home
      await screen.settle(0.3)
      try screen.click("Session two")
      await screen.settle(0.2)
      #expect(screen.store.route == .session(resting.id))
    }

    @Test func aCutOutFromTheLibraryIsSavedInTheChosenColour() async throws {
      let file = try folder.mark("logo")
      let screen = await open([session("one")], library: [try folder.mark("first", 0x00AA55), file])
      try screen.click("logo")
      await screen.settle(0.3)
      try screen.click("ม่วง")
      await screen.settle(0.2)
      try screen.click("บันทึก")
      await screen.settle(0.3)
      #expect(await screen.broker.pictures == [
        .init(picture: Picture(url: file, tile: TileColor(hex: 0x7C3AED)), owner: .session(one)),
      ])
      #expect(screen.store.route == .home)
    }

    /// Another room of the same project shows blue, so this one starts with the next colour.
    @Test func aNewCutOutGetsAColourNoOtherSessionShows() async throws {
      let file = try folder.mark("logo")
      let taken = AvatarRef.picture(Picture(url: file, tile: blue))
      let screen = await open([session("one"), session("two", taken, owner: .session(SessionID(raw: "two")))], library: [file])
      try screen.click("logo")
      await screen.settle(0.3)
      try screen.click("บันทึก")
      await screen.settle(0.3)
      #expect(await screen.broker.pictures.map(\.picture?.tile) == [sky])
    }

    @Test func aPhotoHasNoColours() async throws {
      let photo = try folder.image("photo", .jpeg) { context in
        context.setFillColor(NSColor(hex: 0x336699).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
      }
      let screen = await open([session("one")], library: [try folder.mark("logo"), photo])
      try screen.click("logo")
      await screen.settle(0.3)
      _ = try screen.centre(of: "น้ำเงิน")
      try screen.click("photo")
      await screen.settle(0.3)
      #expect(throws: Screen.NotFound.self) { try screen.centre(of: "น้ำเงิน") }
      try screen.click("บันทึก")
      await screen.settle(0.3)
      #expect(await screen.broker.pictures == [.init(picture: Picture(url: photo), owner: .session(one))])
    }

    /// The panel belongs to the system and would stay hidden, because this app is never the active one.
    @Test func anyColourCanBePickedInTheColourPanel() async throws {
      let picture = Picture(url: try folder.mark("logo"), tile: blue)
      let screen = await open([session("one", .picture(picture), owner: .session(one))], mode: .hidden)
      screen.store.setBarOpen(true)
      screen.store.route = .picture(one)
      await screen.settle(0.5)
      let panel = NSColorPanel.shared
      panel.alphaValue = 0.01
      panel.ignoresMouseEvents = true
      panel.level = .behindEverything
      try screen.click("สีอื่น", role: .colorWell)
      await screen.settle(0.5)
      let shown = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
      #expect(shown.contains { $0[kCGWindowNumber as String] as? Int == panel.windowNumber })
      screen.store.clickedElsewhere()
      panel.color = NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1)
      await screen.settle(0.3)
      #expect(screen.store.route == .picture(one))
      try screen.click("บันทึก")
      await screen.settle(0.3)
      #expect(await screen.broker.pictures.map(\.picture?.tile) == [TileColor(hex: 0x336699)])
      #expect(!panel.isVisible)
    }

    /// A cut-out from before there were colours keeps its look until the owner picks one.
    @Test func aSavedCutOutGetsAColourOnlyWhenOneIsPicked() async throws {
      let old = Picture(url: try folder.mark("old"), crop: AvatarCrop(centerX: 0.4, zoom: 2))
      let screen = await open([session("one", .picture(old), owner: .session(one))])
      try screen.click("บันทึก")
      await screen.settle(0.3)
      #expect(await screen.broker.pictures.map(\.picture) == [old])
      screen.store.route = .picture(one)
      await screen.settle(0.4)
      try screen.click("เขียว")
      await screen.settle(0.2)
      try screen.click("บันทึก")
      await screen.settle(0.3)
      // The old crop was about the whole file, so the artwork starts from its fitted size.
      #expect(await screen.broker.pictures.last?.picture == Picture(url: old.url, tile: TileColor(hex: 0x16A34A)))
    }

    @Test func thePictureIsPlacedByDraggingIt() async throws {
      let picture = Picture(url: try folder.mark("logo"), crop: AvatarCrop(zoom: 2), tile: blue)
      let screen = await open([session("one", .picture(picture), owner: .session(one))])
      try screen.drag(from: "ตัวอย่างรูป", by: CGSize(width: 20, height: 10))
      await screen.settle(0.2)
      try screen.click("บันทึก")
      await screen.settle(0.3)
      let crop = try #require(await screen.broker.pictures.last?.picture?.crop)
      // The artwork follows the pointer, so the middle of the frame shows what was further left and further up.
      #expect(crop.centerX < 0.5 && crop.centerY > 0.5 && crop.zoom == 2)
    }

    /// This room has a picture of its own, which would hide the one of the project.
    @Test func savingForTheProjectTakesTheRoomsOwnPictureAway() async throws {
      let picture = Picture(url: try folder.mark("logo"), tile: blue)
      let screen = await open([session("one", .picture(picture), owner: .session(one))])
      try screen.click("ห้องนี้ และห้องอื่นใน shop ที่ยังไม่มีรูป", role: .radioButton)
      await screen.settle(0.2)
      try screen.click("บันทึก")
      await screen.settle(0.3)
      #expect(await screen.broker.pictures == [
        .init(picture: picture, owner: .project("/x/shop")), .init(picture: nil, owner: .session(one)),
      ])
    }

    @Test func aPictureCanBeForEveryProjectWithoutOne() async throws {
      let picture = Picture(url: try folder.mark("logo"), tile: blue)
      let screen = await open([session("one", .picture(picture), owner: .project("/x/shop"))])
      try screen.click("ทุกโปรเจกต์ที่ยังไม่มีรูป", role: .radioButton)
      await screen.settle(0.2)
      try screen.click("บันทึก")
      await screen.settle(0.3)
      #expect(await screen.broker.pictures == [.init(picture: picture, owner: .everyProject)])
    }

    @Test(arguments: [
      (PictureOwner.session(SessionID(raw: "one")), "เอารูปของห้องนี้ออก"), (.project("/x/shop"), "เอารูปของโปรเจกต์ออก"),
    ])
    func whatIsShownCanBeTakenAway(owner: PictureOwner, label: String) async throws {
      let screen = await open([session("one", .picture(Picture(url: try folder.mark("logo"))), owner: owner)])
      try screen.click(label)
      await screen.settle(0.3)
      #expect(await screen.broker.pictures == [.init(picture: nil, owner: owner)])
      #expect(screen.store.route == .home)
    }

    /// The default picture, or that of a folder further up, belongs to neither the room nor the project.
    @Test func aPictureFromElsewhereCannotBeTakenAwayOrSavedAgain() async throws {
      let screen = await open([session("one", .picture(Picture(url: try folder.mark("logo"))))])
      for label in ["เอารูปของห้องนี้ออก", "เอารูปของโปรเจกต์ออก"] {
        #expect(throws: Screen.NotFound.self) { try screen.centre(of: label) }
      }
      try screen.click("บันทึก")
      await screen.settle(0.2)
      #expect(await screen.broker.pictures.isEmpty)
    }

    @Test func aPictureThatCannotBeSavedLeavesThePageOpen() async throws {
      let screen = await open([session("one")], library: [try folder.mark("logo")])
      await screen.broker.refusePictures()
      try screen.click("logo")
      await screen.settle(0.3)
      try screen.click("บันทึก")
      await screen.settle(0.3)
      #expect(screen.store.route == .picture(one) && screen.store.notice != nil)
    }

    /// The picture that was tried on goes away with its file, and the one from before comes back.
    @Test func aPictureCanBeRemovedFromTheLibrary() async throws {
      let old = Picture(url: try folder.mark("old"), tile: blue)
      let file = try folder.mark("logo", 0x00AA55)
      let screen = await open([session("one", .picture(old), owner: .session(one))], library: [file])
      try screen.click("logo")
      await screen.settle(0.3)
      try screen.choose("ลบออกจากคลัง", fromMenuOf: "logo")
      await screen.settle(0.3)
      #expect(await screen.broker.removed == [file])
      try screen.click("บันทึก")
      await screen.settle(0.3)
      #expect(await screen.broker.pictures.map(\.picture) == [old])
    }

    /// One bad file among several must not cost the others.
    @Test func theLastUsableFileIsTheOneToShow() async throws {
      let files = ["a.png", "b.png", "notes.txt"].map { folder.url.appending(path: $0) }
      let screen = Screen(requests: [])
      #expect(await screen.store.addToLibrary(files) == files[1])
      #expect(await screen.broker.library == Array(files.prefix(2)))
      #expect(screen.store.notice?.contains("notes.txt") == true)
      #expect(await screen.store.addToLibrary([files[2]]) == nil)
    }

    /// With many pictures the page is taller than the window, and its button has to stay in reach.
    @Test(arguments: [HuddleStore.Mode.panel, .strip]) func aTallPageScrollsToItsButton(mode: HuddleStore.Mode) async throws {
      let file = try folder.mark("logo")
      let many = try (0..<60).map { index in
        let copy = folder.url.appending(path: "copy \(index).png")
        try FileManager.default.copyItem(at: file, to: copy)
        return copy
      }
      let screen = await open([session("one")], library: [file] + many, mode: mode, roomHeight: 420)
      try screen.click("logo")
      await screen.settle(0.3)
      try screen.scrollTextToEnd()
      await screen.settle(0.3)
      try screen.click("บันทึก")
      await screen.settle(0.3)
      #expect(await screen.broker.pictures == [.init(picture: Picture(url: file, tile: blue), owner: .session(one))])
    }
  }
}
