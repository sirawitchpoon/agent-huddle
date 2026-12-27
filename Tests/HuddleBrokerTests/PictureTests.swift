import Foundation
import HuddleCore
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import HuddleBroker

extension Picture {
  static let owl = Picture(url: URL(filePath: "/Library/User Pictures/Animals/Owl.heic"))
}

extension Sandbox {
  func picture(_ type: UTType = .png, gray: CGFloat = 0.5, named name: String? = nil) throws -> URL {
    let context = try #require(CGContext(
      data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(gray: gray, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    let file = folder.appending(path: name ?? "in-\(gray).\(type.preferredFilenameExtension!)")
    let target = try #require(CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(target, context.makeImage()!, nil)
    try #require(CGImageDestinationFinalize(target))
    return file
  }

  var savedConfig: AvatarConfig {
    get throws { try JSONDecoder().decode(AvatarConfig.self, from: Data(contentsOf: paths.config)) }
  }
}

@Suite struct AvatarStoreTests {
  let sandbox: Sandbox
  init() throws { sandbox = try Sandbox() }

  private let session = SessionID(raw: "one")
  private func shown(_ store: AvatarStore, _ project: String) -> Picture? {
    store.shown(session, desktopID: nil, projectRoot: project).avatar.picture
  }
  private func owner(_ store: AvatarStore, _ project: String) -> PictureOwner? {
    store.shown(session, desktopID: nil, projectRoot: project).owner
  }

  @Test(arguments: [UTType.png, .gif, .heic, .jpeg]) func importsAndRemembers(type: UTType) throws {
    var store = AvatarStore(paths: sandbox.paths)
    let original = try sandbox.picture(type)
    let bytes = try Data(contentsOf: original)
    try store.set(
      Picture(url: original, crop: AvatarCrop(zoom: 2), tile: TileColor(hex: 0x0F766E)), for: .project("/dev/app"))
    try FileManager.default.removeItem(at: original)
    let picture = try #require(shown(AvatarStore(paths: sandbox.paths), "/dev/app"))
    #expect(try Data(contentsOf: picture.url) == bytes)
    #expect(picture.url.pathExtension == type.preferredFilenameExtension)
    #expect(picture.crop.zoom == 2 && picture.tile == TileColor(hex: 0x0F766E))
  }

  @Test func onlyRealImagesAreAccepted() throws {
    var store = AvatarStore(paths: sandbox.paths)
    let text = sandbox.folder.appending(path: "text.png")
    try "not a picture".write(to: text, atomically: true, encoding: .utf8)
    #expect(throws: AvatarError.notAnImage) { try store.set(Picture(url: text), for: .everyProject) }
    try Data().write(to: text)
    #expect(throws: AvatarError.notAnImage) { try store.set(Picture(url: text), for: .session(session)) }
    #expect(store.shown(session, desktopID: nil, projectRoot: "/dev/my-app").avatar == .initials("MA"))
  }

  @Test func theSamePictureAgainOnlyMovesTheCrop() throws {
    var store = AvatarStore(paths: sandbox.paths)
    try store.set(Picture(url: try sandbox.picture()), for: .project("/dev/app/"))
    let first = try #require(shown(store, "/dev/app"))
    let moved = Picture(url: first.url, crop: AvatarCrop(centerX: 0.1, centerY: 0.9, zoom: 3))
    try store.set(moved, for: .project("/dev/app"))
    #expect(shown(store, "/dev/app") == moved)
    #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.paths.avatars.path).count == 1)
  }

  @Test func theAppKeepsItsNameAndPicture() throws {
    var store = AvatarStore(paths: sandbox.paths)
    #expect(store.look == AppLook())
    try store.set(Picture(url: try sandbox.picture()), for: .project("/dev/app"))
    let picture = Picture(url: try sandbox.picture(gray: 0.7), crop: AvatarCrop(zoom: 2), tile: TileColor(hex: 0x111827))
    try store.set(AppLook(name: "ชื่อใหม่", picture: picture))
    let again = AvatarStore(paths: sandbox.paths)
    #expect(again.look.name == "ชื่อใหม่" && again.look.picture?.crop == picture.crop && again.look.picture?.tile == picture.tile)
    #expect(FileManager.default.fileExists(atPath: try #require(again.look.picture).url.path))
    #expect(shown(again, "/dev/app") != nil)
    try store.set(AppLook())
    #expect(AvatarStore(paths: sandbox.paths).look == AppLook())
  }

