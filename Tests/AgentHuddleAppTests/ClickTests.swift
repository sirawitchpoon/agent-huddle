import AppKit
import HuddleCore
import SwiftUI
import Testing

@testable import AgentHuddleApp

/// Sends real mouse events to the real window. What matters here is which click may approve something.
@MainActor @Suite(.serialized)
struct ClickTests {
  @Test func allowAnswersTheRequestOnScreen() async throws {
    let screen = Screen(requests: [.bash("one", "make build")])
    await screen.settle()
    try screen.click("Allow")
    await screen.settle(0.2)
    #expect(await screen.broker.answers == ["one: allow"])
  }

  @Test func denyAnswersTheRequestOnScreen() async throws {
    let screen = Screen(requests: [.bash("one", "make build")])
    await screen.settle()
    try screen.click("Deny")
    await screen.settle(0.2)
    #expect(await screen.broker.answers == ["one: deny(message: nil)"])
  }

  @Test func aClickRightAfterARequestAppearsDoesNothing() async throws {
    let screen = Screen(requests: [.bash("one", "make build")])
    await screen.settle(0.15)
    try screen.click("Allow")
    await screen.settle(0.2)
    #expect(await screen.broker.answers.isEmpty)
  }

  /// The second request takes the place of the first, so both clicks hit an Allow button.
  @Test func aDoubleClickApprovesOnlyTheRequestThatWasRead() async throws {
    let screen = Screen(requests: [.bash("one", "make build"), .bash("two", "rm -rf build")])
    await screen.settle()
    let spot = try screen.centre(of: "Allow")
    screen.click(at: spot)
    await screen.settle(0.12)
    #expect(screen.store.waiting.count == 1)
    screen.click(at: spot)
    await screen.settle(0.2)
    #expect(await screen.broker.answers == ["one: allow"])
    await screen.settle(0.7)
    try screen.click("Allow")
    await screen.settle(0.2)
    #expect(await screen.broker.answers == ["one: allow", "two: allow"])
  }

  @Test func aLongCommandMustBeReadToTheEndFirst() async throws {
    let long = (1...60).map { "echo \($0)" }.joined(separator: "\n") + "\nrm -rf build"
    let screen = Screen(requests: [.bash("one", long)])
    await screen.settle()
    try screen.click("Allow")
    await screen.settle(0.2)
    #expect(await screen.broker.answers.isEmpty)
    try screen.scrollTextToEnd()
    await screen.settle(0.3)
    try screen.click("Allow")
    await screen.settle(0.2)
    #expect(await screen.broker.answers == ["one: allow"])
  }

  /// Options are stacked, so one click must never be enough to send one.
  @Test func anOptionIsSentOnlyWithTheSendButton() async throws {
    let screen = Screen(requests: [.question("one", [("Where?", ["Here", "There"], false)])])
    await screen.settle()
    try screen.click("There")
    await screen.settle(0.2)
    #expect(await screen.broker.answers.isEmpty)
    try screen.click("ส่งคำตอบ")
    await screen.settle(0.2)
    #expect(await screen.broker.answers == [#"one: answers(["Where?": ["There"]])"#])
  }

  /// Near the bottom of the screen the window grows upwards, which slides every button.
  @Test func buttonsLockAgainWhenTheWindowMoves() async throws {
    let screen = Screen(requests: [.bash("one", "make build")])
    await screen.settle()
    screen.store.windowTop.y += 40
    await screen.settle(0.1)
    try screen.click("Allow")
    await screen.settle(0.2)
    #expect(await screen.broker.answers.isEmpty)
    await screen.settle(0.6)
    try screen.click("Allow")
    await screen.settle(0.2)
    #expect(await screen.broker.answers == ["one: allow"])
  }

  /// "Open" and "Allow" sit in the same place, and a request can go back from doubtful to open.
  @Test func openTurningIntoAllowIsNotAClickOnAllow() async throws {
    let screen = Screen(requests: [.bash("one", "make build")], canOpen: true)
    await screen.settle()
    let allow = try screen.centre(of: "Allow")
    await screen.broker.setPhase(.suspect("?"))
    await screen.settle()
    await screen.broker.setPhase(.open)
    await screen.settle(0.08)
    screen.click(at: allow)
    await screen.settle(0.2)
    #expect(await screen.broker.answers.isEmpty)
    await screen.settle(0.6)
    screen.click(at: allow)
    await screen.settle(0.2)
    #expect(await screen.broker.answers == ["one: allow"])
  }

