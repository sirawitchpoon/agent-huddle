import Foundation

/// How much of the owner's Claude plan is used. The mod in `mod/` writes it after each turn of any session.
public struct PlanUsage: Sendable, Equatable {
  public struct Limit: Sendable, Equatable, Identifiable {
    /// `five_hour`, `seven_day`, or a name that a later Claude Code brings.
    public let kind: String
    public let percent: Double
    public let resetsAt: Date?
    public var id: String { kind }
    public init(kind: String, percent: Double, resetsAt: Date?) {
      self.kind = kind
      self.percent = percent
      self.resetsAt = resetsAt
    }
  }
  /// When the oldest of the figures was taken.
  public let at: Date
  public let limits: [Limit]
  public init(at: Date, limits: [Limit]) {
    self.at = at
    self.limits = limits
  }

  public static func parse(_ data: Data) -> PlanUsage? {
    guard let file = parseObject(data), let at = file.string("at").flatMap(date) else { return nil }
    var oldest = at
    let limits = file.objects("limits").compactMap { row -> Limit? in
      guard let kind = row.string("kind"), let percent = (row["percentUsed"] as? NSNumber)?.doubleValue,
        percent.isFinite, percent >= 0
      else { return nil }
      oldest = min(oldest, row.string("at").flatMap(date) ?? at)
      return Limit(kind: kind, percent: percent, resetsAt: row.string("resetsAt").flatMap(date))
    }
    return limits.isEmpty ? nil : PlanUsage(at: oldest, limits: limits)
  }

  /// Without the windows that have started over since. What they are at now is not known until the next turn.
  public func current(at now: Date) -> PlanUsage? {
    let left = limits.filter { $0.resetsAt.map { $0 > now } ?? true }
    return left.isEmpty ? nil : PlanUsage(at: at, limits: left)
  }

  private static func date(_ text: String) -> Date? {
    (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
      ?? (try? Date(text, strategy: .iso8601))
  }
}