  @Test func theAppCanBeRenamedWhenItsPictureIsGone() throws {
    var store = AvatarStore(paths: sandbox.paths)
    try store.set(AppLook(name: "One", picture: Picture(url: try sandbox.picture())))
    let picture = try #require(store.look.picture)
    try FileManager.default.removeItem(at: picture.url)
    try store.set(AppLook(name: "Two", picture: picture))
    #expect(store.look.name == "Two" && store.look.picture == picture)
  }

  @Test func theDefaultPictureCanBeSavedAgainWhenItsFileIsGone() throws {
    var store = AvatarStore(paths: sandbox.paths)
    try store.set(Picture(url: try sandbox.picture()), for: .everyProject)
    let url = try #require(store.defaultPicture?.url)
    try FileManager.default.removeItem(at: url)
    try store.set(Picture(url: url, crop: AvatarCrop(zoom: 2)), for: .everyProject)
    #expect(store.defaultPicture == Picture(url: url, crop: AvatarCrop(zoom: 2)))
  }

  /// The kernel names a folder in /tmp /private/tmp, and Foundation drops that again.
  @Test func aProjectUnderPrivateKeepsItsPicture() throws {
    var store = AvatarStore(paths: sandbox.paths)
    let project = "/private" + sandbox.folder.path.replacing(/^\/private/, with: "")
    try store.set(Picture(url: try sandbox.picture()), for: .project(project))
    let owner = try #require(owner(store, project))
    #expect(shown(store, project) != nil)
    try store.set(nil, for: owner)
    #expect(shown(store, project) == nil)
  }

  @Test func aPictureFromElsewhereIsNotTheProjectsOwn() throws {
    var store = AvatarStore(paths: sandbox.paths)
    let picture = Picture(url: try sandbox.picture())
    try store.set(picture, for: .everyProject)
    try store.set(picture, for: .project("/dev"))
    #expect(owner(store, "/dev") == .project("/dev") && owner(store, "/dev/app") == nil && owner(store, "/other") == nil)
    try store.set(nil, for: .project("/dev"))
    #expect(owner(store, "/dev") == nil && shown(store, "/dev") == store.defaultPicture)
  }

  @Test func clearingFallsBackToTheDefaultAndThenToInitials() throws {
    var store = AvatarStore(paths: sandbox.paths)
    try store.set(Picture(url: try sandbox.picture(gray: 0.2)), for: .everyProject)
    try store.set(Picture(url: try sandbox.picture(gray: 0.8)), for: .project("/dev/my-app"))
    let own = shown(store, "/dev/my-app")
    try store.set(nil, for: .project("/dev/my-app"))
    let fallback = shown(store, "/dev/my-app")
    #expect(own != nil && fallback != nil && own != fallback)
    try store.set(nil, for: .everyProject)
    #expect(store.shown(session, desktopID: nil, projectRoot: "/dev/my-app").avatar == .initials("MA"))
  }

  // MARK: Files of older and of careless writers

  private static let stored = #""crop":{"centerX":0.25,"centerY":0.5,"zoom":3}"#
  private static let gate = #""gateLog":{"path":"~/gate.jsonl","asked":{"decision":"ask"}}"#

