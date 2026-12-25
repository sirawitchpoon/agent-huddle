import Foundation

public enum RequestEvent: Sendable, Equatable {
  case answer(Decision, digest: String)
  case writeOK, writeFailed
  /// The transcript shows the tool call this request is about.
  case matched(toolUseID: String)
  /// The transcript is readable but the tool call is not in it.
  case unmatched
  case transcriptResult(toolUseID: String, ran: Bool)
  /// No person can see a prompt for this, as in a `claude -p` run.
  case unattended
  case peerClosed, notWaiting, turnEnded, deadline, dismiss, brokerStopping
}

public enum RequestEffect: Sendable, Equatable {
  /// Write these bytes on the request's own connection, then close it.
  case write(Data)
  /// Close the connection without writing.
  case close
  case none
}

/// The whole life of a request. Bytes are produced only by the first answer while `open`.
public func step(
  _ request: PendingRequest, _ event: RequestEvent, now: Date, armDelay: TimeInterval
) -> (PendingRequest, RequestEffect, AnswerResult?) {
  var next = request

  func become(_ phase: PendingRequest.Phase, _ effect: RequestEffect = .close, _ result: AnswerResult? = nil)
    -> (PendingRequest, RequestEffect, AnswerResult?)
  {
    next.phase = phase
    return (next, effect, result)
  }

  switch (request.phase, event) {
  case (.open, .answer(let decision, let digest)):
    if digest != request.digest { return (request, .none, .digestMismatch) }
    // A row can appear under the pointer in the middle of a click.
    if now.timeIntervalSince(request.receivedAt) < armDelay { return (request, .none, .tooSoon) }
    guard let bytes = HookCodec.output(decision, for: request) else { return (request, .none, .notAnswerable) }
    return become(.sent(decision), .write(bytes), .sent)

  case (.suspect, .answer): return (request, .none, .notAnswerable)
  case (_, .answer): return (request, .none, .alreadyClosed(request.phase))

  case (.sent, .writeFailed):
    return become(.released(.peerClosed), .close, .alreadyClosed(.released(.peerClosed)))

  case (.sent, _), (.resolvedElsewhere, _), (.released, _): return (request, .none, nil)

  case (.open, .matched(let id)), (.suspect, .matched(let id)):
    next.matchedToolUseID = id
    return become(.open, .none)
  case (_, .unmatched): return become(.suspect("Claude may not be asking this any more"), .none)
  case (_, .notWaiting): return become(.suspect("Claude is no longer waiting"), .none)
  case (_, .turnEnded): return become(.suspect("The turn has ended"), .none)

  case (_, .transcriptResult(let id, let ran)):
    return id == request.matchedToolUseID ? become(.resolvedElsewhere(ran: ran)) : (request, .none, nil)

  case (_, .unattended): return become(.released(.unknownSession))
  case (_, .peerClosed): return become(.released(.peerClosed))
  case (_, .deadline): return become(.released(.deadline))
  case (_, .dismiss): return become(.released(.dismissed))
  case (_, .brokerStopping): return become(.released(.brokerStopping))
  case (_, .writeOK), (_, .writeFailed): return (request, .none, nil)
  }
}
