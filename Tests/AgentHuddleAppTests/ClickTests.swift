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

  /// Text is measured again when its column changes, for example when a scroll bar takes room from it.
  @Test func textThatGrowsHasToBeReadToItsNewEnd() async throws {
    @MainActor final class Reading { var done = false }
    let reading = Reading()
    let words = (1...40).map { "word\($0)" }.joined(separator: " ")
    let window = FloatingWindow()
    window.contentView = NSHostingView(rootView: CodeBlock(
      text: words, readToEnd: Binding(get: { reading.done }, set: { reading.done = $0 })))
    window.keepOutOfTheWay()
    defer { window.orderOut(nil) }
    window.setFrame(CGRect(x: 0, y: 0, width: 500, height: 400), display: true)
    window.orderFrontRegardless()
    try await Task.sleep(for: .seconds(0.4))
    #expect(reading.done)
    window.setFrame(CGRect(x: 0, y: 0, width: 180, height: 400), display: true)
    try await Task.sleep(for: .seconds(0.4))
    #expect(!reading.done)
    try Screen.scrollTextToEnd(in: window.contentView!)
    try await Task.sleep(for: .seconds(0.4))
    #expect(reading.done)
  }

  /// A new request is put in above the rows, and the list stays scrolled. Allow can then show without its command.
  @Test func aCommandScrolledOutOfSightCannotBeAllowed() async throws {
    let screen = Screen(requests: [.bash("one", "make build")])
    await screen.settle(0.3)
    var next = screen.store.snapshot
    next.sessions += (0..<20).map {
      Session(id: SessionID(raw: "w\($0)"), kind: .terminal, title: "Work \($0)", cwd: "/", projectRoot: "/", state: .working, avatar: .initials("WO"))
    }
    screen.store.apply(next)
    await screen.settle()
    // The heading and the command are out of sight, the buttons are not.
    try screen.scrollList(to: 130)
    await screen.settle()
    try screen.click("Allow")
    await screen.settle(0.2)
    #expect(await screen.broker.answers.isEmpty)
    try screen.scrollList(to: 0)
    await screen.settle(0.2)
    try screen.click("Allow")
    await screen.settle(0.2)
    #expect(await screen.broker.answers.isEmpty)
    await screen.settle()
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
    let page = HuddleStore.Route.picture(SessionID(raw: "one"))
    screen.store.route = page
    screen.store.clickedElsewhere()
    #expect(screen.store.showsWindow && screen.store.route == page)
    screen.store.mode = .panel
    screen.store.clickedElsewhere()
    #expect(screen.store.showsWindow)
  }

  @Test func theAppCanBeRenamed() async throws {
    let screen = Screen(requests: [])
    await screen.settle(0.3)
    try screen.click("ตั้งค่า")
    await screen.settle(0.3)
    try screen.type("  ห้องพักนกฮูก ")
    await screen.settle(0.1)
    try screen.click("บันทึก")
    await screen.settle(0.3)
    #expect(await screen.broker.look == AppLook(name: "ห้องพักนกฮูก"))
    #expect(screen.store.snapshot.look.name == "ห้องพักนกฮูก" && screen.store.route == .home)
  }

  /// It saves at once. The button of the page belongs to the name and the pictures.
  @Test(arguments: [HuddleStore.Mode.panel, .strip]) func aComputerIsSwitchedOnAndOff(mode: HuddleStore.Mode) async throws {
    let screen = Screen(requests: [], mode: mode)
    for name in ["studio", "attic"] { await screen.broker.addHost(name) }
    screen.store.route = .look
    await screen.settle(0.4)
    try screen.click("attic", role: .checkBox)
    await screen.settle(0.4)
    #expect(await screen.broker.hosts.map(\.isOn) == [false, true])
    try screen.click("attic", role: .checkBox)
    await screen.settle(0.4)
    #expect(await screen.broker.hosts.map(\.isOn) == [false, false])
    #expect(screen.store.route == .look)
  }

  @Test func aLongListOfComputersIsFoldedAway() async throws {
    let screen = Screen(requests: [])
    for number in 1...9 { await screen.broker.addHost("box\(number)") }
    await screen.broker.setHost("box8", on: true)
    screen.store.route = .look
    await screen.settle(0.4)
    _ = try screen.centre(of: "box8", role: .checkBox)
    #expect(throws: Screen.NotFound.self) { try screen.centre(of: "box2", role: .checkBox) }
    try screen.click("เลือกเครื่องอื่นอีก")
    await screen.settle(0.3)
    _ = try screen.centre(of: "box2", role: .checkBox)
  }

  @Test(arguments: [HuddleStore.Mode.panel, .strip])
  func twoRoomsOfOneNameAreToldApartByTheComputer(mode: HuddleStore.Mode) async throws {
    let screen = Screen(requests: [], mode: mode)
    await screen.settle(0.2)
    screen.store.apply(Snapshot(revision: 9, sessions: [nil, "studio"].map { host in
      Session(
        id: SessionID(raw: host ?? "here"), kind: .terminal, title: "Shop", cwd: "/", projectRoot: "/", state: .idle,
        avatar: .initials("SH"), host: host)
    }))
    await screen.settle(0.3)
    try screen.click("Shop · studio")
    #expect(screen.store.route == .session(SessionID(raw: "studio")))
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

  /// The pictures grow under the pointer. The request below them must not move by a point, or its buttons would lock.
  @Test func thePictureBarGrowsWithoutMovingTheRequest() async throws {
    let screen = Screen(requests: [.bash("one", "make build"), .bash("two", "ls")], mode: .strip)
    await screen.settle()
    let allow = try screen.centre(of: "Allow")
    let picture = try screen.centre(of: "Session two")
    try screen.pointAtPictures(x: 60)
    await screen.settle(0.6)
    #expect(try screen.centre(of: "Session two") != picture)
    #expect(try screen.centre(of: "Allow") == allow)
    screen.click(at: allow)
    await screen.settle(0.2)
    #expect(await screen.broker.answers == ["one: allow"])
  }

  /// A picture that has grown has to answer a click over its whole width.
  @Test(arguments: [-19, 0, 19] as [CGFloat]) func aGrownPictureIsClickableToItsEdge(offset: CGFloat) async throws {
    let screen = Screen(requests: (0..<5).map { .bash("s\($0)", "ls") }, mode: .strip)
    // The bar slides when the pictures arrive and again when the card closes.
    await screen.settle()
    screen.store.stripCollapsed = true
    await screen.settle()
    let middle = try screen.centre(of: "Session s2")
    let neighbour = try screen.centre(of: "Session s0")
    try screen.pointAtPictures(x: 2 * 52 + 26 + offset)
    await screen.settle(0.6)
    // Without this the test would also pass on pictures that never grew.
    #expect(try screen.centre(of: "Session s0") != neighbour)
    screen.click(at: CGPoint(x: middle.x + offset, y: middle.y))
    await screen.settle(0.2)
    #expect(screen.store.route == .session(SessionID(raw: "s2")))
  }

  /// The pointer stands still while sessions end. From five to four it ends up beside the pictures, from five to three it
  /// is over another spot, because the bar stays centred.
  @Test(arguments: [(255, 4, nil), (182, 3, 130)] as [(CGFloat, Int, CGFloat?)])
  func thePicturesNoticeWhenTheBarMoves(pointer: CGFloat, left: Int, then: CGFloat?) async throws {
    let screen = Screen(requests: [], mode: .strip)
    await screen.settle(0.3)
    func show(_ count: Int) async {
      var next = screen.store.snapshot
      next.sessions = (0..<count).map {
        Session(id: SessionID(raw: "w\($0)"), kind: .terminal, title: "Work \($0)", cwd: "/", projectRoot: "/", state: .working, avatar: .initials("WO"))
      }
      screen.store.apply(next)
      await screen.settle(0.8)
    }
    await show(5)
    try screen.pointAtPictures(x: pointer)
    await screen.settle(0.6)
    await show(left)
    let math = DockMath(widths: Array(repeating: 52, count: left), pointer: then ?? 0, lift: then == nil ? 0 : 1)
    let places = try (0..<left).map { try screen.centre(of: "Work \($0)").x }
    for index in 1..<left {
      #expect(abs((places[index] - places[index - 1]) - (math.slots[index].x - math.slots[index - 1].x)) < 1.5)
    }
  }

  /// It waits in a terminal of another computer. A button that can do nothing is worse than none.
  @Test(arguments: [false, true]) func onlyAWaitingSessionThatOpensHasAButtonForIt(opens: Bool) async throws {
    let screen = Screen(requests: [])
    await screen.settle(0.3)
    var next = screen.store.snapshot
    next.sessions = [Session(
      id: SessionID(raw: "r1"), kind: .terminal, title: "Shop", cwd: "/", projectRoot: "/", state: .waiting("permission prompt"),
      avatar: .initials("SH"), open: opens ? .deepLink(URL(string: "about:blank")!) : .none, host: "studio")]
    screen.store.apply(next)
    await screen.settle(0.3)
    if opens { _ = try screen.centre(of: "เปิด") } else {
      #expect(throws: Screen.NotFound.self) { try screen.centre(of: "เปิด") }
    }
  }

  @Test func manyIdleSessionsDoNotPushTheWaitingOneOut() async throws {
    let screen = Screen(requests: [.bash("one", "ls")], mode: .strip)
    await screen.settle(0.3)
    var next = screen.store.snapshot
    next.sessions += (0..<40).map {
      Session(id: SessionID(raw: "i\($0)"), kind: .terminal, title: "Idle \($0)", cwd: "/", projectRoot: "/", state: .idle, avatar: .initials("ID"))
    }
    screen.store.roomWidth = 1000
    screen.store.apply(next)
    await screen.settle(0.6)
    _ = try screen.centre(of: "Session one")
    #expect(throws: Screen.NotFound.self) { try screen.centre(of: "Idle 39") }
  }

  @Test func theDefaultPictureIsSaved() async throws {
    let screen = Screen(requests: [])
    await screen.settle(0.3)
    try screen.click("ตั้งค่า")
    await screen.settle(0.3)
    try screen.click("บันทึก")
    await screen.settle(0.2)
    #expect(await screen.broker.pictures == [.init(picture: nil, owner: .everyProject)])
  }

  /// A card that fades out would still be there for a click, unlocked.
  @Test func aCardThatWasClosedAnswersNothing() async throws {
    let screen = Screen(requests: [.bash("one", "make build")], mode: .strip)
    await screen.settle()
    let spot = try screen.centre(of: "Allow")
    screen.store.stripCollapsed = true
    await screen.settle(0.08)
    screen.click(at: spot)
    await screen.settle(0.2)
    #expect(await screen.broker.answers.isEmpty)
  }

  @Test(arguments: [0.02, 0.06, 0.12, 0.25]) func aReopenedCardIsLockedAgain(after gap: Double) async throws {
    let screen = Screen(requests: [.bash("one", "make build")], mode: .strip)
    await screen.settle()
    let spot = try screen.centre(of: "Allow")
    screen.store.stripCollapsed = true
    await screen.settle(gap)
    screen.store.stripCollapsed = false
    await screen.settle(0.05)
    screen.click(at: spot)
    await screen.settle(0.2)
    #expect(await screen.broker.answers.isEmpty)
    await screen.settle()
    screen.click(at: spot)
    await screen.settle(0.2)
    #expect(await screen.broker.answers == ["one: allow"])
  }

  @Test func manyClicksInTheStripApproveOnlyTheRequestThatWasRead() async throws {
    let screen = Screen(requests: [.bash("one", "make build"), .bash("two", "rm -rf build")], mode: .strip)
    await screen.settle()
    let spot = try screen.centre(of: "Allow")
    for _ in 0..<5 {
      screen.click(at: spot)
      await screen.settle(0.1)
    }
    #expect(await screen.broker.answers == ["one: allow"])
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

extension NSWindow {
  func click(at point: CGPoint, count: Int = 1) {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)
      sendEvent(event!)
    }
  }

  /// Finds the button, or another control, by the label a screen reader would read out.
  func centre(of label: String, role: NSAccessibility.Role? = .button) throws -> CGPoint {
    var seen: [String] = []
    func search(_ element: AnyObject) -> CGRect? {
      let names = [element.accessibilityLabel?(), element.accessibilityTitle?()].compactMap { $0 ?? nil }
      if role == nil || element.accessibilityRole?() == role {
        seen += names
        if names.contains(where: { $0 == label || $0.hasPrefix(label + ",") }) { return element.accessibilityFrame?() }
      }
      for child in (element.accessibilityChildren?() ?? nil) ?? [] {
        if let hit = search(child as AnyObject) { return hit }
      }
      return nil
    }
    guard let frame = search(contentView!) else { throw Screen.NotFound(label: label, seen: seen) }
    return convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
  }

  /// What a screen reader does to the button of that name.
  func press(_ label: String) throws -> Bool {
    func search(_ element: AnyObject) -> AnyObject? {
      if element.accessibilityRole?() == .button, element.accessibilityLabel?() == label { return element }
      return ((element.accessibilityChildren?() ?? nil) ?? []).lazy.compactMap { search($0 as AnyObject) }.first
    }
    guard let button = search(contentView!) else { throw Screen.NotFound(label: label, seen: []) }
    return button.accessibilityPerformPress?() ?? false
  }

  /// What shows when the pointer rests on something.
  func hints() -> [String] {
    func hints(_ element: AnyObject) -> [String] {
      [element.accessibilityHelp?()].compactMap { $0 ?? nil } + ((element.accessibilityChildren?() ?? nil) ?? []).flatMap { hints($0 as AnyObject) }
    }
    return hints(contentView!)
  }

  /// Everything a screen reader would read out.
  func words() -> [String] {
    func words(_ element: AnyObject) -> [String] {
      // Plain text is a value and not a label. It has to be asked for by name, because AppKit has two methods of that name.
      let value = (element as? NSObject)?.value(forKey: "accessibilityValue") as? String
      let own = [element.accessibilityLabel?(), element.accessibilityTitle?(), value].compactMap { $0 ?? nil }.filter { !$0.isEmpty }
      return own + ((element.accessibilityChildren?() ?? nil) ?? []).flatMap { words($0 as AnyObject) }
    }
    return words(contentView!)
  }
}

