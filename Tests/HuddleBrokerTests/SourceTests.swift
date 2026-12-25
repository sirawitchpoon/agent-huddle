import Foundation
import HuddleCore
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import HuddleBroker

private func toolUse(_ id: String, _ command: String = "ls") -> String {
  #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"Bash","input":{"command":"\#(command)"}}]}}"#
}

@Suite struct TranscriptTailerTests {
  let sandbox: Sandbox
  let file: URL
  let tailer: TranscriptTailer
  init() throws {
    sandbox = try Sandbox()
    file = sandbox.paths.claudeConfig.appending(path: "projects/-p/s1.jsonl")
    try createPrivateFolder(file.deletingLastPathComponent())
    tailer = TranscriptTailer(claudeConfig: sandbox.paths.claudeConfig)
  }
  private func append(_ text: String) throws {
    if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
  }
  private func lastCommand() async -> String? {
    await tailer.read([SessionID(raw: "s1")])[SessionID(raw: "s1")]?.lastCommand
  }

  @Test func newLinesAreReadAsTheyComplete() async throws {
    #expect(await lastCommand() == nil)
    try append(toolUse("a", "one") + "\n")
    #expect(await lastCommand() == "one")
    let next = toolUse("b", "two") + "\n"
    try append(String(next.prefix(40)))
    #expect(await lastCommand() == "one")
    try append(String(next.dropFirst(40)))
    #expect(await lastCommand() == "two")
  }

  @Test func onlyTheEndOfAHugeTranscriptIsRead() async throws {
    try append(toolUse("a", "early") + "\n")
    let filler = #"{"type":"system","text":"\#(String(repeating: "x", count: 1 << 20))"}"# + "\n"
    try append(String(repeating: filler, count: 9))
    #expect(await lastCommand() == nil)
    try append(toolUse("b", "late") + "\n")
    #expect(await lastCommand() == "late")
  }

  @Test func aReplacedTranscriptIsReadFromTheStart() async throws {
    try append(toolUse("a", "a long first command") + "\n" + toolUse("b") + "\n")
    #expect(await lastCommand() == "ls")
    try (toolUse("c", "new") + "\n").write(to: file, atomically: false, encoding: .utf8)
    #expect(await lastCommand() == "new")
  }

  @Test func aSessionIDCannotNameAnotherFile() async throws {
    try append(toolUse("a") + "\n")
    #expect(await tailer.read([SessionID(raw: "../-p/s1")]).isEmpty)
  }
}

@Suite struct DesktopSessionIndexTests {
  let sandbox: Sandbox
  init() throws { sandbox = try Sandbox() }