  /// The next save writes the whole file again, so what is not read here would be lost for good.
  @Test(arguments: [
    // Written by the version before sessions had pictures.
    #"{"byFolder":{"/dev/app":{"file":"a.png",\#(stored)},"/dev/web":{"file":"w.png",\#(stored)}},"appName":"ชื่อเดิม","appPicture":{"file":"b.png",\#(stored)},"defaultPicture":{"file":"d.png",\#(stored)},\#(gate)}"#,
    // Colours that nobody can use.
    #"{"byFolder":{"/dev/app":{"file":"a.png","tile":"blue",\#(stored)},"/dev/web":{"file":"w.png","tile":7,\#(stored)}},"appName":"ชื่อเดิม","appPicture":{"file":"b.png","tile":{},\#(stored)},"defaultPicture":{"file":"d.png","tile":"",\#(stored)},\#(gate)}"#,
  ])
  func everythingInAnOlderOrDamagedFileSurvivesASave(json: String) throws {
    try json.write(to: sandbox.paths.config, atomically: true, encoding: .utf8)
    var store = AvatarStore(paths: sandbox.paths)
    let crop = AvatarCrop(centerX: 0.25, centerY: 0.5, zoom: 3)
    let expected = AvatarConfig(
      defaultPicture: .init(file: "d.png", crop: crop),
      byFolder: ["/dev/app": .init(file: "a.png", crop: crop), "/dev/web": .init(file: "w.png", crop: crop)],
      appName: "ชื่อเดิม", appPicture: .init(file: "b.png", crop: crop),
      gateLog: GateLogSettings(path: "~/gate.jsonl", asked: ["decision": "ask"]))
    #expect(store.config == expected)

    try store.set(Picture(url: try sandbox.picture(), tile: TileColor(hex: 0x2563EB)), for: .session(session))
    var saved = try sandbox.savedConfig
    #expect(saved.bySession.count == 1 && saved.bySession["one"]?.tile == TileColor(hex: 0x2563EB))
    saved.bySession = [:]
    #expect(saved == expected)
  }

  @Test func aBadColourCostsOnlyThatColour() throws {
    let good = ##"{"file":"g.png","tile":"#0EA5E9",\##(Self.stored)}"##
    let bad = #"{"file":"b.png","tile":"0EA5E9",\#(Self.stored)}"#
    try #"{"byFolder":{},"bySession":{"one":\#(good),"two":\#(bad)}}"#
      .write(to: sandbox.paths.config, atomically: true, encoding: .utf8)
    let config = AvatarStore(paths: sandbox.paths).config
    #expect(config.bySession["one"]?.tile == TileColor(hex: 0x0EA5E9))
    #expect(config.bySession["two"]?.file == "b.png" && config.bySession["two"]?.tile == nil)
  }

  @Test(arguments: [
    (#"["studio","-v",7,null,{"a":1},"a b","studio","user@attic"]"#, ["studio", "user@attic"]), (#""studio""#, []), ("null", []),
  ])
  func aHostThatCannotBeUsedCostsOnlyThatHost(hosts: String, usable: [String]) throws {
    try #"{"byFolder":{"/p":{"file":"a.png",\#(Self.stored)}},"hosts":\#(hosts)}"#
      .write(to: sandbox.paths.config, atomically: true, encoding: .utf8)
    var store = AvatarStore(paths: sandbox.paths)
    #expect(store.config.hosts == usable && store.config.byFolder.count == 1)
    try store.setHost("garage", on: true)
    try store.setHost("garage", on: true)
    #expect(try sandbox.savedConfig.hosts == usable + ["garage"])
    try store.setHost("garage", on: false)
    #expect(try sandbox.savedConfig.hosts == usable && sandbox.savedConfig.byFolder.count == 1)
  }

  /// The owner adds the gate log by hand, also while the app runs.
  @Test func whatWasAddedByHandIsStillThereAfterASave() throws {
    var store = AvatarStore(paths: sandbox.paths)
    try store.set(Picture(url: try sandbox.picture()), for: .project("/p"))
    var edited = try sandbox.savedConfig
    edited.gateLog = GateLogSettings(path: "~/gate.jsonl", asked: ["decision": "ask"])
    try JSONEncoder().encode(edited).write(to: sandbox.paths.config)
    try store.set(nil, for: .everyProject)
    #expect(try sandbox.savedConfig == edited)
  }

  /// A slip of the pen, such as a gate log without `asked`.
  @Test func aFileThatCannotBeReadIsKeptAside() throws {
    let broken = #"{"byFolder":{"/p":{"file":"a.png",\#(Self.stored)}},"gateLog":{"path":"~/gate.jsonl"}}"#
    try broken.write(to: sandbox.paths.config, atomically: true, encoding: .utf8)
    var store = AvatarStore(paths: sandbox.paths)
    try store.set(Picture(url: try sandbox.picture()), for: .session(session))
    try store.set(nil, for: .everyProject)
    let kept = try FileManager.default.contentsOfDirectory(at: sandbox.paths.support, includingPropertiesForKeys: nil)
      .filter { $0.lastPathComponent.hasPrefix("config-unreadable-") }
    #expect(try kept.map { try String(contentsOf: $0, encoding: .utf8) } == [broken])
    #expect(try sandbox.savedConfig.bySession.count == 1)
  }

  // MARK: Rooms

  /// The Desktop file can turn up after the picture was chosen.
  @Test func aRoomFoundLaterKeepsItsPictureAndLeavesNothingBehind() throws {
    var store = AvatarStore(paths: sandbox.paths)
    let picture = Picture(url: try sandbox.picture())
    try store.set(picture, for: .session(session))
    #expect(store.shown(session, desktopID: "local_1", projectRoot: "/p").owner == .session(session))
    try store.set(picture, for: .session(session), desktopID: "local_1")
    #expect(try sandbox.savedConfig.bySession.keys.map(\.self) == ["local_1"])
    // And the other way round, with entries under both.
    try store.set(picture, for: .session(session))
    #expect(try sandbox.savedConfig.bySession.count == 2)
    try store.set(nil, for: .session(session), desktopID: "local_1")
    #expect(try sandbox.savedConfig.bySession.isEmpty)
    #expect(store.shown(session, desktopID: "local_1", projectRoot: "/p").owner == nil)
  }
}

/// Pictures of sessions, seen from outside the broker.
@Suite struct SessionPictureTests {
  let sandbox: Sandbox
  init() throws { sandbox = try Sandbox() }

