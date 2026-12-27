import AppKit
import HuddleCore
import SwiftUI
import Testing

@testable import AgentHuddleApp

/// What the owner is told first.
@Suite struct RoomNewsTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func session(_ id: String, _ state: SessionState) -> Session {
    Session(id: SessionID(raw: id), kind: .terminal, title: id, cwd: "/w", projectRoot: "/w", state: state, avatar: .initials("W"), host: "harbor")
  }

  /// `ago` holds the minutes since each of the sessions last wrote something.
  private func room(
    _ sessions: [(Session, ago: Double?)], members: [ControlRoom.Member] = [], trouble: ControlRoom.Trouble? = nil
  ) -> ControlRoom {
    var moved: [SessionID: Date] = [:]
    for (session, ago) in sessions { moved[session.id] = ago.map { now.addingTimeInterval(-$0 * 60) } }
    let team = ControlRoom.Team(id: "map", name: "Map", head: sessions.first?.0, sessions: sessions.map(\.0), movedAt: moved, members: members)
    return ControlRoom(host: "harbor", readAt: now, trouble: trouble, center: .init(id: ".", name: "work"), teams: [team])
  }

  @Test func everySessionThatWaitsIsThereTheOldestFirst() {
    let news = RoomNews(room([(session("a", .waiting("x")), 2), (session("b", .working), 1), (session("c", .waiting("x")), 9)]))
    #expect(news.waiting.map(\.session.title) == ["c", "a"] && news.headline == "2 เรื่องรอคุณ")
  }

  /// A question in plain text looks like rest, so rest that began a moment ago is no reason to say that nothing waits.
  @Test func nothingWaitsOnlyWhenNobodyJustEndedATurn() {
    #expect(RoomNews(room([(session("a", .working), 1)])).headline == "ไม่มีอะไรรอคุณ")
    let ended = RoomNews(room([(session("a", .idle), 5), (session("b", .idle), 61), (session("c", .idle), nil)]))
    #expect(ended.ended.map(\.session.title) == ["a"] && ended.headline == "ไม่มีคำขอค้างอยู่")
    #expect(RoomNews(room([(session("b", .idle), 61)])).headline == "ไม่มีอะไรรอคุณ")
  }

  /// A background session is done or failed where any other one is idle.
  @Test(arguments: [SessionState.done, .failed]) func aBackgroundSessionCanEndWithAQuestionToo(state: SessionState) {
    let news = RoomNews(room([(session("a", state), 1)]))
    #expect(news.ended.count == 1 && news.headline == "ไม่มีคำขอค้างอยู่")
  }

  /// Two teams can have somebody of the same name, and each row tells about its own.
  @Test func workThatBrokeOffIsListedTheLastOneFirst() {
    func team(_ id: String, _ ago: Double) -> ControlRoom.Team {
      let work = ControlRoom.BrokenWork(id: id, member: .init(id: "reviewer", task: "Task \(id)"), at: now.addingTimeInterval(-ago))
      return ControlRoom.Team(id: id, name: id, broken: [work])
    }
    let news = RoomNews(ControlRoom(host: "harbor", readAt: now, center: .init(id: ".", name: "work"), teams: [team("old", 900), team("new", 60)]))
    #expect(news.broken.map(\.work.member.task) == ["Task new", "Task old"] && news.broken.map(\.team.id) == ["new", "old"])
  }

  /// The one that waited already when nobody had looked before may have waited for hours.
  @Test func whoeverHasWaitedLongestComesFirst() {
    func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
    let sessions = ["new", "old", "long"].map { session($0, .waiting("x")) }
    let team = ControlRoom.Team(
      id: "map", name: "Map", sessions: sessions, movedAt: [sessions[0].id: ago(50), sessions[1].id: ago(1), sessions[2].id: ago(90)],
      waits: [sessions[0].id: .init(since: ago(1)), sessions[1].id: .init(since: ago(8), isExact: false), sessions[2].id: .init(since: ago(8), isExact: false)])
    let news = RoomNews(ControlRoom(host: "harbor", readAt: now, center: .init(id: ".", name: "work"), teams: [team]))
    #expect(news.waiting.map(\.session.title) == ["long", "old", "new"])
  }

  /// Three sessions in one team and helpers: the chart has one head, and the rest is told in words.
  @Test func whoeverHasNoPlaceOnTheChartIsCounted() {
    let head = session("a", .idle)
    let members = [ControlRoom.Member(id: "m", state: .working), .init(id: "n"), .init(id: "o", state: .done(at: now))]
    let team = ControlRoom.Team(
      id: "map", name: "Map", head: head, sessions: [head, session("b", .working), session("c", .waiting("x")), session("d", .working)],
      members: members, helpers: [.working, .quiet(since: now), .working])
    // What waits comes first, because the end of the line is what gets lost.
    #expect(team.uncounted(drawn: [0]) == ["ห้องอื่น รอคุณ 1 ทำงาน 2", "เสร็จ 1", "ว่าง 1", "ผู้ช่วย ทำงาน 2 เงียบ 1"])
    #expect(team.uncounted(drawn: [0, 1, 2]).count == 2 && team.weight == .trouble)
    #expect(ControlRoom.Team(id: ".", name: "work", head: head, sessions: [head]).uncounted(drawn: []).isEmpty)
  }

  @Test(arguments: [(0, "ไม่ถึงนาที"), (3599, "59 นาที"), (7200, "2 ชั่วโมง"), (1e300, "9999 วัน"), (-1e300, "ไม่ถึงนาที")] as [(Double, String)])
  func anAgeIsAlwaysWords(seconds: Double, words: String) { #expect(span(from: now, to: now.addingTimeInterval(seconds)) == words) }

  @Test(arguments: [ControlRoom.Trouble.unreachable, .unreadable]) func whatIsPastIsSaidAsPast(trouble: ControlRoom.Trouble) {
    let then = clock(now)
    #expect(RoomNews(room([(session("a", .waiting("x")), 2)], trouble: trouble)).headline == "ตอน \(then) มี 1 เรื่องรออยู่")
    #expect(RoomNews(room([], trouble: trouble)).headline == "ตอน \(then) ไม่มีเรื่องรออยู่")
    #expect(RoomNews(room([(session("a", .idle), 1)], trouble: trouble)).headline == "ตอน \(then) ไม่มีคำขอค้างอยู่")
  }

  @Test func namesGiveTheSameSignEveryTime() {
    #expect(Sign("tovan") == Sign("tovan") && Sign("tovan") != Sign("suri"))
    for name in ["", "a", "งาน", "a-very-long-name-of-somebody"] {
      let sign = Sign(name)
      #expect(sign.stars.count >= 3 && sign.lines.count == sign.stars.count - 1 && sign.stars.indices.contains(sign.brightest), "\(name)")
    }
  }
}

