import Foundation
import HuddleCore
import SwiftUI

/// What somebody wrote about finished work, ready to be shown: Markdown without its marks, and nothing in it to click,
/// because another computer wrote it.
struct ResultText: Sendable, Equatable {
  /// All of it, in pieces of many lines, so that only those in sight have to be laid out. A long one takes a quarter of a
  /// second, and the floating window would stand still for that time too.
  let blocks: [AttributedString]
  /// Enough to fill the card while it is folded.
  let start: AttributedString
  /// `start` is not all of it.
  let isCut: Bool

  var isEmpty: Bool { blocks.isEmpty }

  /// How much shows while it is folded.
  static let lines = 8
  private static let most = 900
  /// In signs. A short line counts for more than it has, because to lay out a line takes its time whatever is in it.
  private static let (block, leastLine) = (3000, 40)

  init(_ result: WorkResult) {
    var lines = switch result {
    case .text(let text): Self.lines(text)
    case .fields(let fields): fields.flatMap(Self.lines)
    }
    while lines.last?.characters.isEmpty == true { lines.removeLast() }
    lines.removeSubrange(..<(lines.firstIndex { !$0.characters.isEmpty } ?? lines.endIndex))
    var (blocks, piece, count) = ([AttributedString](), [AttributedString](), 0)
    for line in lines.flatMap(Self.parts) {
      let size = max(line.characters.count, Self.leastLine)
      if count + size > Self.block, !piece.isEmpty {
        blocks.append(Self.joined(piece))
        (piece, count) = ([], 0)
      }
      piece.append(line)
      count += size
    }
    if !piece.isEmpty { blocks.append(Self.joined(piece)) }
    self.blocks = blocks
    // Empty lines are the first to go when there is not enough room.
    if lines.count > Self.lines { lines.removeAll { $0.characters.isEmpty } }
    // One line more than shows, so that the last one ends in "…".
    let first = Self.joined(lines.prefix(Self.lines + 1))
    let end = first.characters.index(first.startIndex, offsetBy: Self.most, limitedBy: first.endIndex) ?? first.endIndex
    start = AttributedString(first[..<end])
    isCut = lines.count > Self.lines + 1 || end < first.endIndex
  }

  /// A line that would be more than a block by itself, in parts that each end at a space where there is one.
  private static func parts(_ line: AttributedString) -> [AttributedString] {
    var (parts, rest) = ([AttributedString](), line[line.startIndex...])
    while let limit = rest.characters.index(rest.startIndex, offsetBy: block, limitedBy: rest.endIndex), limit < rest.endIndex {
      let space = rest.characters[..<limit].lastIndex(of: " ").flatMap { $0 > rest.startIndex ? $0 : nil }
      parts.append(AttributedString(rest[..<(space ?? limit)]))
      rest = rest[(space.map(rest.characters.index(after:)) ?? limit)...]
    }
    return parts + [AttributedString(rest)]
  }

  private static func joined(_ lines: some Sequence<AttributedString>) -> AttributedString {
    var text = AttributedString()
    for (index, line) in lines.enumerated() {
      if index > 0 { text.append(AttributedString("\n")) }
      text.append(line)
    }
    return text
  }

  private static func lines(_ text: String) -> [AttributedString] {
    var lines: [AttributedString] = []
    /// How many marks opened the code that this line is in.
    var fence: Int?
    for line in text.replacingOccurrences(of: "\r\n", with: "\n").showingHiddenInProse.split(separator: "\n", omittingEmptySubsequences: false) {
      let bare = line.drop { $0 == " " || $0 == "\t" }
      let marks = bare.prefix { $0 == "`" }.count
      let rest = bare.dropFirst(marks)
      // With another mark further on it is code within a line of prose, and with fewer than at the start a part of the code.
      if fence == nil, marks >= 3, !rest.contains("`") {
        fence = marks
      } else if let open = fence, marks >= open, rest.allSatisfy(\.isWhitespace) {
        fence = nil
      } else if fence != nil {
        var code = AttributedString(line)
        code.inlinePresentationIntent = .code
        lines.append(code)
      } else if bare.isEmpty {
        // One empty line parts as well as three do.
        if lines.last?.characters.isEmpty == false { lines.append(AttributedString()) }
      } else {
        lines.append(prose(bare, indent: line[..<bare.startIndex]))
      }
    }
    return lines
  }

  /// One line that is no code. Marks count only within a line, so a lone one cannot change the rest of the text.
  private static func prose(_ line: Substring, indent: Substring) -> AttributedString {
    let marks = line.prefix { $0 == "#" }.count
    if (1...6).contains(marks), line.dropFirst(marks).first == " " {
      return inline(line.dropFirst(marks + 1), adding: .stronglyEmphasized)
    }
    if ["- ", "* ", "+ "].contains(where: line.hasPrefix) { return AttributedString(indent + "• ") + inline(line.dropFirst(2)) }
    return AttributedString(indent) + inline(line)
  }

  /// Bold, italics and code. Everything else, links first of all, is left as its words.
  private static func inline(_ text: Substring, adding own: InlinePresentationIntent = []) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    var parsed = (try? AttributedString(markdown: String(text), options: options)) ?? AttributedString(text)
    // Something like `&#8238;` only now turns into the character that it stands for.
    let words = String(parsed.characters)
    if words.showingHiddenInProse != words { parsed = AttributedString(text) }
    var result = AttributedString()
    for run in parsed.runs {
      var piece = AttributedString(String(parsed[run.range].characters))
      let intent = (run.inlinePresentationIntent ?? []).union(own)
      if !intent.isEmpty { piece.inlinePresentationIntent = intent }
      result.append(piece)
    }
    return result
  }

  /// A part of an answer that has a shape: its name, and what it says on the same line when that is short.
  private static func lines(_ field: WorkResult.Field) -> [AttributedString] {
    var name = AttributedString(field.name.replacingOccurrences(of: "_", with: " ").showingHiddenInProse)
    name.foregroundColor = Night.quiet
    let value = switch field.value {
    case .text(let text): lines(text)
    case .flag(let isTrue): [AttributedString(isTrue ? "ใช่" : "ไม่ใช่")]
    case .number(let number): [AttributedString(number.formatted(.number.locale(Locale(identifier: "en_GB"))))]
    case .count(let count): [AttributedString("\(count) รายการ")]
    }
    if value.count == 1, value[0].characters.count < 40 { return [name + "  " + value[0]] }
    return [name] + value + [AttributedString()]
  }
}

/// Those that were read last. Each text is read once and away from the main thread, because a long one takes a while.
@MainActor enum ResultCache {
  private static var kept: [(result: WorkResult, text: ResultText)] = []
  private static let most = 40

  static func cached(_ result: WorkResult) -> ResultText? { kept.first { $0.result == result }?.text }

  static func load(_ result: WorkResult) async -> ResultText {
    if let hit = cached(result) { return hit }
    let text = await Task.detached(priority: .userInitiated) { ResultText(result) }.value
    kept.append((result, text))
    if kept.count > most { kept.removeFirst() }
    return text
  }
}