  private func write(_ name: String, _ json: String, age: TimeInterval = 0) throws {
    let file = sandbox.paths.desktopSessions.appending(path: "account/org/\(name)")
    try createPrivateFolder(file.deletingLastPathComponent())
    try json.write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.path)
  }

  @Test func findsSessionsAndFollowsChanges() async throws {
    let index = DesktopSessionIndex(folder: sandbox.paths.desktopSessions)
    let wanted: Set = [SessionID(raw: "a"), SessionID(raw: "missing")]
    #expect(await index.find(wanted).isEmpty)
    try write("local_1.json", #"{"sessionId":"local_1","cliSessionId":"a","title":"Old"}"#, age: 100)
    try write("local_2.json", "broken", age: 50)
    try write("notes.json", #"{"sessionId":"local_3","cliSessionId":"a","title":"Not a session file"}"#)
    #expect(await index.find(wanted).mapValues(\.title) == [SessionID(raw: "a"): "Old"])
    try write("local_1.json", #"{"sessionId":"local_1","cliSessionId":"a","title":"New"}"#, age: 10)
    #expect(await index.find(wanted).mapValues(\.title) == [SessionID(raw: "a"): "New"])
  }
}

@Suite struct AvatarStoreTests {
  let sandbox: Sandbox
  init() throws { sandbox = try Sandbox() }

  private func picture(_ type: UTType, gray: CGFloat = 0.5) throws -> URL {
    let context = try #require(CGContext(
      data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(gray: gray, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    let file = sandbox.folder.appending(path: "in-\(gray).\(type.preferredFilenameExtension!)")
    let target = try #require(CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(target, context.makeImage()!, nil)
    try #require(CGImageDestinationFinalize(target))
    return file
  }
  private func shown(_ store: AvatarStore, _ project: String) -> (URL, AvatarCrop)? {
    if case .picture(let url, let crop) = store.avatar(for: project) { (url, crop) } else { nil }
  }

  @Test(arguments: [UTType.png, .gif, .heic, .jpeg]) func importsAndRemembers(type: UTType) throws {
    var store = AvatarStore(paths: sandbox.paths)
    let original = try picture(type)
    let bytes = try Data(contentsOf: original)
    try store.set(original, crop: AvatarCrop(zoom: 2), forFolder: "/dev/app")
    try FileManager.default.removeItem(at: original)
    let (url, crop) = try #require(shown(AvatarStore(paths: sandbox.paths), "/dev/app"))
    #expect(try Data(contentsOf: url) == bytes)
    #expect(url.pathExtension == type.preferredFilenameExtension && crop.zoom == 2)
  }

  @Test func onlyRealImagesAreAccepted() throws {
    var store = AvatarStore(paths: sandbox.paths)
    let text = sandbox.folder.appending(path: "text.png")
    try "not a picture".write(to: text, atomically: true, encoding: .utf8)
    #expect(throws: AvatarError.notAnImage) { try store.set(text, crop: .init(), forFolder: nil) }
    try Data().write(to: text)
    #expect(throws: AvatarError.notAnImage) { try store.set(text, crop: .init(), forFolder: nil) }
    #expect(store.avatar(for: "/dev/my-app") == .initials("MA"))
  }

  @Test func theSamePictureAgainOnlyMovesTheCrop() throws {
    var store = AvatarStore(paths: sandbox.paths)
    try store.set(try picture(.png), crop: .init(), forFolder: "/dev/app/")
    let first = try #require(shown(store, "/dev/app"))
    try store.set(first.0, crop: AvatarCrop(centerX: 0.1, centerY: 0.9, zoom: 3), forFolder: "/dev/app")
    let second = try #require(shown(store, "/dev/app"))
    #expect(second.0 == first.0 && second.1 == AvatarCrop(centerX: 0.1, centerY: 0.9, zoom: 3))
    #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.paths.avatars.path).count == 1)
  }

  @Test func theAppKeepsItsNameAndPicture() throws {
    var store = AvatarStore(paths: sandbox.paths)
    #expect(store.look == AppLook())
    try store.set(try picture(.png), crop: .init(), forFolder: "/dev/app")
    try store.set(AppLook(name: "ชื่อใหม่", picture: try picture(.png, gray: 0.7), crop: AvatarCrop(zoom: 2)))
    let again = AvatarStore(paths: sandbox.paths)
    #expect(again.look.name == "ชื่อใหม่" && again.look.crop.zoom == 2)
    #expect(FileManager.default.fileExists(atPath: try #require(again.look.picture).path))
    #expect(shown(again, "/dev/app") != nil)
    try store.set(AppLook())
    #expect(AvatarStore(paths: sandbox.paths).look == AppLook())
  }

  @Test func theAppCanBeRenamedWhenItsPictureIsGone() throws {
    var store = AvatarStore(paths: sandbox.paths)
    try store.set(AppLook(name: "One", picture: try picture(.png)))
    let picture = try #require(store.look.picture)
    try FileManager.default.removeItem(at: picture)
    try store.set(AppLook(name: "Two", picture: picture))
    #expect(store.look.name == "Two" && store.look.picture == picture)
  }

  @Test func theDefaultPictureCanBeSavedAgainWhenItsFileIsGone() throws {
    var store = AvatarStore(paths: sandbox.paths)
    try store.set(try picture(.png), crop: .init(), forFolder: nil)
    let url = try #require(store.defaultPicture?.url)
    try FileManager.default.removeItem(at: url)
    try store.set(url, crop: AvatarCrop(zoom: 2), forFolder: nil)
    #expect(store.defaultPicture == .picture(url, AvatarCrop(zoom: 2)))
  }

  /// The kernel names a folder in /tmp /private/tmp, and Foundation drops that again.
  @Test func aProjectUnderPrivateKeepsItsPicture() throws {
    var store = AvatarStore(paths: sandbox.paths)
    let project = "/private" + sandbox.folder.path.replacing(/^\/private/, with: "")
    try store.set(try picture(.png), crop: .init(), forFolder: project)
    #expect(store.hasOwnPicture(project) && shown(store, project) != nil)
  }

  @Test func aPictureFromElsewhereIsNotTheProjectsOwn() throws {
    var store = AvatarStore(paths: sandbox.paths)
    let file = try picture(.png)
    try store.set(file, crop: .init(), forFolder: nil)
    try store.set(file, crop: .init(), forFolder: "/dev")
    #expect(store.hasOwnPicture("/dev") && !store.hasOwnPicture("/dev/app") && !store.hasOwnPicture("/other"))
    try store.set(nil, crop: .init(), forFolder: "/dev")
    #expect(!store.hasOwnPicture("/dev") && store.avatar(for: "/dev") == store.defaultPicture)
  }

  /// Written by the version before the app had a name of its own.
  @Test func anOlderConfigIsStillRead() throws {
    try #"{"byFolder":{"/dev/app":{"file":"a.png","crop":{"centerX":0.5,"centerY":0.5,"zoom":1}}}}"#
      .write(to: sandbox.paths.config, atomically: true, encoding: .utf8)
    let store = AvatarStore(paths: sandbox.paths)
    #expect(store.look == AppLook() && shown(store, "/dev/app") != nil)
  }

  @Test func clearingFallsBackToTheDefaultAndThenToInitials() throws {
    var store = AvatarStore(paths: sandbox.paths)
    try store.set(try picture(.png, gray: 0.2), crop: .init(), forFolder: nil)
    try store.set(try picture(.png, gray: 0.8), crop: .init(), forFolder: "/dev/my-app")
    let own = shown(store, "/dev/my-app")?.0
    try store.set(nil, crop: .init(), forFolder: "/dev/my-app")
    let fallback = shown(store, "/dev/my-app")?.0
    #expect(own != nil && fallback != nil && own != fallback)
    try store.set(nil, crop: .init(), forFolder: nil)
    #expect(store.avatar(for: "/dev/my-app") == .initials("MA"))
  }
}

@Suite struct PathsTests {
  @Test func claudeIsFoundWithTheBarePathOfAFinderApp() throws {
    let sandbox = try Sandbox()
    let bin = sandbox.folder.appending(path: ".local/bin")
    try createPrivateFolder(bin)
    let claude = bin.appending(path: "claude")
    try "#!/bin/sh\n".write(to: claude, atomically: true, encoding: .utf8)
    // Not executable yet, so it does not count.
    #expect(Paths.findClaude(path: "/usr/bin:/bin", home: sandbox.folder)?.path != claude.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
    #expect(Paths.findClaude(path: bin.path, home: URL(filePath: "/none"))?.path == claude.path)
    let found = Paths.findClaude(path: "/usr/bin:/bin", home: sandbox.folder)?.path
    #expect(found == claude.path || found == "/opt/homebrew/bin/claude")
  }
}
