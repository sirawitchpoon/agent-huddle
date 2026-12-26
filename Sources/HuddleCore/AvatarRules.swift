import Foundation

/// Which part of the picture the round frame shows: its centre (0...1, counted from the left and from the bottom) and
/// how far it is zoomed in (1...4).
public struct AvatarCrop: Codable, Sendable, Equatable {
  public var centerX, centerY, zoom: Double
  public init(centerX: Double = 0.5, centerY: Double = 0.5, zoom: Double = 1) {
    self.centerX = centerX
    self.centerY = centerY
    self.zoom = zoom
  }
}

/// The colour behind a cut-out picture, in sRGB. In JSON it is the text "#RRGGBB".
public struct TileColor: Codable, Sendable, Hashable {
  /// 0xRRGGBB
  public let hex: Int
  public init(hex: Int) { self.hex = hex & 0xFFFFFF }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let text = try container.decode(String.self)
    guard text.wholeMatch(of: /#[0-9A-Fa-f]{6}/) != nil, let hex = Int(text.dropFirst(), radix: 16) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a colour: \(text)")
    }
    self.hex = hex
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(text)
  }

  public var text: String { String(format: "#%06X", hex) }
}

/// A picture as the owner set it up.
public struct Picture: Sendable, Equatable {
  public var url: URL
  public var crop: AvatarCrop
  /// Set for a cut-out that lies on a colour. Without one the picture fills its frame.
  public var tile: TileColor?
  public init(url: URL, crop: AvatarCrop = AvatarCrop(), tile: TileColor? = nil) {
    self.url = url
    self.crop = crop
    self.tile = tile
  }
}

/// What a picture is set on.
public enum PictureOwner: Sendable, Hashable {
  case session(SessionID)
  /// A folder. The folders below it use its picture as well.
  case project(String)
  /// The default picture, for projects without one of their own.
  case everyProject
}

public enum AvatarRef: Sendable, Equatable {
  case picture(Picture)
  case initials(String)

  public var picture: Picture? { if case .picture(let picture) = self { picture } else { nil } }
}

/// The name and picture the owner gave the app itself.
public struct AppLook: Sendable, Equatable {
  public static let standardName = "Agent Huddle"
  public static let longestName = 40

  public private(set) var name: String
  public var picture: Picture?

  /// An empty name means the standard one.
  public init(name: String? = nil, picture: Picture? = nil) {
    let words = (name ?? "").showingHiddenInProse.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    self.name = words.isEmpty ? Self.standardName : String(words.prefix(Self.longestName))
    self.picture = picture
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
    public var tile: TileColor?
    public init(file: String, crop: AvatarCrop, tile: TileColor? = nil) {
      self.file = file
      self.crop = crop
      self.tile = tile
    }

    /// A colour that cannot be read costs the colour, not the whole file with every picture in it.
    public init(from decoder: any Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      file = try values.decode(String.self, forKey: .file)
      crop = try values.decode(AvatarCrop.self, forKey: .crop)
      tile = try? values.decode(TileColor.self, forKey: .tile)
    }

    package func picture(in folder: URL) -> HuddleCore.Picture {
      HuddleCore.Picture(url: folder.appending(path: file), crop: crop, tile: tile)
    }
  }
  public var defaultPicture: Picture?
  public var byFolder: [String: Picture]
  /// Keyed by the room id of Claude Desktop, or by the session id when Desktop does not know the session.
  public var bySession: [String: Picture]
  /// `scripts/install-app.sh` reads this key to name the app in Finder.
  public var appName: String?
  public var appPicture: Picture?
  /// Set by hand, see `GateLog`.
  public var gateLog: GateLogSettings?
  /// Other computers whose sessions are shown, by the names that ssh has for them.
  public var hosts: [String]
  /// Set by hand, see `ControlRoomSettings`.
  public var controlRoom: ControlRoomSettings?
  /// There is something under that name, but nothing that can be used.
  public private(set) var controlRoomIsUnusable = false
  public private(set) var gateLogIsUnusable = false

  package enum CodingKeys: String, CodingKey, CaseIterable {
    case defaultPicture, byFolder, bySession, appName, appPicture, gateLog, hosts, controlRoom
  }

  public init(
    defaultPicture: Picture? = nil, byFolder: [String: Picture] = [:], bySession: [String: Picture] = [:],
    appName: String? = nil, appPicture: Picture? = nil, gateLog: GateLogSettings? = nil, hosts: [String] = [],
    controlRoom: ControlRoomSettings? = nil
  ) {
    self.defaultPicture = defaultPicture
    self.byFolder = byFolder
    self.bySession = bySession
    self.appName = appName
    self.appPicture = appPicture
    self.gateLog = gateLog
    self.hosts = hosts
    self.controlRoom = controlRoom
  }

  /// Something in the list of hosts that cannot be one.
  private struct HostEntry: Decodable {
    let name: String?
    init(from decoder: any Decoder) throws { name = try? decoder.singleValueContainer().decode(String.self) }
  }

  /// Files from before there were pictures for sessions have no `bySession`, older ones have no `hosts`, and one that the
  /// owner made by hand may have nothing but the part that was needed. A host that
  /// cannot be used costs that host, not the whole file.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    defaultPicture = try values.decodeIfPresent(Picture.self, forKey: .defaultPicture)
    byFolder = try values.decodeIfPresent([String: Picture].self, forKey: .byFolder) ?? [:]
    bySession = try values.decodeIfPresent([String: Picture].self, forKey: .bySession) ?? [:]
    appName = try values.decodeIfPresent(String.self, forKey: .appName)
    appPicture = try values.decodeIfPresent(Picture.self, forKey: .appPicture)
    gateLog = try? values.decode(GateLogSettings.self, forKey: .gateLog)
    gateLogIsUnusable = gateLog == nil && values.contains(.gateLog)
    hosts = ((try? values.decode([HostEntry].self, forKey: .hosts)) ?? [])
      .compactMap(\.name).filter(isHostName).withoutRepeats
    controlRoom = try? values.decode(ControlRoomSettings.self, forKey: .controlRoom)
    controlRoomIsUnusable = controlRoom == nil && values.contains(.controlRoom)
  }
}

/// The session's own picture wins, then the longest folder that contains the project, then the default picture, then
/// initials. `keys` are the names under which a picture of the session may be kept, the best one first.
///
/// The owner is what a picture would have to be taken away from. It is nil for one that comes from further up.
public func resolveAvatar(
  session: SessionID, keys: [String], projectRoot: String, _ config: AvatarConfig, dir: URL
) -> (avatar: AvatarRef, owner: PictureOwner?) {
  if let own = keys.lazy.compactMap({ config.bySession[$0] }).first {
    return (.picture(own.picture(in: dir)), .session(session))
  }
  let folder = config.byFolder
    .filter { projectRoot == $0.key || projectRoot.hasPrefix($0.key == "/" ? "/" : $0.key + "/") }
    .max { $0.key.count < $1.key.count }
  if let folder {
    return (.picture(folder.value.picture(in: dir)), folder.key == projectRoot ? .project(projectRoot) : nil)
  }
  return (config.defaultPicture.map { .picture($0.picture(in: dir)) } ?? .initials(initials(projectRoot)), nil)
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
