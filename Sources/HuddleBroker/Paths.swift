import Foundation

/// Every path the broker touches. Tests move them with environment variables.
public struct Paths: Sendable {
  /// Ours: the socket, `config.json`, imported pictures and the library.
  public var support: URL
  public var socket: URL
  /// Claude Code's own folder. Read only.
  public var claudeConfig: URL
  /// Claude Desktop's session files. Read only.
  public var desktopSessions: URL
  /// Nil when no `claude` was found.
  public var claude: URL?

  public var avatars: URL { support.appending(path: "avatars") }
  /// Pictures to choose from. The owner may put files here in Finder.
  public var library: URL { support.appending(path: "library") }
  public var config: URL { support.appending(path: "config.json") }
  /// Written by the usage mod.
  public var usage: URL { support.appending(path: "usage.json") }
  /// Where the hook entry in settings.json looks for the shim.
  public var hook: URL { support.appending(path: "bin/huddle-hook") }

  public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
    let home = FileManager.default.homeDirectoryForCurrentUser
    func path(_ variable: String, _ fallback: URL) -> URL {
      environment[variable].map { URL(filePath: $0) } ?? fallback
    }
    support = path("HUDDLE_HOME", home.appending(path: "Library/Application Support/AgentHuddle"))
    socket = path("HUDDLE_SOCKET", support.appending(path: "broker.sock"))
    claudeConfig = path("CLAUDE_CONFIG_DIR", home.appending(path: ".claude"))
    desktopSessions = path(
      "HUDDLE_DESKTOP_SESSIONS", home.appending(path: "Library/Application Support/Claude/claude-code-sessions"))
    claude = Paths.findClaude(path: environment["PATH"] ?? "", home: home)
  }

  /// An app opened from Finder gets a PATH without any of the usual install folders.
  static func findClaude(path: String, home: URL) -> URL? {
    let usual = [
      "/opt/homebrew/bin", home.path + "/.local/bin", "/usr/local/bin", home.path + "/.claude/local",
      home.path + "/.npm-global/bin", home.path + "/.bun/bin", home.path + "/.volta/bin",
    ]
    return (path.split(separator: ":").map(String.init) + usual)
      .map { URL(filePath: $0).appending(path: "claude") }
      .first { FileManager.default.isExecutableFile(atPath: $0.path) }
  }
}