extension ClickTests {
  /// The real window, behind all others.
  @Test func theControlRoomOpensAndCloses() async throws {
    let broker = RecordingBroker([])
    let store = HuddleStore(broker: broker)
    let controller = ControlRoomWindow(store: store, level: .behindEverything)
    store.onChange = { controller.refresh() }
    store.onShowRoom = { controller.bringToFront() }
    let policy = NSApplication.shared.activationPolicy()
    for _ in 1...2 {
      store.showRoom()
      let window = try #require(controller.window)
      window.alphaValue = 0.02
      #expect(window.isVisible && store.roomOpen)
      store.showRoom()
      #expect(controller.window === window)
      window.close()
      #expect(!store.roomOpen && controller.window == nil && !window.isVisible)
      try await Task.sleep(for: .seconds(0.2))
      #expect(await broker.roomIsOpen == false)
    }
    // Only the ordinary window brings the app into the Dock.
    #expect(NSApplication.shared.activationPolicy() == policy)
  }

  /// Nobody may be sent to a session whose computer does not answer, or read old news as new.
  @Test(arguments: [nil, .unreachable, .unreadable] as [ControlRoom.Trouble?])
  func onlyWhatIsTrueNowCanBeOpened(trouble: ControlRoom.Trouble?) async throws {
    let words = try await shown(Demo.room(trouble: trouble))
    #expect(words.contains("เปิดใน Claude เพื่อตอบ") == (trouble == nil))
    #expect(words.contains("เปิด ดูภาพรวมทุกทีม") == (trouble == nil))
    #expect(words.contains("Tovan ทำงาน") == (trouble == nil) && words.contains("Tovan ตอนนั้นทำงาน") == (trouble != nil))
    #expect(words.contains("Mira รอคุณ") == (trouble == nil))
    #expect(words.contains { $0.hasPrefix("ไม่รู้ว่าตอนนี้มีอะไรรอคุณไหม") } == (trouble != nil))
    #expect(words.contains("อีก: ผู้ช่วย ทำงาน 1 เงียบ 1 · ห้องอื่น ทำงาน 1") == (trouble == nil))
    #expect(words.contains("ตอนนั้นอีก: ผู้ช่วย ทำงาน 1 เงียบ 1 · ห้องอื่น ทำงาน 1") == (trouble != nil))
    #expect(words.contains("พัง 1 งาน") == (trouble == nil) && words.contains("ดึงตารางน้ำจากสถานีวัด"))
    // It was 14 minutes when that was read, and it does not grow.
    #expect(words.contains("Bram \(trouble == nil ? "" : "ตอนนั้น")เงียบ 14 นาที"))
  }

