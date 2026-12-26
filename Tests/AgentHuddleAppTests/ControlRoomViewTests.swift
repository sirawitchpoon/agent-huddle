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
  private func room(_ sessions: [(Session, ago: Double?)], trouble: ControlRoom.Trouble? = nil) -> ControlRoom {
    var moved: [SessionID: Date] = [:]
    for (session, ago) in sessions { moved[session.id] = ago.map { now.addingTimeInterval(-$0 * 60) } }
    let team = ControlRoom.Team(id: "map", name: "Map", head: sessions.first?.0, sessions: sessions.map(\.0), movedAt: moved)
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

  @Test(arguments: [ControlRoom.Trouble.unreachable, .unreadable]) func whatIsPastIsSaidAsPast(trouble: ControlRoom.Trouble) {
    let then = clock(now)
    #expect(RoomNews(room([(session("a", .waiting("x")), 2)], trouble: trouble)).headline == "ตอน \(then) มี 1 เรื่องรออยู่")
    #expect(RoomNews(room([], trouble: trouble)).headline == "ตอน \(then) ไม่มีเรื่องรออยู่")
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
