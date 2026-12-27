import Foundation
import HuddleCore

/// How far one transcript has been read, and what was in it. The file can be on this Mac or on another computer.
struct TranscriptTail: Sendable {
  private(set) var offset: UInt64 = 0
  private(set) var state = TranscriptState()

  /// Takes in what stands in the file from `start` on. A start before the place that was reached means that another
  /// file has taken its place. One after it leaves a gap, and can cut the first line in two. The remainder is not valid
  /// JSON, so the parser ignores it.
  mutating func add(_ bytes: Data, from start: UInt64) {
    if start < offset { state = TranscriptState() }
    offset = start
    // What follows the last newline is a line still being written, so it is left for the next call.
    guard let end = bytes.lastIndex(of: UInt8(ascii: "\n")) else { return }
    for line in bytes[...end].split(separator: UInt8(ascii: "\n")) {
      autoreleasepool { parseTranscriptLine(Data(line)).forEach { state.apply($0) } }
    }
    offset += UInt64(bytes.distance(from: bytes.startIndex, to: end) + 1)
  }
}
