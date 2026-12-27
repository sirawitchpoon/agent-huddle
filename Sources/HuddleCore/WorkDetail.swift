import Foundation

/// What the last rows of one piece of work tell beyond its record. They are rows of a transcript, which Claude Code does
/// not document either.
public struct WorkDetail: Sendable, Equatable {
  /// The last thing it did. To hand over what came of it is none.
  public let action: String?
  /// What it handed over, or else said last. Before it is over that can be a remark on the way.
  public let result: WorkResult?

  private static let most = (result: 30000, fields: 60, text: 300)

  /// The newest row comes last. One that makes no sense costs only itself.
  public init(rows: [Data]) {
    let blocks = rows.compactMap(parseObject).filter { $0.string("type") == "assistant" }
      .flatMap { $0.object("message")?.objects("content") ?? [] }
    let calls = blocks.reversed().filter { $0.string("type") == "tool_use" }
      .compactMap { block in block.string("name").map { (name: $0, input: block.object("input") ?? [:]) } }
    let handOver = ["SubagentHandback", "StructuredOutput"]
    action = calls.first { !handOver.contains($0.name) }
      .map { String(describe($0.name, $0.input).showingHiddenInProse.prefix(Self.most.text)) }
    // Claude can tell it something after that, and what it then says is only a reply. An answer that was turned down comes
    // before the one that counts, and must not take its place when that one says nothing we can show.
    if let last = calls.first(where: { handOver.contains($0.name) }) {
      result = last.name == "SubagentHandback" ? Self.text(last.input.string("message")) : Self.fields(last.input)
    } else {
      result = blocks.reversed().lazy.compactMap { $0.string("type") == "text" ? Self.text($0.string("text")) : nil }.first
    }
  }

  private static func text(_ text: String?) -> WorkResult? {
    guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    return .text(cut(text.showingHiddenInProse, to: most.result))
  }

  private static func cut(_ text: String, to length: Int) -> String {
    text.count > length ? text.prefix(max(0, length - 1)) + "…" : text
  }

  /// An object inside is left out: how many parts it has tells nobody anything. When there is nothing else, its parts are
  /// told.
  private static func fields(_ input: JSONObject) -> WorkResult? {
    if !input.isEmpty, input.values.allSatisfy({ $0 is JSONObject }) {
      let parts = input.flatMap { name, value in (value as? JSONObject ?? [:]).map { ("\(name).\($0)", $1) } }
      return fields(Dictionary(parts.filter { !($0.1 is JSONObject) }, uniquingKeysWith: { first, _ in first }))
    }
    var texts: [(name: String, text: String)] = []
    var others: [(rank: Int, field: WorkResult.Field)] = []
    for (name, value) in input {
      let name = String(name.showingHiddenInProse.prefix(most.text))
      func add(_ rank: Int, _ value: WorkResult.Field.Value) { others.append((rank, .init(name: name, value: value))) }
      switch value {
      case let text as String:
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { texts.append((name, text.showingHiddenInProse)) }
      case let number as NSNumber:
        // Swift takes a 1 for true as well, and true for a 1. A number can be too large to be one.
        if CFGetTypeID(number) == CFBooleanGetTypeID() { add(0, .flag(number.boolValue)) }
        else if number.doubleValue.isFinite { add(1, .number(number.doubleValue)) }
      case let list as [Any]: add(2, .count(list.count))
      default: break
      }
    }
    texts.sort { ($1.text.count, $0.name) < ($0.text.count, $1.name) }
    others.sort { ($0.rank, $0.field.name) < ($1.rank, $1.field.name) }
    // The short ones stay whole, and the long ones share what they leave.
    var left = most.result
    for index in texts.indices.reversed() {
      texts[index].text = cut(texts[index].text, to: left / (index + 1))
      left -= texts[index].text.count
    }
    let all = texts.map { WorkResult.Field(name: $0.name, value: .text($0.text)) } + others.map(\.field)
    return all.isEmpty ? nil : .fields(Array(all.prefix(most.fields)))
  }
}
