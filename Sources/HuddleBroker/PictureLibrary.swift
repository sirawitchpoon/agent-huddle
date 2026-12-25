import Foundation
import HuddleCore
import ImageIO
import UniformTypeIdentifiers

/// The folder of pictures the owner can choose from. Its files are the list, so a picture can also be dropped there in
/// Finder.
public struct PictureLibrary {
  private let folder: URL
  private var modified: Date?
  private(set) var pictures: [LibraryPicture] = []

  init(folder: URL) {
    // The owner may keep the pictures elsewhere and put a link here. Its own date never changes.
    self.folder = folder.resolvingSymlinksInPath()
    refresh()
  }

  /// Leaves a folder that is there as it is: it can be one of the owner's own.
  func create() throws {
    if !FileManager.default.fileExists(atPath: folder.path) { try createPrivateFolder(folder) }
  }

  /// Reads the folder again only when a file came, went or got another name.
  mutating func refresh() {
    let now = (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date
    guard now != modified else { return }
    modified = now
    pictures = Self.pictures(in: folder)
  }

  public static func pictures(in folder: URL) -> [LibraryPicture] {
    let files = (try? FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: [.contentTypeKey], options: .skipsHiddenFiles)) ?? []
    return files
      .filter { (try? $0.resourceValues(forKeys: [.contentTypeKey]))?.contentType.map(isReadable) == true }
      .map { LibraryPicture(name: $0.deletingPathExtension().lastPathComponent, url: folder.appending(path: $0.lastPathComponent)) }
      .sorted { one, two in
        let order = one.name.localizedStandardCompare(two.name)
        return order == .orderedSame ? one.url.path < two.url.path : order == .orderedAscending
      }
  }

  /// Judged by the file name alone, because a file that Finder is still copying cannot be opened yet.
  private static func isReadable(_ type: UTType) -> Bool { readableTypes.contains(type.identifier) }
  private static let readableTypes = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])

  /// Copies the image in under its own name. The same bytes are kept once, and no other file is ever overwritten.
  mutating func add(_ image: URL) throws -> URL {
    let data = try Data(contentsOf: image)
    guard let ext = imageExtension(of: data) else { throw AvatarError.notAnImage }
    refresh()
    if let same = pictures.first(where: { FileManager.default.contentsEqual(atPath: image.path, andPath: $0.url.path) }) {
      return same.url
    }
    try create()
    // Without an extension that says "image" the file would not show up in the list.
    let named = UTType(filenameExtension: image.pathExtension).map(Self.isReadable) == true
    let stem = named ? image.deletingPathExtension().lastPathComponent : image.lastPathComponent
    var number = 1
    while true {
      let copy = folder.appending(path: (number == 1 ? stem : "\(stem) \(number)") + "." + (named ? image.pathExtension : ext))
      do {
        try data.write(to: copy, options: .withoutOverwriting)
        refresh()
        return copy
      } catch CocoaError.fileWriteFileExists { number += 1 }
    }
  }

  /// Moves a picture to the Trash and gives its place there. Only what the list shows can go, so no path leads outside.
  @discardableResult
  mutating func remove(_ picture: URL) throws -> URL? {
    refresh()
    let path = picture.standardizedFileURL.path
    guard let found = pictures.first(where: { $0.url.standardizedFileURL.path == path }) else {
      throw AvatarError.notInLibrary
    }
    var place: NSURL?
    try FileManager.default.trashItem(at: found.url, resultingItemURL: &place)
    refresh()
    return place as URL?
  }
}