extension FloatingWindow {
  /// The tests run on the display somebody is working on: nothing to see, and real clicks go through.
  func keepOutOfTheWay() {
    level = .behindEverything
    alphaValue = 0.01
    ignoresMouseEvents = true
  }
}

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
  struct Change: Equatable {
    var picture: Picture?
    var owner: PictureOwner
  }
  private(set) var pictures: [Change] = []
  func setAvatar(_ picture: Picture?, for owner: PictureOwner) throws {
    if refuses { throw CocoaError(.fileReadCorruptFile) }
    pictures.append(Change(picture: picture, owner: owner))
  }
  private(set) var library: [URL] = []
  /// Refuses whatever is no picture, and keeps the rest where it is.
  func addToLibrary(_ image: URL) throws -> URL {
    if image.pathExtension == "txt" { throw CocoaError(.fileReadCorruptFile) }
    library.append(image)
    return image
  }
  private(set) var hosts: [RemoteHost] = []
  func addHost(_ name: String) {
    hosts.append(RemoteHost(name: name, isOn: false))
    publish()
  }
  private(set) var roomIsOpen: Bool?
  func setRoomOpen(_ open: Bool) { roomIsOpen = open }
  func setHost(_ name: String, on: Bool) {
    guard let index = hosts.firstIndex(where: { $0.name == name }) else { return }
    hosts[index] = RemoteHost(name: name, isOn: on, contact: on ? .unreachable(since: Date()) : .never)
    publish()
  }
  private(set) var removed: [URL] = []
  func removeFromLibrary(_ picture: URL) { removed.append(picture) }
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
    listener?.yield(Snapshot(revision: revision, sessions: sessions, requests: requests, look: look, hosts: hosts))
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
    window.keepOutOfTheWay()
    window.orderFrontRegardless()
    following = Task { [store] in await store.follow() }
  }

  isolated deinit {
    following?.cancel()
    window.orderOut(nil)
  }

  /// Long enough by default for layout and for the dead time of a new request.
  func settle(_ seconds: Double = 1.0) async { try? await Task.sleep(for: .seconds(seconds)) }

  func click(_ label: String, role: NSAccessibility.Role = .button) throws { click(at: try centre(of: label, role: role)) }

  func click(at point: CGPoint) { window.click(at: point) }

  /// Picks an entry of the menu that a right click brings up.
  func choose(_ title: String, fromMenuOf label: String) throws {
    let point = try centre(of: label)
    let event = NSEvent.mouseEvent(
      with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    var view = window.contentView?.hitTest(point)
    while let candidate = view {
      if let menu = candidate.menu(for: event), let index = menu.items.firstIndex(where: { $0.title == title }) {
        return menu.performActionForItem(at: index)
      }
      view = candidate.superview
    }
    throw NotFound(label: title, seen: [])
  }

  /// `distance` counts down and to the right.
  func drag(from label: String, by distance: CGSize) throws {
    let start = try centre(of: label, role: nil)
    for (type, share) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 0.5), (.leftMouseDragged, 1), (.leftMouseUp, 1)] {
      let event = NSEvent.mouseEvent(
        with: type, location: CGPoint(x: start.x + distance.width * share, y: start.y - distance.height * share),
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1)
      window.sendEvent(event!)
    }
  }

  static func reader(in view: NSView) -> PointerView? {
    view as? PointerView ?? view.subviews.lazy.compactMap(reader).first
  }

  func pointAtPictures(x: CGFloat) throws {
    guard let reader = Self.reader(in: window.contentView!) else { throw NotFound(label: "pointer reader", seen: []) }
    reader.pretendPointer(at: CGPoint(x: x, y: 20))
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

  func centre(of label: String, role: NSAccessibility.Role? = .button) throws -> CGPoint { try window.centre(of: label, role: role) }

  /// Innermost first.
  private static func scrollViews(_ view: NSView) -> [NSScrollView] {
    view.subviews.flatMap(scrollViews) + ((view as? NSScrollView).map { [$0] } ?? [])
  }

  private static func scroll(_ view: NSScrollView, to y: CGFloat) {
    view.contentView.scroll(to: CGPoint(x: 0, y: y))
    view.reflectScrolledClipView(view.contentView)
  }

  /// Scrolls the innermost text block that has more to show.
  static func scrollTextToEnd(in content: NSView) throws {
    guard let view = scrollViews(content).first(where: {
      ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 1
    }), let document = view.documentView else { throw NotFound(label: "scroll view", seen: []) }
    scroll(view, to: document.frame.height - view.contentView.bounds.height)
  }

  func scrollTextToEnd() throws { try Self.scrollTextToEnd(in: window.contentView!) }

  /// Scrolls the whole list.
  func scrollList(to y: CGFloat) throws {
    guard let list = Self.scrollViews(window.contentView!).last else { throw NotFound(label: "list", seen: []) }
    Self.scroll(list, to: y)
  }
}
