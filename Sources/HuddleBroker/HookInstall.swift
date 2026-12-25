import Foundation

/// Puts the shim where the settings.json entry expects it. The entry itself is the owner's to add or remove.
public func installHookProgram(from source: URL, paths: Paths = Paths()) throws {
  let files = FileManager.default
  if files.contentsEqual(atPath: source.path, andPath: paths.hook.path) { return }
  let folder = paths.hook.deletingLastPathComponent()
  try createPrivateFolder(paths.support)
  try createPrivateFolder(folder)
  // Claude may start the shim at any moment, so the new file has to appear in one step.
  let fresh = folder.appending(path: ".huddle-hook-\(UUID().uuidString)")
  defer { try? files.removeItem(at: fresh) }
  try files.copyItem(at: source, to: fresh)
  try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fresh.path)
  guard rename(fresh.path, paths.hook.path) == 0 else { throw SocketError.system("rename", errno) }
}