  private let blue = TileColor(hex: 0x2563EB)
  private let amber = TileColor(hex: 0xF59E0B)

  private func setDesktop(room: String, session: String) throws {
    let file = sandbox.paths.desktopSessions.appending(path: "account/org/\(room).json")
    try createPrivateFolder(file.deletingLastPathComponent())
    try #"{"sessionId":"\#(room)","cliSessionId":"\#(session)","title":"Room"}"#.write(to: file, atomically: true, encoding: .utf8)
  }

  @Test func twoSessionsOfOneFolderHaveColoursOfTheirOwn() async throws {
    try sandbox.setAgents(#"[{"sessionId":"a","cwd":"/p"},{"sessionId":"b","cwd":"/p"},{"sessionId":"c","cwd":"/p"}]"#)
    let broker = sandbox.broker()
    _ = await broker.list()
    let file = try sandbox.picture()
    try await broker.setAvatar(Picture(url: file), for: .project("/p"))
    try await broker.setAvatar(Picture(url: file, tile: blue), for: .session(SessionID(raw: "a")))
    try await broker.setAvatar(Picture(url: file, tile: amber), for: .session(SessionID(raw: "b")))
    let sessions = await broker.list()
    #expect(sessions.map(\.avatar.picture?.tile) == [blue, amber, nil])
    #expect(sessions.map(\.pictureOwner) == [.session(SessionID(raw: "a")), .session(SessionID(raw: "b")), .project("/p")])
    #expect(Set(sessions.map(\.avatar.picture?.url)).count == 1)
  }

  /// `/clear` gives the room a new session id.
  @Test func aDesktopRoomKeepsItsPictureAfterClear() async throws {
    try sandbox.setAgents(#"[{"sessionId":"a","cwd":"/p"}]"#)
    try setDesktop(room: "local_1", session: "a")
    let broker = sandbox.broker()
    _ = await broker.list()
    try await broker.setAvatar(Picture(url: try sandbox.picture(), tile: blue), for: .session(SessionID(raw: "a")))

    try sandbox.setAgents(#"[{"sessionId":"b","cwd":"/p"},{"sessionId":"other","cwd":"/p"}]"#)
    try setDesktop(room: "local_1", session: "b")
    let sessions = await broker.list()
    #expect(sessions.map(\.avatar.picture?.tile) == [blue, nil])
    #expect(sessions[0].pictureOwner == .session(SessionID(raw: "b")))
    try await broker.setAvatar(nil, for: .session(SessionID(raw: "b")))
    #expect(await broker.list().map(\.pictureOwner) == [nil, nil])
  }

  /// The picture was chosen before Desktop's file was found, and then came `/clear`.
  @Test func aPictureChosenBeforeTheRoomWasKnownStaysWithTheRoom() async throws {
    try sandbox.setAgents(#"[{"sessionId":"a","cwd":"/p"}]"#)
    let broker = sandbox.broker()
    _ = await broker.list()
    try await broker.setAvatar(Picture(url: try sandbox.picture(), tile: blue), for: .session(SessionID(raw: "a")))
    try setDesktop(room: "local_1", session: "a")
    #expect(await broker.list().map(\.avatar.picture?.tile) == [blue])
    #expect(try sandbox.savedConfig.bySession.keys.map(\.self) == ["local_1"])
    try sandbox.setAgents(#"[{"sessionId":"b","cwd":"/p"}]"#)
    try setDesktop(room: "local_1", session: "b")
    #expect(await broker.list().map(\.avatar.picture?.tile) == [blue])
  }

  /// After `/clear` Desktop's file can name the old session for a while, and the room has an older picture.
  @Test func theNewestChoiceWinsWhenTheRoomIsFoundLate() async throws {
    try sandbox.setAgents(#"[{"sessionId":"a","cwd":"/p"}]"#)
    try setDesktop(room: "local_1", session: "a")
    let broker = sandbox.broker()
    _ = await broker.list()
    let file = try sandbox.picture()
    try await broker.setAvatar(Picture(url: file, tile: blue), for: .session(SessionID(raw: "a")))
    try sandbox.setAgents(#"[{"sessionId":"b","cwd":"/p"}]"#)
    _ = await broker.list()
    try await broker.setAvatar(Picture(url: file, tile: amber), for: .session(SessionID(raw: "b")))
    try setDesktop(room: "local_1", session: "b")
    #expect(await broker.list().map(\.avatar.picture?.tile) == [amber])
  }

  @Test func aTerminalSessionKeepsItsPictureAcrossARestart() async throws {
    try sandbox.setAgents(#"[{"sessionId":"a","cwd":"/p"}]"#)
    let before = sandbox.broker()
    _ = await before.list()
    try await before.setAvatar(Picture(url: try sandbox.picture(), tile: amber), for: .session(SessionID(raw: "a")))
    let session = try #require(await sandbox.broker().list().first)
    #expect(session.avatar.picture?.tile == amber && session.pictureOwner == .session(SessionID(raw: "a")))
  }
}

@Suite struct PictureLibraryTests {
  let sandbox: Sandbox
  init() throws { sandbox = try Sandbox() }

  /// The owner keeps the logos in a folder of their own, with a link to it here.
  @Test func aLinkToAnotherFolderWorksAndLeavesThatFolderAsItWas() throws {
    let real = sandbox.folder.appending(path: "logos")
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    try FileManager.default.createSymbolicLink(at: sandbox.paths.library, withDestinationURL: real)
    var library = PictureLibrary(folder: sandbox.paths.library)
    try library.create()
    try FileManager.default.copyItem(at: try sandbox.picture(), to: real.appending(path: "dropped.png"))
    library.refresh()
    #expect(library.pictures.map(\.name) == ["dropped"])
    #expect(try FileManager.default.attributesOfItem(atPath: real.path)[.posixPermissions] as? Int == 0o755)
  }

  private func names(_ broker: Broker) async throws -> [String] {
    try await broker.first { _ in true }.library.map(\.name)
  }

  @Test func addedPicturesAreListedByName() async throws {
    let broker = sandbox.broker()
    #expect(try await names(broker).isEmpty)
    let original = try sandbox.picture(named: "Logo 10.png")
    let copy = try await broker.addToLibrary(original)
    _ = try await broker.addToLibrary(try sandbox.picture(gray: 0.1, named: "logo 2.png"))
    _ = try await broker.addToLibrary(try sandbox.picture(gray: 0.2, named: "โลโก้.png"))
    #expect(try await names(broker) == ["logo 2", "Logo 10", "โลโก้"])
    #expect(try Data(contentsOf: copy) == Data(contentsOf: original))
    let access = try FileManager.default.attributesOfItem(atPath: sandbox.paths.library.path)[.posixPermissions] as? Int
    #expect(access == 0o700)
  }

  @Test func theSameBytesAreKeptOnceAndTheSameNameTwice() async throws {
    let broker = sandbox.broker()
    let first = try await broker.addToLibrary(try sandbox.picture(named: "logo.png"))
    let bytes = try Data(contentsOf: first)
    #expect(try await broker.addToLibrary(try sandbox.picture(named: "other name.png")) == first)
    #expect(try await broker.addToLibrary(first) == first)
    let second = try await broker.addToLibrary(try sandbox.picture(gray: 0.1, named: "logo.png"))
    let third = try await broker.addToLibrary(try sandbox.picture(gray: 0.2, named: "logo.png"))
    #expect([first, second, third].map(\.lastPathComponent) == ["logo.png", "logo 2.png", "logo 3.png"])
    #expect(try Data(contentsOf: first) == bytes)
    #expect(try await names(broker) == ["logo", "logo 2", "logo 3"])
  }

  @Test func onlyRealImagesAreAccepted() async throws {
    let broker = sandbox.broker()
    let text = sandbox.folder.appending(path: "text.png")
    try "not a picture".write(to: text, atomically: true, encoding: .utf8)
    await #expect(throws: AvatarError.notAnImage) { try await broker.addToLibrary(text) }
    #expect(try await names(broker).isEmpty)
  }

  /// The list goes by the file name, so an image that hides behind another ending gets a fitting one.
  @Test func anImageWithAStrangeEndingIsListedToo() async throws {
    let broker = sandbox.broker()
    #expect(try await broker.addToLibrary(try sandbox.picture(named: "logo.dat")).lastPathComponent == "logo.dat.png")
    #expect(try await names(broker) == ["logo.dat"])
  }

  @Test func filesPutThereInFinderShowUp() async throws {
    let broker = sandbox.broker()
    try await broker.start()
    try FileManager.default.copyItem(at: try sandbox.picture(), to: sandbox.paths.library.appending(path: "dropped.png"))
    try "notes".write(to: sandbox.paths.library.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
    _ = try await broker.first { $0.library.map(\.name) == ["dropped"] }
    try FileManager.default.removeItem(at: sandbox.paths.library.appending(path: "dropped.png"))
    _ = try await broker.first { $0.library.isEmpty }
    await broker.stop()
  }

  @Test func onlyPicturesOfTheLibraryCanBeRemoved() async throws {
    let broker = sandbox.broker()
    let kept = try await broker.addToLibrary(try sandbox.picture(named: "kept.png"))
    let outside = try sandbox.picture(gray: 0.3, named: "outside.png")
    let nested = sandbox.paths.library.appending(path: "nested")
    try createPrivateFolder(nested)
    try FileManager.default.copyItem(at: outside, to: nested.appending(path: "deep.png"))
    let library = sandbox.paths.library
    for url in [
      outside, library, nested, nested.appending(path: "deep.png"), library.appending(path: "../outside.png"),
      library.appending(path: "nested/../../outside.png"), library.appending(path: "gone.png"), sandbox.paths.config,
    ] {
      await #expect(throws: AvatarError.notInLibrary) { try await broker.removeFromLibrary(url) }
    }
    #expect([kept, outside, nested.appending(path: "deep.png")].allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
  }

  /// Works on the library alone, because the broker does not say where in the Trash the file went and this cleans up.
  @Test func aRemovedPictureIsInTheTrashAndSessionsKeepIt() throws {
    var library = PictureLibrary(folder: sandbox.paths.library)
    var store = AvatarStore(paths: sandbox.paths)
    let copy = try library.add(try sandbox.picture(named: "ah-test-\(UUID().uuidString).png"))
    let bytes = try Data(contentsOf: copy)
    let session = SessionID(raw: "one")
    try store.set(Picture(url: copy), for: .session(session))

    let trashed = try #require(try library.remove(copy))
    defer { try? FileManager.default.removeItem(at: trashed) }
    #expect(library.pictures.isEmpty && !FileManager.default.fileExists(atPath: copy.path))
    #expect(try Data(contentsOf: trashed) == bytes)
    let shown = try #require(store.shown(session, desktopID: nil, projectRoot: "/p").avatar.picture)
    #expect(try Data(contentsOf: shown.url) == bytes)
  }
}
