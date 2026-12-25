import Foundation

/// The Claude Code session UUID. Every source is joined on it.
public struct SessionID: Hashable, Sendable, Codable {
  public let raw: String
  public init(raw: String) { self.raw = raw }
}

/// Minted once per hook connection, so one id is one shim process is one prompt.
public struct RequestID: Hashable, Sendable, Codable {
  public let raw: UUID
  public init(raw: UUID = UUID()) { self.raw = raw }
}

// MARK: - Sessions

public enum SessionKind: Sendable, Equatable {
  case desktop(localID: String)
  case background(jobID: String)
  case terminal
}

public enum SessionState: Sendable, Equatable {
  case working
  case needsAnswer(Int)
  /// Claude waits for something the widget cannot answer. The text is Claude's own wording.
  case waiting(String)
  case idle, done, failed, gone

  var isActive: Bool {
    switch self {
    case .working, .needsAnswer, .waiting: true
    case .idle, .done, .failed, .gone: false
    }
  }
}

public struct Step: Sendable, Equatable {
  public enum Status: Sendable, Equatable { case pending, inProgress, completed }
  public var text: String
  public var status: Status
  /// Set only for steps that came from TaskCreate, which later calls refer to by id.
  public var taskID: String?
  public init(text: String, status: Status, taskID: String? = nil) {
    self.text = text
    self.status = status
    self.taskID = taskID
  }
}

public struct StepList: Sendable, Equatable {
  public var steps: [Step]
  public init(steps: [Step] = []) { self.steps = steps }

  public var progress: (done: Int, total: Int)? {
    steps.isEmpty ? nil : (steps.count { $0.status == .completed }, steps.count)
  }
}

public enum OpenTarget: Sendable, Equatable {
  case deepLink(URL)
  case terminalAttach(jobID: String)
  case none
}

public struct Session: Sendable, Equatable, Identifiable {
  public let id: SessionID
  public var kind: SessionKind
  public var title: String
  public var cwd: String
  /// The folder the session belongs to, with any worktree suffix removed.
  public var projectRoot: String
  public var state: SessionState
  public var nowDoing: String?
  public var lastCommand: String?
  public var steps: StepList
  public var avatar: AvatarRef
  /// Set when the picture belongs to exactly this session or this project. Nil for initials, the default picture and
  /// that of a folder further up.
  public var pictureOwner: PictureOwner?
  public var open: OpenTarget
  /// The computer it runs on, or nil for this Mac. Only sessions of this Mac can be answered here.
  public var host: String?

  public init(
    id: SessionID, kind: SessionKind, title: String, cwd: String, projectRoot: String,
    state: SessionState, nowDoing: String? = nil, lastCommand: String? = nil,
    steps: StepList = StepList(), avatar: AvatarRef, pictureOwner: PictureOwner? = nil, open: OpenTarget = .none,
    host: String? = nil
  ) {
    self.id = id
    self.kind = kind
    self.title = title
    self.cwd = cwd
    self.projectRoot = projectRoot
    self.state = state
    self.nowDoing = nowDoing
    self.lastCommand = lastCommand
    self.steps = steps
    self.avatar = avatar
    self.pictureOwner = pictureOwner
    self.open = open
    self.host = host
  }
}

// MARK: - Requests

public struct Question: Sendable, Equatable {
  public struct Option: Sendable, Equatable {
    public let label: String
    public let detail: String?
    public init(label: String, detail: String? = nil) {
      self.label = label
      self.detail = detail
    }
  }
  public let text: String
  public let header: String?
  public let options: [Option]
  public let multiSelect: Bool
  public init(text: String, header: String? = nil, options: [Option], multiSelect: Bool = false) {
    self.text = text
    self.header = header
    self.options = options
    self.multiSelect = multiSelect
  }
}

/// There is deliberately no "always allow": the widget never changes permission rules.
public enum Decision: Sendable, Equatable {
  case allow
  case deny(message: String?)
  /// Question text to the chosen labels.
  case answers([String: [String]])
}

public struct PendingRequest: Sendable, Equatable, Identifiable {
  public enum Body: Sendable, Equatable {
    case tool
    case question([Question])
    /// Shown, but answered in Claude only.
    case viewOnly
  }

  public enum Phase: Sendable, Equatable {
    /// The only phase in which an answer is accepted.
    case open
    /// Claude may no longer be asking. The text says why.
    case suspect(String)
    case sent(Decision)
    /// Answered on Claude's own prompt. `ran` is nil when the outcome is not known.
    case resolvedElsewhere(ran: Bool?)
    /// The hook left without a decision, so Claude's own prompt stays in charge.
    case released(Release)

    public var isClosed: Bool {
      switch self {
      case .open, .suspect: false
      case .sent, .resolvedElsewhere, .released: true
      }
    }
  }

  public enum Release: Sendable, Equatable {
    case dismissed, deadline, peerClosed, brokerStopping, unknownSession
  }

  public let id: RequestID
  public let session: SessionID
  /// Set when a subagent asks.
  public let agentType: String?
  /// The folder the tool will run in. It can differ from the session's own.
  public let cwd: String
  /// Why another hook stopped this call, when that is known.
  public let warning: String?
  public let toolName: String
  /// `tool_input.description`, which Bash calls carry.
  public let summary: String?
  /// Every field of the tool input with hidden characters written out. Shortened only when `body` is `viewOnly`.
  public let fullText: String
  public let body: Body
  /// SHA-256 of the tool name and input. An answer must echo it.
  public let digest: String
  /// The tool input exactly as Claude sent it, as canonical JSON.
  public let inputJSON: Data
  /// When the request became visible. Answers are refused for a moment after it.
  public var receivedAt: Date
  public var matchedToolUseID: String?
  public var phase: Phase

  public init(
    id: RequestID = RequestID(), session: SessionID, agentType: String? = nil, toolName: String,
    fullText: String, summary: String? = nil, body: Body = .tool, digest: String = "",
    inputJSON: Data = Data("{}".utf8), receivedAt: Date = Date(),
    matchedToolUseID: String? = nil, phase: Phase = .open, cwd: String = "", warning: String? = nil
  ) {
    self.id = id
    self.session = session
    self.agentType = agentType
    self.cwd = cwd
    self.warning = warning
    self.toolName = toolName
    self.summary = summary
    self.fullText = fullText
    self.body = body
    self.digest = digest
    self.inputJSON = inputJSON
    self.receivedAt = receivedAt
    self.matchedToolUseID = matchedToolUseID
    self.phase = phase
  }
}