  @Test(arguments: [0.1, 0.3, 0.5]) func aChangeThatGoesBackAtOnceLocksToo(away: Double) async throws {
    let screen = Screen(requests: [.bash("one", "make build")], canOpen: true)
    await screen.settle()
    let allow = try screen.centre(of: "Allow")
    await screen.broker.setPhase(.suspect("?"))
    await screen.settle(away)
    await screen.broker.setPhase(.open)
    await screen.settle(0.08)
    screen.click(at: allow)
    await screen.settle(0.2)
    #expect(await screen.broker.answers.isEmpty)
  }

  @Test func aWindowThatMovesAwayAndBackLocksToo() async throws {
    let screen = Screen(requests: [.bash("one", "make build")])
    await screen.settle()
    let allow = try screen.centre(of: "Allow")
    screen.store.windowTop.y += 40
    await screen.settle(0.15)
    screen.store.windowTop.y -= 40
    await screen.settle(0.05)
    screen.click(at: allow)
    await screen.settle(0.2)
    #expect(await screen.broker.answers.isEmpty)
  }

  @Test(arguments: [HuddleStore.Mode.panel, .strip]) func aNoticeMovesNothing(mode: HuddleStore.Mode) async throws {
    let screen = Screen(requests: [.bash("one", "make build")], mode: mode)
    await screen.settle()
    let before = try screen.centre(of: "Allow")
    screen.store.open(try #require(screen.store.snapshot.sessions.first))  // cannot be opened, so it says so
    await screen.settle(0.3)
    #expect(screen.store.notice != nil)
    #expect(try screen.centre(of: "Allow") == before)
  }

  @Test func severalQuestionsAreSentTogether() async throws {
    let screen = Screen(requests: [.question("one", [("Where?", ["Here", "There"], false), ("Which?", ["A", "B", "C"], true)])])
    await screen.settle()
    for label in ["Here", "There", "A", "C"] {
      try screen.click(label)
      await screen.settle(0.1)
    }
    #expect(await screen.broker.answers.isEmpty)
    try screen.click("ส่งคำตอบ")
    await screen.settle(0.2)
    let sent = await screen.broker.decisions.first
    #expect(sent == .answers(["Where?": ["There"], "Which?": ["A", "C"]]))
  }

  @Test func theButtonsSwitchBetweenPanelStripAndHidden() async throws {
    let screen = Screen(requests: [])
    await screen.settle(0.3)
    try screen.click("ย่อเป็นแถบบน")
    await screen.settle(0.3)
    #expect(screen.store.mode == .strip)
    try screen.click("ขยายเป็นแผง")
    await screen.settle(0.3)
    #expect(screen.store.mode == .panel)
    try screen.click("เก็บขึ้น menu bar")
    #expect(screen.store.mode == .hidden)
    #expect(!screen.store.showsWindow)
    screen.store.iconClicked()
    await screen.settle(0.3)
    #expect(screen.store.showsWindow && screen.store.mode == .hidden)
    try screen.click("ลอยเป็นแผง")
    #expect(screen.store.mode == .panel)
  }

  // MARK: In the menu bar

  @Test func thePanelUnderTheIconAnswersToo() async throws {
    let screen = Screen(requests: [.bash("one", "make build")], mode: .hidden)
    screen.store.iconClicked()
    await screen.settle()
    try screen.click("Allow")
    await screen.settle(0.2)
    #expect(await screen.broker.answers == ["one: allow"])
  }

  /// Closing and opening brings the same buttons back to the same place.
  @Test func openingFromTheIconLocksTheButtonsAgain() async throws {
    let screen = Screen(requests: [.bash("one", "make build")], mode: .hidden)
    screen.store.iconClicked()
    await screen.settle()
    let allow = try screen.centre(of: "Allow")
    screen.store.iconClicked()
    await screen.settle(0.1)
    screen.store.iconClicked()
    await screen.settle(0.1)
    screen.click(at: allow)
    await screen.settle(0.2)
    #expect(await screen.broker.answers.isEmpty)
  }

  @Test func aClickElsewhereClosesThePanelButNotAnEditor() async throws {
    let screen = Screen(requests: [], mode: .hidden)
    screen.store.iconClicked()
    screen.store.clickedElsewhere()
    #expect(!screen.store.showsWindow)
    screen.store.editLook()
    screen.store.clickedElsewhere()
    #expect(screen.store.showsWindow && screen.store.route == .look)
    screen.store.mode = .panel
    screen.store.clickedElsewhere()
    #expect(screen.store.showsWindow)
  }

  @Test func theAppCanBeRenamed() async throws {
    let screen = Screen(requests: [])
    await screen.settle(0.3)
    try screen.click("เปลี่ยนชื่อและรูปแอป")
    await screen.settle(0.3)
    try screen.type("  ห้องพักนกฮูก ")
    await screen.settle(0.1)
    try screen.click("บันทึก")
    await screen.settle(0.3)
    #expect(await screen.broker.look == AppLook(name: "ห้องพักนกฮูก"))
    #expect(screen.store.snapshot.look.name == "ห้องพักนกฮูก" && screen.store.route == .home)
  }

  @Test func aNameIsNotLostWhenThePictureCannotBeUsed() async throws {
    let screen = Screen(requests: [], mode: .strip)
    await screen.broker.refusePictures()
    screen.store.route = .look
    await screen.settle(0.3)
    try screen.click("บันทึก")
    await screen.settle(0.2)
    #expect(screen.store.route == .look && screen.store.notice != nil)
    try screen.click("ยกเลิก")
    #expect(screen.store.route == .home)
  }

  @Test func theStripAnswersToo() async throws {
    let screen = Screen(requests: [.bash("one", "make build")], mode: .strip)
    await screen.settle()
    try screen.click("Allow")
    await screen.settle(0.2)
    #expect(await screen.broker.answers == ["one: allow"])
  }
}

// MARK: Support

/// Records answers and removes the answered request, as the real broker does.
actor RecordingBroker: HuddleBroker {
  private(set) var answers: [String] = []
  private(set) var decisions: [Decision] = []
  private(set) var look = AppLook()
  private var requests: [PendingRequest]
  private var revision: UInt64 = 0
  private var listener: AsyncStream<Snapshot>.Continuation?

  private let canOpen: Bool

  init(_ requests: [PendingRequest], canOpen: Bool = false) {
    self.requests = requests
    self.canOpen = canOpen
  }

  func setPhase(_ phase: PendingRequest.Phase) {
    for index in requests.indices { requests[index].phase = phase }
    publish()
  }

  nonisolated func snapshots() -> AsyncStream<Snapshot> {
    let (stream, continuation) = AsyncStream<Snapshot>.makeStream()
    Task { await attach(continuation) }
    return stream
  }

  private func attach(_ continuation: AsyncStream<Snapshot>.Continuation) {
    listener = continuation
    publish()
  }

  func answer(_ id: RequestID, _ decision: Decision, seenDigest: String) -> AnswerResult {
    guard let index = requests.firstIndex(where: { $0.id == id }) else { return .notAnswerable }
    let request = requests.remove(at: index)
    answers.append("\(request.session.raw): \(decision)")
    decisions.append(decision)
    publish()
    return .sent
  }

  func dismiss(_ id: RequestID) {}
  func setAvatar(_ image: URL?, crop: AvatarCrop, forFolder folder: String?) {}
  private var refuses = false
  func refusePictures() { refuses = true }

  func setLook(_ look: AppLook) throws {
    if refuses { throw CocoaError(.fileReadCorruptFile) }
    self.look = look
    publish()
  }

  private func publish() {
    revision += 1
    let sessions = requests.map { request in
      Session(
        id: request.session, kind: .terminal, title: "Session \(request.session.raw)", cwd: "/x", projectRoot: "/x",
        state: .needsAnswer(1), nowDoing: nil, lastCommand: nil, steps: StepList(steps: []), avatar: .initials("XX"),
        open: canOpen ? .deepLink(URL(string: "about:blank")!) : .none)
    }
    listener?.yield(Snapshot(revision: revision, sessions: sessions, requests: requests, look: look))
  }
}

extension PendingRequest {
  @MainActor private static var age = 100.0

