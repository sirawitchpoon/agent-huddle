import Foundation
import HuddleCore

/// Finds the Claude Desktop files of the sessions we show. There are hundreds of files of about 1 MB each, so it reads
/// the newest first, stops when it has found every session, and reads a file again only when it changed.
actor DesktopSessionIndex {
  private struct Cached {
    let modified: Date
    let entry: DesktopEntry?
  }
  private let folder: URL
  private var cache: [String: Cached] = [:]

  init(folder: URL) { self.folder = folder }

  func find(_ sessions: Set<SessionID>) -> [SessionID: DesktopEntry] {
    var found: [SessionID: DesktopEntry] = [:]
    for (file, modified) in files() where found.count < sessions.count {
      if cache[file.path]?.modified != modified {
        let entry = autoreleasepool { (try? Data(contentsOf: file)).flatMap(DesktopEntry.parse) }
        cache[file.path] = Cached(modified: modified, entry: entry)
      }
      if let entry = cache[file.path]?.entry, sessions.contains(entry.session), found[entry.session] == nil {
        found[entry.session] = entry
      }
    }
    return found
  }

  func fileCount() -> Int { files().count }

  /// `<account>/<organisation>/local_<id>.json`, newest first.
  private func files() -> [(URL, Date)] {
    func children(_ url: URL) -> [URL] {
      (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    }
    return children(folder).flatMap(children).flatMap(children)
      .filter { $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json" }
      .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
      .sorted { $0.1 > $1.1 }
  }
}
