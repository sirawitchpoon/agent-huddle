import CryptoKit
import Foundation
import HuddleCore
import ImageIO
import UniformTypeIdentifiers

public enum AvatarError: Error, Equatable {
  case notAnImage
}

/// Keeps imported pictures as `avatars/<sha256>.<ext>`, so moving the original does not break a row.
struct AvatarStore {
  private(set) var config: AvatarConfig
  private let paths: Paths

  init(paths: Paths) {
    self.paths = paths
    config = (try? Data(contentsOf: paths.config)).flatMap { try? JSONDecoder().decode(AvatarConfig.self, from: $0) }
      ?? AvatarConfig()
  }

  func avatar(for projectRoot: String) -> AvatarRef {
    resolveAvatar(projectRoot: key(projectRoot), config, dir: paths.avatars)
  }

  func hasOwnPicture(_ folder: String) -> Bool { config.byFolder[key(folder)] != nil }

  private func key(_ folder: String) -> String { projectRoot(of: URL(filePath: folder).standardizedFileURL.path) }

  var look: AppLook {
    AppLook(
      name: config.appName, picture: config.appPicture.map { paths.avatars.appending(path: $0.file) },
      crop: config.appPicture?.crop ?? AvatarCrop())
  }

  var defaultPicture: AvatarRef? {
    config.defaultPicture.map { .picture(paths.avatars.appending(path: $0.file), $0.crop) }
  }

  mutating func set(_ look: AppLook) throws {
    var changed = config
    changed.appName = look.name == AppLook.standardName ? nil : look.name
    changed.appPicture = try look.picture.map { url in
      // The same picture again may be a new name only, and that has to work even if the file is gone.
      let same = url == self.look.picture ? config.appPicture?.file : nil
      return AvatarConfig.Picture(file: try same ?? importImage(url), crop: look.crop)
    }
    try save(changed)
  }

  mutating func set(_ image: URL?, crop: AvatarCrop, forFolder folder: String?) throws {
    let picture = try image.map { url in
      let same = folder == nil && defaultPicture?.url == url ? config.defaultPicture?.file : nil
      return AvatarConfig.Picture(file: try same ?? importImage(url), crop: crop)
    }
    var changed = config
    if let folder {
      changed.byFolder[key(folder)] = picture
    } else {
      changed.defaultPicture = picture
    }
    try save(changed)
  }

  private mutating func save(_ changed: AvatarConfig) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try createPrivateFolder(paths.support)
    try encoder.encode(changed).write(to: paths.config, options: .atomic)
    config = changed
  }

  private func importImage(_ url: URL) throws -> String {
    let data = try Data(contentsOf: url)
    // The content decides, not the file name.
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceCreateImageAtIndex(source, 0, nil) != nil,
      let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
      let ext = type.preferredFilenameExtension
    else { throw AvatarError.notAnImage }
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

func createPrivateFolder(_ url: URL) throws {
  try FileManager.default.createDirectory(
    at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  // The attributes above are ignored when the folder is already there.
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
}
