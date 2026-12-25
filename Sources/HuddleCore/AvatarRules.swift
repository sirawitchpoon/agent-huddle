import Foundation

/// Which part of the picture the round frame shows: its centre (0...1) and how far it is zoomed in (1...4).
public struct AvatarCrop: Codable, Sendable, Equatable {
  public var centerX, centerY, zoom: Double
  public init(centerX: Double = 0.5, centerY: Double = 0.5, zoom: Double = 1) {
    self.centerX = centerX
    self.centerY = centerY
    self.zoom = zoom
  }
}

public enum AvatarRef: Sendable, Equatable {
  case picture(URL, AvatarCrop)
  case initials(String)

  public var url: URL? { if case .picture(let url, _) = self { url } else { nil } }
}

/// The name and picture the owner gave the app itself.
public struct AppLook: Sendable, Equatable {
  public static let standardName = "Agent Huddle"
  public static let longestName = 40

  public private(set) var name: String
  public var picture: URL?
  public var crop: AvatarCrop

  /// An empty name means the standard one.
  public init(name: String? = nil, picture: URL? = nil, crop: AvatarCrop = AvatarCrop()) {
    let words = (name ?? "").showingHiddenInProse.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    self.name = words.isEmpty ? Self.standardName : String(words.prefix(Self.longestName))
    self.picture = picture
    self.crop = crop
  }
}

/// Where a gate hook of the owner's writes its reasons, and which rows of that log stopped a command.
public struct GateLogSettings: Codable, Sendable, Equatable {
  /// May start with `~`.
  public var path: String
  /// Fields a row must have to count as a stop. Booleans and numbers are compared as text.
  public var asked: [String: String]
  public init(path: String, asked: [String: String]) {
    self.path = path
    self.asked = asked
  }
}

public struct AvatarConfig: Codable, Sendable, Equatable {
  public struct Picture: Codable, Sendable, Equatable {
    /// A file name inside the avatars folder.
    public var file: String
    public var crop: AvatarCrop
    public init(file: String, crop: AvatarCrop) {
      self.file = file
      self.crop = crop
    }
  }
  public var defaultPicture: Picture?
  public var byFolder: [String: Picture]
  /// `scripts/install-app.sh` reads this key to name the app in Finder.
  public var appName: String?
  public var appPicture: Picture?
  /// Set by hand, see `GateLog`.
  public var gateLog: GateLogSettings?
  public init(
    defaultPicture: Picture? = nil, byFolder: [String: Picture] = [:], appName: String? = nil, appPicture: Picture? = nil,
    gateLog: GateLogSettings? = nil
  ) {
    self.defaultPicture = defaultPicture
    self.byFolder = byFolder
    self.appName = appName
    self.appPicture = appPicture
    self.gateLog = gateLog
  }
}

/// The longest folder that contains the project wins, then the default picture, then initials.
public func resolveAvatar(projectRoot: String, _ config: AvatarConfig, dir: URL) -> AvatarRef {
  let match = config.byFolder
    .filter { projectRoot == $0.key || projectRoot.hasPrefix($0.key == "/" ? "/" : $0.key + "/") }
    .max { $0.key.count < $1.key.count }?.value
  guard let picture = match ?? config.defaultPicture else { return .initials(initials(projectRoot)) }
  return .picture(dir.appending(path: picture.file), picture.crop)
}

func initials(_ projectRoot: String) -> String {
  let words = (projectRoot as NSString).lastPathComponent.split { !$0.isLetter && !$0.isNumber }
  guard let first = words.first else { return "?" }
  let letters = words.count > 1 ? [first.first!, words[1].first!] : Array(first.prefix(2))
  return String(letters).uppercased()
}

/// A worktree session belongs to the project the worktree was made from.
public func projectRoot(of cwd: String) -> String {
  let root = cwd.range(of: "/.claude/worktrees/").map { String(cwd[..<$0.lowerBound]) } ?? cwd
  return root.count > 1 && root.hasSuffix("/") ? String(root.dropLast()) : root
}