  /// Made earlier is asked earlier, so requests show in the order the test lists them.
  @MainActor private static func make(_ session: String, _ tool: String, _ text: String, _ body: Body) -> PendingRequest {
    age -= 1
    return PendingRequest(
      id: RequestID(), session: SessionID(raw: session), agentType: nil, toolName: tool, fullText: text, summary: nil,
      body: body, digest: "d", receivedAt: Date(timeIntervalSinceNow: -age), matchedToolUseID: nil, phase: .open)
  }

  @MainActor static func bash(_ session: String, _ command: String) -> PendingRequest {
    make(session, "Bash", command, .tool)
  }

  @MainActor static func question(_ session: String, _ questions: [(String, [String], Bool)]) -> PendingRequest {
    make(session, "AskUserQuestion", "", .question(questions.map { text, labels, multi in
      Question(text: text, header: nil, options: labels.map { .init(label: $0, detail: nil) }, multiSelect: multi)
    }))
  }
}

@MainActor
final class Screen {
  let broker: RecordingBroker
  let store: HuddleStore
  private let window = FloatingWindow()
  private var following: Task<Void, Never>?

  init(requests: [PendingRequest], mode: HuddleStore.Mode = .panel, canOpen: Bool = false) {
    // SwiftUI builds its accessibility elements only once an assistive app announces itself like this.
    NSApplication.shared.perform(
      NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
    broker = RecordingBroker(requests, canOpen: canOpen)
    store = HuddleStore(broker: broker)
    store.mode = mode
    let host = NSHostingView(rootView: RootView(store: store) { _ in })
    host.sizingOptions = []
    window.contentView = host
    window.setFrame(CGRect(x: 0, y: 0, width: 760, height: 900), display: true)
    window.alphaValue = 0.01
    window.orderFrontRegardless()
    following = Task { [store] in await store.follow() }
  }

  isolated deinit {
    following?.cancel()
    window.orderOut(nil)
  }

  /// Long enough by default for layout and for the dead time of a new request.
  func settle(_ seconds: Double = 1.0) async { try? await Task.sleep(for: .seconds(seconds)) }

  func click(_ label: String) throws { click(at: try centre(of: label)) }

  func click(at point: CGPoint) {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
      window.sendEvent(event!)
    }
  }