  @Test func beforeTheFirstReplyNothingIsClaimed() async throws {
    let empty = ControlRoom.Team(id: ".", name: "")
    let reading = try await shown(ControlRoom(host: "harbor", readAt: nil, center: empty, teams: []))
    #expect(reading.contains("กำลังอ่านจาก harbor…") && !reading.contains { $0.contains("ไม่มีอะไรรอคุณ") })
    let never = try await shown(ControlRoom(host: "harbor", readAt: nil, trouble: .unreachable, center: empty, teams: []))
    #expect(never.contains { $0.contains("ยังไม่เคยอ่านได้") } && !never.contains { $0.contains("ไม่มีอะไรรอคุณ") })
  }

  @Test func settingsThatCannotBeUsedAreExplained() async throws {
    let words = try await shown(ControlRoom(host: "", readAt: nil, trouble: .settings, center: .init(id: ".", name: ""), teams: []))
    #expect(words.contains { $0.hasPrefix("ใช้ค่าตั้งห้องควบคุมไม่ได้") && $0.contains("config.json") })
    #expect(!words.contains { $0.contains("ไม่มีอะไรรอคุณ") || $0.contains("กำลังอ่าน") })
  }

  @Test func aFileThatCannotBeReadIsExplained() async throws {
    let words = try await shown(ControlRoom(host: "", readAt: nil, trouble: .file, center: .init(id: ".", name: ""), teams: []))
    #expect(words.contains { $0.hasPrefix("อ่านไฟล์ค่าตั้งไม่ได้") && $0.contains("README") })
  }

  /// No team yet, but somebody works below the root all the same.
  @Test func withoutATeamTheCentreShows() async throws {
    let busy = Session(
      id: SessionID(raw: "a"), kind: .terminal, title: "a", cwd: "/w/x", projectRoot: "/w/x", state: .working, avatar: .initials("W"), host: "harbor")
    let words = try await shown(ControlRoom(
      host: "harbor", readAt: Date(), center: .init(id: ".", name: "work", sessions: [busy]), teams: []))
    #expect(words.contains("ยังไม่มีทีม") && words.contains("work ยังไม่เปิดห้อง") && words.contains("อีก: ห้องอื่น ทำงาน 1"))
  }

  /// Nothing else tells the panel under the menu bar icon about a click in a window of the same app.
  @Test func aClickInTheControlRoomClosesThePanelUnderTheIcon() throws {
    let store = HuddleStore(broker: RecordingBroker([]))
    store.mode = .hidden
    let controller = ControlRoomWindow(store: store, level: .behindEverything)
    store.onChange = { controller.refresh() }
    store.roomOpen = true
    let window = try #require(controller.window)
    window.alphaValue = 0.02
    defer { window.close() }
    store.iconClicked()
    #expect(store.barOpen)
    window.sendEvent(try #require(NSEvent.mouseEvent(
      with: .leftMouseDown, location: CGPoint(x: 700, y: 20), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    #expect(!store.barOpen)
  }

  /// A team whose head waits is drawn before the ones that rest, and what has no place there still says it waits.
  @Test func aHeadThatWaitsHasItsPlace() async throws {
    let words = try await shown(Demo.room(teams: 6))
    #expect(words.contains("Yara รอคุณ") && words.contains("2 เรื่องรอคุณ"))
    #expect(words.contains { $0.contains("ทีมประภาคาร") && $0.contains("ยังไม่เปิดห้อง") && $0.contains("ว่าง 5") })
  }

  /// Everything a screen reader would read out.
  private func shown(_ room: ControlRoom) async throws -> [String] {
    NSApplication.shared.perform(
      NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
    let store = HuddleStore(broker: RecordingBroker([]))
    store.apply(Snapshot(revision: 1, controlRoom: room))
    let window = FloatingWindow()
    let host = NSHostingView(rootView: ControlRoomView(store: store))
    host.sizingOptions = []
    window.contentView = host
    window.setFrame(CGRect(origin: .zero, size: ControlRoomView.usual), display: true)
    window.keepOutOfTheWay()
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .seconds(0.6))
    func words(_ element: AnyObject) -> [String] {
      // Plain text is a value and not a label. It has to be asked for by name, because AppKit has two methods of that name.
      let value = (element as? NSObject)?.value(forKey: "accessibilityValue") as? String
      let own = [element.accessibilityLabel?(), element.accessibilityTitle?(), value].compactMap { $0 ?? nil }.filter { !$0.isEmpty }
      return own + ((element.accessibilityChildren?() ?? nil) ?? []).flatMap { words($0 as AnyObject) }
    }
    return words(host)
  }
}

extension MenuBarTests {
  @Test func theMenuOffersTheControlRoomOnceItIsSetUp() {
    let store = HuddleStore(broker: RecordingBroker([]))
    let icon = StatusIcon(store: store, quit: {})
    #expect(!icon.menu().items.contains { $0.title == "เปิดห้องควบคุม" })
    store.apply(Snapshot(revision: 1, controlRoom: Demo.room()))
    #expect(icon.menu().items.first?.title == "เปิดห้องควบคุม")
  }
}
