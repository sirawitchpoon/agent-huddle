import CryptoKit
import Foundation
import HuddleCore
import ImageIO
import UniformTypeIdentifiers

public enum AvatarError: Error, Equatable {
  case notAnImage
  case notInLibrary
}

public struct UnusableHostName: Error {}

/// Keeps imported pictures as `avatars/<sha256>.<ext>`, so moving the original does not break a row.
struct AvatarStore {
  private(set) var config: AvatarConfig
  /// There is a file, but it cannot be understood.
  private(set) var isUnreadable: Bool
  private let paths: Paths

  init(paths: Paths) {
    self.paths = paths
    let saved = Self.read(paths.config)
    config = saved?.config ?? AvatarConfig()
    isUnreadable = saved == nil && FileManager.default.fileExists(atPath: paths.config.path)
  }

  /// The file as we use it and as it is. Nil when there is none, or none that can be understood. The two ways to read
  /// JSON do not refuse the same mistakes, and only what both accept can be written again without a loss.
  private static func read(_ file: URL) -> (config: AvatarConfig, object: JSONObject)? {
    guard let data = try? Data(contentsOf: file), let object = parseObject(data), JSONSerialization.isValidJSONObject(object),
      let config = try? JSONDecoder().decode(AvatarConfig.self, from: data)
    else { return nil }
    return (config, object)
  }

  /// What a session shows, and what that picture is set on. `desktopID` is the room of a session that Desktop knows.
  func shown(_ session: SessionID, desktopID: String?, projectRoot: String) -> (avatar: AvatarRef, owner: PictureOwner?) {
    resolveAvatar(
      session: session, keys: keys(session, desktopID), projectRoot: key(projectRoot), config, dir: paths.avatars)
  }

  private func key(_ folder: String) -> String { projectRoot(of: URL(filePath: folder).standardizedFileURL.path) }

  /// Desktop's id comes first, because it stays the same when `/clear` gives the room a new session id. The session id
  /// counts too, because the Desktop file can be found later than the session.
  private func keys(_ session: SessionID, _ desktopID: String?) -> [String] { [desktopID, session.raw].compactMap(\.self) }

  var look: AppLook { AppLook(name: config.appName, picture: config.appPicture?.picture(in: paths.avatars)) }

  var defaultPicture: Picture? { config.defaultPicture?.picture(in: paths.avatars) }

  mutating func set(_ look: AppLook) throws {
    let picture = try look.picture.map(stored)
    try change {
      $0.appName = look.name == AppLook.standardName ? nil : look.name
      $0.appPicture = picture
    }
  }

  mutating func set(_ picture: Picture?, for owner: PictureOwner, desktopID: String? = nil) throws {
    let picture = try picture.map(stored)
    switch owner {
    case .session(let session):
      let keys = keys(session, desktopID)
      try change {
        for key in keys { $0.bySession[key] = nil }
        $0.bySession[keys[0]] = picture
      }
    case .project(let folder):
      let key = key(folder)
      try change { $0.byFolder[key] = picture }
    case .everyProject:
      try change { $0.defaultPicture = picture }
    }
  }

  mutating func setHost(_ name: String, on: Bool) throws {
    guard isHostName(name) else { throw UnusableHostName() }
    try change {
      $0.hosts.removeAll { $0 == name }
      if on { $0.hosts.append(name) }
    }
  }

  /// Moves what was chosen before Desktop's file was found to the room, or the next `/clear` would lose it. It is always
  /// newer than what the room has, because a room that is known gets its picture under its own id.
  mutating func adopt(_ rooms: [SessionID: String]) throws {
    let late = rooms.filter { config.bySession[$0.key.raw] != nil }
    if late.isEmpty { return }
    try change {
      for (session, room) in late {
        if let picture = $0.bySession.removeValue(forKey: session.raw) { $0.bySession[room] = picture }
      }
    }
  }

  /// A picture of ours is not read again, so a new name, crop or colour can be saved even when its file is gone.
  private func stored(_ picture: Picture) throws -> AvatarConfig.Picture {
    let ours = picture.url.deletingLastPathComponent().standardizedFileURL.path == paths.avatars.standardizedFileURL.path
    let file = try ours ? picture.url.lastPathComponent : importImage(picture.url)
    return AvatarConfig.Picture(file: file, crop: picture.crop, tile: picture.tile)
  }

  /// Starts from the file as it is now, because the owner edits it by hand as well. What only the owner writes goes back
  /// as it was, also when it makes no sense to us. A file that cannot be understood at all is kept under another name
  /// before a new one takes its place.
  private mutating func change(_ edit: (inout AvatarConfig) -> Void) throws {
    let saved = Self.read(paths.config)
    var changed = saved?.config ?? config
    edit(&changed)
    var object = saved?.object ?? [:]
    let ours = parseObject(try JSONEncoder().encode(changed)) ?? [:]
    for key in AvatarConfig.CodingKeys.allCases where saved == nil || key != .controlRoom && key != .gateLog {
      object[key.rawValue] = ours[key.rawValue]
    }
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try createPrivateFolder(paths.support)
    if saved == nil, FileManager.default.fileExists(atPath: paths.config.path) {
      let kept = "config-unreadable-\(Int(Date().timeIntervalSince1970 * 1000)).json"
      try FileManager.default.copyItem(at: paths.config, to: paths.support.appending(path: kept))
    }
    try data.write(to: paths.config, options: .atomic)
    config = changed
    isUnreadable = false
  }

  private func importImage(_ url: URL) throws -> String {
    let data = try Data(contentsOf: url)
    guard let ext = imageExtension(of: data) else { throw AvatarError.notAnImage }
    let name = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + "." + ext
    let copy = paths.avatars.appending(path: name)
    if !FileManager.default.fileExists(atPath: copy.path) {
      try createPrivateFolder(paths.support)
      try createPrivateFolder(paths.avatars)
      try data.write(to: copy, options: .atomic)
    }
    return name
  }
}

/// Nil when the bytes are no image. The content decides, not the file name.
func imageExtension(of data: Data) -> String? {
  guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
  else { return nil }
  return CGImageSourceGetType(source).flatMap { UTType($0 as String) }?.preferredFilenameExtension
}

func createPrivateFolder(_ url: URL) throws {
  try FileManager.default.createDirectory(
    at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  // The attributes above are ignored when the folder is already there.
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
}
