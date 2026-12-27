import Foundation

/// Another computer whose sessions can be shown beside those of this Mac.
public struct RemoteHost: Sendable, Equatable, Identifiable {
  public enum Contact: Sendable, Equatable {
    /// Off, or still waiting for the first reply.
    case never
    case ok
    /// Since the first try that failed after the last reply.
    case unreachable(since: Date)
  }
  /// What the owner's ssh calls it.
  public let name: String
  public var isOn: Bool
  public var contact: Contact
  public var id: String { name }
  public init(name: String, isOn: Bool, contact: Contact = .never) {
    self.name = name
    self.isOn = isOn
    self.contact = contact
  }
}

/// A host name goes to a command line, so nothing in it may look like an option or mean something to a shell.
public func isHostName(_ name: String) -> Bool {
  name.wholeMatch(of: /[A-Za-z0-9._@][A-Za-z0-9._@-]*/) != nil
}

/// The computers that an ssh config names one by one, in its order. A pattern stands for many, and a host whose user is
/// `git` takes pushes and runs nothing.
public func sshHostNames(in config: String) -> [String] {
  var blocks: [[String]] = []
  for line in config.split(whereSeparator: \.isNewline) {
    let words = line.split { " \t=\"".contains($0) }.map(String.init).prefix { !$0.hasPrefix("#") }
    switch words.first?.lowercased() {
    case "host": blocks.append(words.dropFirst().filter(isHostName))
    case "match": blocks.append([])
    case "user" where words.last == "git" && !blocks.isEmpty: blocks[blocks.count - 1] = []
    default: break
    }
  }
  return blocks.joined().withoutRepeats
}

extension Sequence where Element: Hashable {
  /// The first of each, in the same order.
  package var withoutRepeats: [Element] {
    var seen: Set<Element> = []
    return filter { seen.insert($0).inserted }
  }
}