  /// Types into the only text field, as the keyboard would.
  func type(_ text: String) throws {
    func fields(_ view: NSView) -> [NSTextField] {
      view.subviews.flatMap(fields) + ((view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? [])
    }
    guard let field = fields(window.contentView!).first, window.makeFirstResponder(field),
      let editor = field.currentEditor() as? NSTextView
    else { throw NotFound(label: "text field", seen: []) }
    editor.insertText(text, replacementRange: editor.selectedRange())
  }

  struct NotFound: Error { let label: String, seen: [String] }

  /// Finds the button by the label a screen reader would read out.
  func centre(of label: String) throws -> CGPoint {
    var seen: [String] = []
    func search(_ element: AnyObject) -> CGRect? {
      let names = [element.accessibilityLabel?(), element.accessibilityTitle?()].compactMap { $0 ?? nil }
      if element.accessibilityRole?() == .button {
        seen += names
        if names.contains(where: { $0 == label || $0.hasPrefix(label + ",") }) { return element.accessibilityFrame?() }
      }
      for child in (element.accessibilityChildren?() ?? nil) ?? [] {
        if let hit = search(child as AnyObject) { return hit }
      }
      return nil
    }
    guard let frame = search(window.contentView!) else { throw NotFound(label: label, seen: seen) }
    return window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
  }

  /// Scrolls the innermost text block that has more to show.
  func scrollTextToEnd() throws {
    func scrollViews(_ view: NSView) -> [NSScrollView] {
      view.subviews.flatMap(scrollViews) + ((view as? NSScrollView).map { [$0] } ?? [])
    }
    guard let view = scrollViews(window.contentView!).first(where: {
      ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 1
    }), let document = view.documentView else { throw NotFound(label: "scroll view", seen: []) }
    view.contentView.scroll(to: CGPoint(x: 0, y: document.frame.height - view.contentView.bounds.height))
    view.reflectScrolledClipView(view.contentView)
  }
}
