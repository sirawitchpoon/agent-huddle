import Foundation
import HuddleCore
import Testing

@Suite struct RequestMachineTests {
  private let start = Date(timeIntervalSince1970: 1000)

  private func make(_ phase: PendingRequest.Phase, matched: String? = "t1") throws -> PendingRequest {
    var made = try request(tool: "Bash", input: bash, at: start)
    made.phase = phase
    made.matchedToolUseID = matched
    return made
  }
  private func run(_ request: PendingRequest, _ event: RequestEvent, after: TimeInterval = 5)
    -> (PendingRequest, RequestEffect, AnswerResult?)
  {
    step(request, event, now: start.addingTimeInterval(after), armDelay: 0.5)
  }

  static let closed: [PendingRequest.Phase] = [
    .sent(.allow), .resolvedElsewhere(ran: true), .released(.dismissed), .released(.deadline), .released(.peerClosed),
    .released(.brokerStopping), .released(.unknownSession),
  ]
  static let suspect = PendingRequest.Phase.suspect("why")

  @Test func firstAnswerWritesTheDecision() throws {
    let open = try make(.open)
    let (next, effect, result) = run(open, .answer(.allow, digest: open.digest))
    #expect(next.phase == .sent(.allow) && result == .sent)
    #expect(effect == .write(try #require(HookCodec.output(.allow, for: open))))
    // The second answer, whatever it says, gets no bytes.
    let (after, again, second) = run(next, .answer(.deny(message: nil), digest: open.digest))
    #expect(after == next && again == .none && second == .alreadyClosed(.sent(.allow)))
  }

  @Test func answersThatAreNotAccepted() throws {
    let open = try make(.open)
    #expect(run(open, .answer(.allow, digest: "other")) == (open, .none, .digestMismatch))
    #expect(run(open, .answer(.allow, digest: open.digest), after: 0.4) == (open, .none, .tooSoon))
    #expect(run(open, .answer(.answers([:]), digest: open.digest)) == (open, .none, .notAnswerable))
    let suspect = try make(Self.suspect)
    #expect(run(suspect, .answer(.allow, digest: open.digest)) == (suspect, .none, .notAnswerable))
  }

  @Test(arguments: closed) func aClosedRequestNeverChangesNorWrites(phase: PendingRequest.Phase) throws {
    let request = try make(phase)
    let events: [RequestEvent] = [
      .writeOK, .matched(toolUseID: "t1"), .unmatched, .transcriptResult(toolUseID: "t1", ran: true), .unattended,
      .peerClosed, .notWaiting, .turnEnded, .deadline, .dismiss, .brokerStopping,
    ]
    for event in events { #expect(run(request, event) == (request, .none, nil), "\(event)") }
    #expect(run(request, .answer(.allow, digest: request.digest)) == (request, .none, .alreadyClosed(phase)))
    if case .sent = phase { return }
    #expect(run(request, .writeFailed) == (request, .none, nil))
  }

  @Test func aFailedWriteIsReportedAsClosed() throws {
    let (next, effect, result) = run(try make(.sent(.allow)), .writeFailed)
    #expect(next.phase == .released(.peerClosed) && effect == .close)
    #expect(result == .alreadyClosed(.released(.peerClosed)))
  }

  /// Every other event, from both live phases. All of them close silently or write nothing.
  @Test(arguments: [PendingRequest.Phase.open, suspect]) func liveRequests(phase: PendingRequest.Phase) throws {
    let table: [(RequestEvent, PendingRequest.Phase, RequestEffect)] = [
      (.transcriptResult(toolUseID: "t1", ran: true), .resolvedElsewhere(ran: true), .close),
      (.transcriptResult(toolUseID: "t1", ran: false), .resolvedElsewhere(ran: false), .close),
      (.transcriptResult(toolUseID: "other", ran: true), phase, .none),
      (.unattended, .released(.unknownSession), .close),
      (.peerClosed, .released(.peerClosed), .close),
      (.deadline, .released(.deadline), .close),
      (.dismiss, .released(.dismissed), .close),
      (.brokerStopping, .released(.brokerStopping), .close),
      (.matched(toolUseID: "t2"), .open, .none),
      (.writeOK, phase, .none), (.writeFailed, phase, .none),
    ]
    for (event, expected, expectedEffect) in table {
      let (next, effect, result) = run(try make(phase), event)
      #expect(next.phase == expected && effect == expectedEffect && result == nil, "\(event)")
    }
    for event in [RequestEvent.unmatched, .notWaiting, .turnEnded] {
      let (next, effect, _) = run(try make(phase), event)
      guard case .suspect = next.phase else { Issue.record("\(event) gave \(next.phase)"); continue }
      #expect(effect == .none)
    }
  }
}
