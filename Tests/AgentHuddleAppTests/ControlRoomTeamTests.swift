import AppKit
import HuddleCore
import SwiftUI
import Testing

@testable import AgentHuddleApp

/// What the card of somebody says about each kind of work.
@Suite struct PersonCardTests {
  /// In the afternoon, so that an hour before it is the same day everywhere.
  private let now = Calendar.current.date(from: DateComponents(year: 2030, month: 3, day: 14, hour: 15, minute: 30))!

  private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

  private func session(_ id: String, _ state: SessionState = .working, now: String? = nil, steps: [Step] = [], canOpen: Bool = false) -> Session {
    Session(
      id: SessionID(raw: id), kind: .terminal, title: "Room \(id)", cwd: "/w", projectRoot: "/w", state: state, nowDoing: now,
      steps: StepList(steps: steps), avatar: .initials("W"), open: canOpen ? .deepLink(URL(string: "about:blank")!) : .none, host: "harbor")
  }

  private func work(
    _ id: String, _ state: MemberState, from: Double? = 21, to: Double = 1, by: String = "a", folder: String? = nil, isPassedOn: Bool = false,
    phase: String? = nil, action: String? = nil, result: WorkResult? = nil
  ) -> ControlRoom.Work {
    ControlRoom.Work(
      id: id, type: "tovan", task: "Task \(id)", state: state, session: SessionID(raw: by), folder: folder, isPassedOn: isPassedOn, phase: phase,
      startedAt: from.map(ago), movedAt: ago(to), action: action, result: result)
  }

  private func team(
    head: Session? = nil, wait: ControlRoom.Wait? = nil, helpers: [ControlRoom.Work] = [], broken: [ControlRoom.BrokenWork] = []
  ) -> ControlRoom.Team {
    let head = head ?? session("a")
    return ControlRoom.Team(
      id: "map", name: "Compass", headName: "Mira", head: head, sessions: [head, session("b")], movedAt: [head.id: ago(4)],
      waits: wait.map { [head.id: $0] } ?? [:], helpers: helpers, broken: broken)
  }

  private func room(_ teams: [ControlRoom.Team], readAgo: Double? = nil) -> ControlRoom {
    ControlRoom(
      host: "harbor", readAt: ago(readAgo ?? 0), trouble: readAgo == nil ? nil : .unreachable, center: .init(id: ".", name: ""), teams: teams)
  }

  private func time(readAgo: Double? = nil) -> RoomTime { RoomTime(room([], readAgo: readAgo), now: now) }

  private func card(_ state: MemberState, _ work: [ControlRoom.Work], leavesOut: Bool = false, readAgo: Double? = nil) -> PersonCard {
    let member = ControlRoom.Member(id: "tovan", role: "Coder", state: state, task: work.first?.task, work: work, leavesOut: leavesOut)
    return PersonCard(member, in: team(), of: room([team()]), time(readAgo: readAgo))
  }

  @Test func somebodyAtWorkSaysWhatAndForWhom() {
    let card = card(.working, [work("1", .working, action: "Edit chart.tsx")])
    #expect(card.name == "Tovan" && card.role == "Coder" && card.state == "ทำงาน")
    #expect(card.rows == [
      .init(name: "กำลังทำ", value: "Task 1", isStrong: true),
      .init(name: "สั่งโดย", value: "Mira หัวหน้าทีม", detail: "ห้อง: Room a"),
      .init(name: "เริ่มเมื่อ", value: "15:09 · ผ่านไป 21 นาที"),
      .init(name: "ขยับล่าสุด", value: "1 นาทีก่อน", detail: "Edit chart.tsx"),
    ])
    #expect(card.finished == nil && card.earlier.isEmpty && card.note == nil && card.opens == nil)
  }

  @Test func aLongCommandInAWorkflowIsQuiet() {
    let card = card(.quiet(since: ago(14)), [work("1", .quiet(since: ago(14)), to: 14, folder: "slides", isPassedOn: true, phase: "Review")])
    #expect(card.state == "เงียบ 14 นาที" && card.rows.map(\.name) == ["กำลังทำ", "สั่งโดย", "ขั้น", "เริ่มเมื่อ", "ขยับล่าสุด"])
    #expect(card.rows[1] == .init(name: "สั่งโดย", value: "ผู้ช่วยอีกคนในห้องนี้", detail: "ห้อง: Room a") && card.rows[2].value == "Review")
  }

  @Test func finishedWorkTellsHowLongItTookAndWhatCameOfIt() {
    let card = card(.done(at: ago(8)), [work("1", .done(at: ago(8)), from: 47, to: 8, by: "gone", folder: "slides", result: .text("Good"))])
    #expect(card.rows == [
      .init(name: "งานล่าสุด", value: "Task 1", detail: "เสร็จเมื่อ 15:22"),
      .init(name: "สั่งโดย", value: "ห้องในโฟลเดอร์ slides", detail: "ห้องที่ปิดไปแล้ว"),
      .init(name: "เริ่มเมื่อ", value: "14:43 · ใช้เวลา 39 นาที"),
    ])
    // The task is not said twice.
    #expect(card.finished == .init(id: "1", task: "Task 1", at: ago(8), isTold: true, result: .text("Good")))
  }

  /// Claude can list a session in another folder than the one its work is kept under.
  @Test func whoAskedIsFoundInTheWholeRoom() {
    func detail(_ state: MemberState, by: String) -> String? {
      let member = ControlRoom.Member(id: "tovan", state: state, work: [work("1", state, by: by)])
      let (away, centre) = (ControlRoom.Team(id: "quay", name: "Quay", sessions: [session("q")]), ControlRoom.Team(id: ".", name: "", sessions: [session("c")]))
      let room = ControlRoom(host: "harbor", readAt: now, center: centre, teams: [team(), away])
      return PersonCard(member, in: team(), of: room, time()).rows[1].detail
    }
    #expect(detail(.working, by: "q") == "ห้อง: Room q" && detail(.done(at: ago(1)), by: "c") == "ห้อง: Room c")
    // Work goes on only while its session is open, so nobody may say that it is closed.
    #expect(detail(.working, by: "x") == nil && detail(.quiet(since: ago(12)), by: "x") == nil)
    #expect(detail(.done(at: ago(1)), by: "x") == "ห้องที่ปิดไปแล้ว" && detail(.broken(at: ago(1)), by: "x") == "ห้องที่ปิดไปแล้ว")
  }

  @Test func brokenWorkHasNoResult() {
    let card = card(.broken(at: ago(30)), [work("1", .broken(at: ago(30)), from: 52, to: 30)])
    #expect(card.state == "พัง" && card.rows[0].detail == "พังเมื่อ 15:00" && card.rows[2].value == "14:38 · ทำไป 22 นาที")
    #expect(card.finished == nil && !card.rows.contains { $0.name == "ขยับล่าสุด" })
  }

  /// Nobody knows how long that took.
  @Test func workThatJustStoppedIsNotCalledDone() {
    let day = 24 * 60.0
    let card = card(.idle, [work("1", .unknown, from: day + 60, to: day)])
    #expect(card.state == "ว่าง" && card.rows[0].detail == "ไม่รู้ว่าจบไหม · ขยับล่าสุด เมื่อวาน 15:30" && card.rows[2].value == "เมื่อวาน 14:30")
  }

  @Test func theNewestResultShowsAlsoWhileSomethingElseGoesOn() {
    let day = 24 * 60.0
    let card = card(.working, [
      work("1", .working), work("2", .broken(at: ago(30)), to: 30), work("3", .done(at: ago(60)), to: 60), work("4", .done(at: ago(day)), to: day),
      work("5", .done(at: ago(3 * day)), to: 3 * day),
    ])
    #expect(card.finished == .init(id: "3", task: "Task 3", at: ago(60), result: nil))
    #expect(card.earlier.map(\.task) == ["Task 2", "Task 4", "Task 5"] && !card.hasMoreAtWork)
    #expect(card.earlier.map(\.end) == ["พังเมื่อ 15:00", "เสร็จเมื่อวาน 15:30", "เสร็จเมื่อ 11 มี.ค. 15:30"])
  }

  @Test func twoThingsAtOnceAreNotCalledEarlier() {
    let card = card(.working, [work("1", .working), work("2", .quiet(since: ago(12)), to: 12)])
    #expect(card.hasMoreAtWork && card.earlier.map(\.end) == ["ยังทำอยู่"])
  }

  /// How many there are is not known, because the report itself can leave some out.
  @Test func moreWorkThanTheCardHoldsIsSaidWithoutANumber() {
    func many(_ count: Int, leavesOut: Bool = false) -> PersonCard {
      card(.idle, (0..<count).map { work("\($0)", .done(at: ago(Double($0))), to: Double($0)) }, leavesOut: leavesOut)
    }
    #expect(many(9).earlier.count == 8 && !many(9).leavesOut)
    #expect(many(10).earlier.count == 8 && many(10).leavesOut && many(10).earlier.last?.task == "Task 8")
    #expect(many(1, leavesOut: true).leavesOut && many(1, leavesOut: true).note == nil)
  }

  @Test func aWeekWithoutWorkIsSaid() {
    let card = card(.idle, [])
    #expect(card.rows.isEmpty && card.note == "ไม่มีงานใน 7 วันที่ผ่านมา" && card.hint == nil)
    // Nobody can say that when not all of the week was read.
    let cut = self.card(.idle, [], leavesOut: true)
    #expect(cut.rows.isEmpty && cut.note == "ไม่พบงานล่าสุด" && cut.hint != nil)
    // Its state says that there is some, so that would be wrong.
    #expect(self.card(.working, []).note == nil && self.card(.working, []).rows.map(\.name) == ["กำลังทำ"])
  }

  /// Read 40 minutes ago, and work that had run for 21 minutes then has not gone on since as far as anybody knows.
  @Test func nothingInThePastGrows() {
    let card = card(.quiet(since: ago(54)), [work("1", .quiet(since: ago(54)), from: 61, to: 54), work("2", .done(at: ago(70)), to: 70)], readAgo: 40)
    #expect(card.state == "ตอนนั้นเงียบ 14 นาที" && card.rows[0].name == "ตอนนั้นทำ")
    #expect(card.rows[2].value == "14:29 · ตอนนั้นผ่านไป 21 นาที" && card.rows[3].value == "เมื่อ 14:36")
    #expect(card.finished?.at == ago(70))
  }

  /// A time without a day is one of today, also when the computer was last heard yesterday.
  @Test func theDayIsToldByToday() {
    let card = card(.working, [work("1", .working, from: 1021, to: 1001)], readAgo: 1000)
    #expect(card.rows[2].value == "เมื่อวาน 22:29 · ตอนนั้นผ่านไป 21 นาที" && card.rows[3].value == "เมื่อวาน 22:49")
    let member = ControlRoom.Member(id: "tovan", state: .working)
    #expect(member.help(time(readAgo: 1000)) == "เมื่อวาน 22:50: Tovan ทำงาน" && member.help(time(readAgo: 60)) == "เมื่อ 14:30: Tovan ทำงาน")
  }

  @Test func theHeadTellsAboutItsSession() {
    let steps = [Step(text: "a", status: .completed), Step(text: "b", status: .inProgress), Step(text: "c", status: .pending)]
    let team = team(
      head: session("a", .waiting("permission prompt"), now: "Push", steps: steps, canOpen: true), wait: .init(since: ago(3), isExact: false))
    let card = PersonCard(headOf: team, time())
    #expect(card.name == "Mira" && card.role == "Compass" && card.state == "รอคุณ" && card.opens?.id == team.head?.id)
    #expect(card.rows == [
      .init(name: "ห้อง", value: "Room a", isStrong: true), .init(name: "รอคุณมา", value: "อย่างน้อย 3 นาที"), .init(name: "กำลังทำ", value: "Push"),
      .init(name: "ขั้นตอน", value: "ทำแล้ว 1 จาก 3 ขั้น"), .init(name: "ขยับล่าสุด", value: "4 นาทีก่อน"),
    ])
    let past = PersonCard(headOf: team, time(readAgo: 1))
    #expect(past.state == "ตอนนั้นรอคุณ" && past.opens == nil && past.rows.map(\.value)[1] == "ก่อน 15:27" && past.rows.last?.value == "เมื่อ 15:26")
  }

  @Test func aTeamWithoutASessionSaysSo() {
    let card = PersonCard(headOf: ControlRoom.Team(id: "map", name: "Compass"), time())
    #expect(card.name == "หัวหน้า" && card.state == "ยังไม่เปิดห้อง" && card.rows.isEmpty && card.note != nil && card.opens == nil)
  }

  /// They have no names of their own, so what Claude calls them has to do.
  @Test func helpersHaveCardsToo() throws {
    let team = team(
      helpers: [
        .init(
          id: "h1", type: "general-purpose", task: "Count", state: .working, session: SessionID(raw: "a"), phase: "Scan", startedAt: ago(6),
          movedAt: ago(1))
      ],
      broken: [
        .init(id: "h2", member: .init(id: "workflow-subagent", state: .broken(at: ago(40)), task: "Read"), isHelper: true, at: ago(40)),
        .init(id: "m1", member: .init(id: "tovan", state: .broken(at: ago(9)), task: "Mine"), at: ago(9)),
      ])
    #expect(team.temporary.map(\.id) == ["h1", "h2"])
    #expect(team.temporary.map { PersonCard.line($0.member, time()) } == ["ทำงาน · ขั้น Scan · เริ่ม 15:24", "พังเมื่อ 14:50"])
    let running = PersonCard(try #require(team.member(.helper("h1"))), in: team, of: room([team]), time())
    #expect(running.name == "General Purpose" && running.role == "ผู้ช่วยชั่วคราว")
    #expect(running.rows.map(\.name) == ["กำลังทำ", "สั่งโดย", "ขั้น", "เริ่มเมื่อ", "ขยับล่าสุด"])
    let broken = PersonCard(try #require(team.member(.helper("h2"))), in: team, of: room([team]), time())
    #expect(broken.name == "ผู้ช่วยชั่วคราว" && broken.role == nil)
    #expect(broken.rows == [.init(name: "งานล่าสุด", value: "Read", detail: "พังเมื่อ 14:50")])
  }

  @Test func whatAScreenHidesIsWrittenOutOnTheCard() {
    let odd = "x\u{202E}y"
    let member = ControlRoom.Member(id: odd, role: odd, state: .working, task: odd, work: [
      .init(
        id: "1", type: odd, task: odd, state: .working, session: SessionID(raw: "a"), folder: odd, phase: odd, startedAt: ago(5), movedAt: ago(1),
        action: odd),
      .init(id: "2", type: odd, task: odd, state: .done(at: ago(9)), session: SessionID(raw: "a"), movedAt: ago(9)),
      .init(id: "3", type: odd, task: odd, state: .done(at: ago(10)), session: SessionID(raw: "a"), movedAt: ago(10)),
    ])
    let text = "\(PersonCard(member, in: team(), of: room([team()]), time())) \(member.help(time()))"
    #expect(!text.unicodeScalars.contains("\u{202E}") && text.contains("x⟨U+202E⟩y"))
  }
}

/// Another computer wrote these texts.
@Suite struct ResultTextTests {
  private func words(_ text: String) -> String { words(ResultText(.text(text))) }

  private func words(_ text: ResultText) -> String { text.blocks.map { String($0.characters) }.joined(separator: "\n") }

  @Test func theMarksOfMarkdownAreGone() {
    let text = ResultText(.text(
      "# Done\n\n\n- **one** is `ready`\r\n  * two\n+ three\n1. four\n#hash and 2 * 3 * 4\n```swift\n# not a heading\n```\n"))
    #expect(words(text) == "Done\n\n• one is ready\n  • two\n• three\n1. four\n#hash and 2 * 3 * 4\n# not a heading")
    let all = text.blocks[0]
    func intent(_ word: String) -> InlinePresentationIntent? { all.range(of: word).flatMap { all[$0].runs.first?.inlinePresentationIntent } }
    #expect(intent("Done") == .stronglyEmphasized && intent("one") == .stronglyEmphasized && intent("ready") == .code && intent("three") == nil)
    #expect(intent("# not a heading") == .code)
  }

  @Test(arguments: [
    "[the words](https://example.com)", "# [the words](https://example.com)", "- <https://example.com/the words>", "<https://example.com>",
    "https://example.com", "www.example.com", "![the words](https://example.com/a.png)", "[the words][1]\n\n[1]: https://example.com",
    "[**the words**](file:///etc/hosts)", "<me@example.com>", "[the words](claude://claude.ai/x \"title\")",
  ])
  func noLinkSurvives(text: String) {
    for result in [WorkResult.text(text), .fields([.init(name: text, value: .text(text))])] {
      let text = ResultText(result)
      #expect(!text.isEmpty && (text.blocks + [text.start]).flatMap(\.runs).allSatisfy { $0.link == nil && $0.imageURL == nil })
    }
  }

  /// `&#8238;` is harmless until somebody reads it as Markdown.
  @Test func hiddenCharactersAreWrittenOut() {
    for text in ["a\u{202E}b", "a&#8238;b", "a&#x202E;b", "**a&#8238;b**", "`a\u{202E}b`", "```\na\u{202E}b\n```"] {
      let words = words(text)
      #expect(words == words.showingHiddenInProse && words.contains("202E") || words.contains("&#8238;"), "\(text)")
    }
  }

  @Test func aMarkWithoutItsPairChangesOnlyItsOwnLine() {
    #expect(words("a **b\nc** d\n`e\n[f](") == "a **b\nc** d\n`e\n[f](")
  }

  /// Three marks can also stand around code within a line, and a longer fence can hold a shorter one.
  @Test(arguments: [
    ("a\n```npm test``` failed 3\n**b** `c`", "a\nnpm test failed 3\nb c"), ("```npm test``` failed", "npm test failed"),
    ("````md\n```swift\n**a**\n```\n````\n**b**", "```swift\n**a**\n```\nb"), ("```\n**a**\n  `````  \n**b**", "**a**\nb"),
    ("```\n``` x\n**a**\n```\n**b**", "``` x\n**a**\nb"), ("```\n**a**", "**a**"),
  ])
  func aFenceIsALineOfItsOwn(text: String, shown: String) { #expect(words(text) == shown) }

  @Test func anAnswerWithAShapeIsAListOfItsParts() {
    let text = ResultText(.fields([
      .init(name: "final_summary", value: .text("- first\n- second")), .init(name: "is_safe", value: .flag(true)),
      .init(name: "is_done", value: .flag(false)),
      .init(name: "score", value: .number(8.5)), .init(name: "files", value: .number(3)), .init(name: "open_questions", value: .count(3)),
      .init(name: "verdict", value: .text("ship")),
    ]))
    #expect(words(text) == """
      final summary
      • first
      • second

      is safe  ใช่
      is done  ไม่ใช่
      score  8.5
      files  3
      open questions  3 รายการ
      verdict  ship
      """)
  }

  /// Nothing may get lost where one piece ends.
  @Test func theBlocksHoldEveryLine() {
    let lines = (1...2000).map { "line \($0)" }
    let text = ResultText(.text(lines.joined(separator: "\n")))
    #expect(text.blocks.count > 3 && words(text) == lines.joined(separator: "\n"))
  }

  /// Neither one endless line nor thousands of tiny ones may come to be laid out at once.
  @Test func noBlockIsLarge() {
    let phrases = (1...3000).map { "น้ำขึ้น\($0)" }
    let line = ResultText(.text(phrases.joined(separator: " ")))
    #expect(line.blocks.count > 5 && line.blocks.allSatisfy { $0.characters.count <= 3000 })
    #expect(line.blocks.flatMap { String($0.characters).split(separator: " ") } == phrases.map { $0[...] })
    // Without a space it has to end somewhere all the same.
    let word = String(repeating: "น้ำขึ้น", count: 2000)
    let whole = ResultText(.text(word))
    #expect(whole.blocks.count > 1 && whole.blocks.map { String($0.characters) }.joined() == word)
    let tiny = ResultText(.text((1...3000).map { "\($0 % 10)" }.joined(separator: "\n")))
    #expect(tiny.blocks.allSatisfy { $0.characters.count { $0 == "\n" } < 100 } && words(tiny).count == 5999)
  }

  @Test func onlyTheStartOfALongTextIsLaidOutAtFirst() {
    let short = ResultText(.text("one\n\ntwo"))
    #expect([short.start] == short.blocks && !short.isCut)
    let lines = ResultText(.text((1...30).map { "line \($0)\n" }.joined(separator: "\n")))
    #expect(lines.isCut && String(lines.start.characters) == (1...9).map { "line \($0)" }.joined(separator: "\n"))
    let block = ResultText(.text(String(repeating: "น้ำขึ้นน้ำลง ", count: 5000)))
    #expect(block.isCut && block.start.characters.count == 900 && words(block).count > 30_000)
    #expect(block.blocks[0].characters.starts(with: block.start.characters))
    #expect(ResultText(.text(" \n\n")).isEmpty && ResultText(.fields([])).isEmpty)
  }
}

@MainActor @Suite struct TeamRingTests {
  /// Next to the column with the cards.
  private func area(_ window: CGSize) -> CGSize {
    CGSize(width: window.width - TeamPage.column - 2 * TeamPage.edge, height: window.height - ControlRoomView.barHeight - TeamPage.top)
  }

  /// In the window as it opens and in the smallest one.
  @Test func noNameLiesOnAnother() {
    for (window, most) in [(ControlRoomView.usual, 14), (ControlRoomView.smallest, 10)] {
      let size = area(window)
      for count in 0...18 {
        let ring = TeamRing(count, in: size)
        #expect((ring != nil) == (count <= most), "\(count)")
        guard let ring else { continue }
        let boxes = [TeamRing.box(ring.head, TeamRing.headSize, ring.labelWidth)]
          + ring.members.map { TeamRing.box($0, TeamRing.memberSize, ring.labelWidth) }
        #expect(boxes.count == count + 1 && boxes.allSatisfy(CGRect(origin: .zero, size: size).contains), "\(count)")
        for (index, one) in boxes.enumerated() { #expect(!boxes[(index + 1)...].contains(where: one.intersects), "\(count)") }
      }
    }
    #expect(TeamRing(3, in: .zero) == nil)
  }
}

/// Where the control room is, and what happens when somebody on show goes away.
@MainActor @Suite struct PlaceTests {
  private let store = HuddleStore(broker: RecordingBroker([]))

  private func show(_ teams: [ControlRoom.Team], revision: UInt64 = 1) {
    let room = ControlRoom(host: "harbor", readAt: Date(), center: .init(id: ".", name: "work"), teams: teams)
    store.apply(Snapshot(revision: revision, controlRoom: room))
  }

  private func team(_ id: String, _ members: [String], helpers: [String] = [], broken: [String] = []) -> ControlRoom.Team {
    ControlRoom.Team(
      id: id, name: id, members: members.map { .init(id: $0) },
      helpers: helpers.map { .init(id: $0, type: "general-purpose", state: .working, session: SessionID(raw: "a"), movedAt: Date()) },
      broken: broken.map { .init(id: $0, member: .init(id: "general-purpose"), isHelper: true, at: Date()) })
  }

  @Test func thePlaceSurvivesNews() {
    show([team("map", ["tovan"], helpers: ["h1"])])
    for person in [HuddleStore.Person.head, .member("tovan"), .helper("h1")] {
      store.show("map", person)
      show([team("quay", []), team("map", ["suri", "tovan"], helpers: ["h2", "h1"])], revision: 2)
      #expect(store.place == .team("map", person))
    }
    store.show(".")
    #expect(store.place == .team(".", .head))
    store.goHome()
    #expect(store.place == .home)
  }

  @Test func whoeverIsGoneLeadsToTheHeadAndATeamThatIsGoneLeadsHome() {
    show([team("map", ["tovan"], helpers: ["h1"])])
    store.show("map", .member("tovan"))
    show([team("map", ["suri"])], revision: 2)
    #expect(store.place == .team("map", .head))
    show([team("quay", [])], revision: 3)
    #expect(store.place == .home)
    store.show("map")
    #expect(store.place == .home)
    store.show("quay", .member("nobody"))
    #expect(store.place == .team("quay", .head))
    store.apply(Snapshot(revision: 4))
    #expect(store.place == .home)
  }

  /// Its work is the same, only the list that it stands in is another one.
  @Test func aHelperWhoseWorkBreaksStaysOnShow() {
    show([team("map", [], helpers: ["h1"])])
    store.show("map", .helper("h1"))
    show([team("map", [], broken: ["h1"])], revision: 2)
    #expect(store.place == .team("map", .helper("h1")))
    show([team("map", [])], revision: 3)
    #expect(store.place == .team("map", .head))
  }

  @Test func theWindowOpensOnItsFirstPageAgain() {
    show([team("map", ["tovan"])])
    store.roomOpen = true
    store.show("map", .member("tovan"))
    store.roomOpen = false
    #expect(store.place == .home)
  }
}

/// The real window of the control room, behind all others.
@MainActor private final class RoomScreen {
  let store = HuddleStore(broker: RecordingBroker([]))
  let window: NSWindow
  private let controller: ControlRoomWindow

  init(_ room: ControlRoom, size: CGSize = ControlRoomView.usual) {
    NSApplication.shared.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
    controller = ControlRoomWindow(store: store, level: .behindEverything)
    store.apply(Snapshot(revision: 1, controlRoom: room))
    store.roomOpen = true
    controller.refresh()
    window = controller.window!
    window.alphaValue = 0.02
    window.setContentSize(size)
  }

  isolated deinit { window.close() }

  /// Longer than a page that has just come up takes no clicks.
  func settle(_ seconds: Double = min(NSEvent.doubleClickInterval, 1) + 0.2) async { try? await Task.sleep(for: .seconds(seconds)) }

  /// What scrolls on the right of a team. What waits there can scroll above it.
  var cards: NSScrollView? {
    func all(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
    return all(window.contentView!).first { $0.convert($0.bounds, to: nil).minY == 0 && $0.convert($0.bounds, to: nil).maxX == window.frame.width }
  }
  var scrolled: CGFloat { cards?.contentView.bounds.minY ?? -1 }

  func scroll(to y: CGFloat) async throws {
    let cards = try #require(cards)
    cards.contentView.scroll(to: CGPoint(x: 0, y: y))
    cards.reflectScrolledClipView(cards.contentView)
    await settle()
  }

  func draw() {
    window.contentView?.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    CATransaction.flush()
  }

  /// On the display, of the first text with these words.
  func frame(of words: String) -> CGRect? {
    func search(_ element: AnyObject) -> CGRect? {
      if let value = (element as? NSObject)?.value(forKey: "accessibilityValue") as? String, value.contains(words) { return element.accessibilityFrame?() }
      return ((element.accessibilityChildren?() ?? nil) ?? []).lazy.compactMap { search($0 as AnyObject) }.first
    }
    return search(window.contentView!)
  }

  func show(_ room: ControlRoom) async {
    store.apply(Snapshot(revision: store.snapshot.revision + 1, controlRoom: room))
    await settle()
  }

  func click(_ label: String) async throws {
    window.click(at: try window.centre(of: label))
    await settle()
  }

  func pressEscape() async {
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      let event = NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)!
      // What the app does with a key for the window that has the keyboard. This one must not take it.
      if type == .keyUp || !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
    }
    await settle()
  }
}

extension ClickTests {
  @Test func aClickOnAMemberShowsItsCardAndTheWayBackLeadsHome() async throws {
    let screen = RoomScreen(Demo.room())
    await screen.settle(0.8)
    try await screen.click("Tovan ทำงาน")
    #expect(screen.store.place == .team("compass", .member("tovan")))
    try await screen.click("Suri เสร็จ · ภาพตัวอย่าง 3 แบบ")
    #expect(screen.store.place == .team("compass", .member("suri")))
    let words = screen.window.words()
    #expect(words.contains("สมาชิกที่เลือก") && words.contains { $0.hasPrefix("งานล่าสุด") && $0.contains("เสร็จเมื่อ") })
    #expect(words.contains { $0.contains("• แบบที่ 1: กราฟเต็มจอ") })
    try await screen.click("กลับไปห้องควบคุม")
    #expect(screen.store.place == .home && screen.window.words().contains("1 เรื่องรอคุณ"))
    try await screen.click("Tovan ทำงาน")
    await screen.pressEscape()
    #expect(screen.store.place == .home && screen.store.roomOpen)
  }

  /// None of these opens anything in Claude, which a click on a head used to do.
  @Test func everybodyOnTheChartLeadsToATeam() async throws {
    let screen = RoomScreen(Demo.room(teams: 6))
    await screen.settle(0.8)
    for (label, place) in [
      ("Mira รอคุณ", HuddleStore.Place.team("compass", .head)), ("ทีมเข็มทิศ", .team("compass", .head)), ("Haven ว่าง", .team(".", .head)),
      ("ดึงตารางน้ำจากสถานีวัด", .team("compass", .member("elio"))), ("ทีมประภาคาร", .team("beacon", .head)),
    ] {
      try await screen.click(label)
      #expect(screen.store.place == place, "\(label)")
      screen.store.goHome()
      await screen.settle()
    }
  }

  @Test func aHelperIsSelectedInTheList() async throws {
    let screen = RoomScreen(Demo.room(teams: 7))
    await screen.settle(0.8)
    try await screen.click("อ่านป้ายชื่อเรือ")
    #expect(screen.store.place == .team("fleet", .helper("l1")) && screen.window.words().contains("ผู้ช่วยที่เลือก"))
    screen.store.show("signal")
    await screen.settle()
    #expect(screen.window.words().contains("หัวหน้าที่เลือก") && screen.window.words().contains("เปิด จัดหน้าสไลด์"))
    try await screen.click("นับจำนวนเรือในภาพ 40 ใบ")
    #expect(screen.store.place == .team("signal", .helper("h1")))
  }

  /// However much waits, the card of whoever was clicked has its place below it.
  @Test(arguments: [0, 1, 7]) func whatWaitsLeavesRoomForTheCard(count: Int) async throws {
    let screen = RoomScreen(Self.longRoom(waiting: count), size: ControlRoomView.smallest)
    await screen.settle(0.8)
    try await screen.click("P0 เสร็จ")
    let cards = try #require(screen.cards)
    let words = screen.window.words()
    #expect(screen.scrolled == 0 && words.contains("สมาชิกที่เลือก") && words.contains("รอคุณ 7 เรื่อง") == (count == 7))
    #expect(cards.frame.height >= 340 && (cards.frame.height > 700) == (count == 0), "\(cards.frame.height)")
    // The last one that waits can be reached, though it does not show.
    #expect(words.contains("Wait \(count - 1)") == (count > 0))
  }

  /// Whoever reads a long text far down has to find the way back to the card.
  @Test func everyClickOnSomebodyLeadsToTheTopOfTheCard() async throws {
    let screen = RoomScreen(Self.longRoom())
    screen.store.show("map", .member("p0"))
    await screen.settle(0.8)
    try await screen.click("อ่านทั้งหมด")
    for label in ["P0 เสร็จ · Task 0", "P0 เสร็จ · Task 0", "P1 เสร็จ · Task 1"] {
      try await screen.scroll(to: 2000)
      #expect(screen.scrolled == 2000)
      try await screen.click(label)
      #expect(screen.scrolled == 0, "\(label)")
    }
  }

  /// What comes above a text, or goes there, must not take the line away from whoever reads it.
  @Test(arguments: [0, 2000] as [CGFloat]) func theTextThatIsReadStaysInPlace(offset: CGFloat) async throws {
    let screen = RoomScreen(Self.longRoom())
    screen.store.show("map", .member("p0"))
    await screen.settle(0.8)
    try await screen.click("อ่านทั้งหมด")
    try await screen.scroll(to: offset)
    let mark = offset == 0 ? "NOTE" : "LINE 60 "
    let place = try #require(screen.frame(of: mark))
    for room in [Self.longRoom(waiting: 1), Self.longRoom(waiting: 2, trouble: .unreachable), Self.longRoom(trouble: .unreachable), Self.longRoom()] {
      await screen.show(room)
      #expect(screen.frame(of: mark) == place)
    }
    #expect(screen.scrolled == offset)
  }

  /// What went away first left the column at its top, and that must not count when something comes again.
  @Test func theTextThatIsReadStaysInPlaceWhenSomethingComesAgain() async throws {
    let screen = RoomScreen(Self.longRoom(waiting: 1))
    screen.store.show("map", .member("p0"))
    await screen.settle(0.8)
    try await screen.click("อ่านทั้งหมด")
    await screen.settle()
    // There is nothing to scroll back, so this moves it once.
    await screen.show(Self.longRoom())
    let place = try #require(screen.frame(of: "NOTE"))
    for waiting in [1, 0, 1, 2, 0] {
      await screen.show(Self.longRoom(waiting: waiting))
      #expect(screen.frame(of: "NOTE") == place, "\(waiting)")
    }
    #expect(screen.scrolled == 0)
  }

  /// The one that is read stays until it is folded, whatever its owner has done since.
  @Test func aNewerResultDoesNotTakeThePlaceOfTheOneThatIsRead() async throws {
    func room(_ first: MemberState?, _ second: MemberState?) -> ControlRoom {
      let work = [("Second", second), ("First", first)].compactMap { name, state in
        state.map { Self.work(name, $0, result: $0.goesOn ? nil : name == "First" ? Self.longResult(1, "NOTE") : "All of the second") }
      }
      let members = [ControlRoom.Member(id: "tovan", state: work.first?.state ?? .idle, task: work.first?.task, work: work), .init(id: "suri")]
      return ControlRoom(host: "harbor", readAt: Date(), center: .init(id: ".", name: "work"), teams: [.init(id: "map", name: "Map", members: members)])
    }
    let (before, now) = (MemberState.done(at: Date(timeIntervalSinceNow: -300)), MemberState.done(at: Date(timeIntervalSinceNow: -1)))
    let link = "มีผลงานใหม่กว่านี้ · ดู"
    let screen = RoomScreen(room(before, .working))
    screen.store.show("map", .member("tovan"))
    await screen.settle(0.8)
    try await screen.click("อ่านทั้งหมด")
    try await screen.scroll(to: 2000)
    let place = try #require(screen.frame(of: "LINE 60 "))
    #expect(!screen.window.words().contains(link))
    for next in [room(before, now), room(nil, now)] {
      await screen.show(next)
      #expect(screen.frame(of: "LINE 60 ") == place && !screen.window.words().contains { $0.contains("All of the second") })
      #expect(screen.window.words().contains(link) && screen.window.words().contains { $0.contains("First") })
    }
    await screen.show(room(nil, nil))
    #expect(screen.frame(of: "LINE 60 ") == place && !screen.window.words().contains(link))
    await screen.show(room(nil, now))
    try await screen.scroll(to: 0)
    try await screen.click(link)
    var words = screen.window.words()
    #expect(words.contains { $0.contains("All of the second") } && !words.contains { $0.contains("LINE") } && !words.contains(link))
    #expect(screen.scrolled == 0)
    // A folded one is always the newest, and so is the one of somebody who was left and came back.
    await screen.show(room(before, .working))
    #expect(screen.window.words().contains { $0.contains("NOTE") })
    try await screen.click("อ่านทั้งหมด")
    screen.store.show("map", .member("suri"))
    await screen.settle()
    await screen.show(room(before, now))
    screen.store.show("map", .member("tovan"))
    await screen.settle()
    words = screen.window.words()
    #expect(words.contains { $0.contains("All of the second") } && !words.contains(link))
  }

  /// It stays open for as long as somebody reads, and the time in its row must not become one of today.
  @Test func aResultThatStaysOpenOverMidnightGetsItsDay() async throws {
    let midnight = Calendar.current.startOfDay(for: Date(timeIntervalSinceNow: 2 * 86400))
    let done = MemberState.done(at: midnight.addingTimeInterval(-600))
    func room(_ minutes: Double) -> ControlRoom {
      let member = ControlRoom.Member(id: "tovan", state: done, task: "First", work: [Self.work("First", done, result: Self.longResult(1, "NOTE"))])
      return ControlRoom(
        host: "harbor", readAt: midnight.addingTimeInterval(minutes * 60), center: .init(id: ".", name: "work"),
        teams: [.init(id: "map", name: "Map", members: [member])])
    }
    let screen = RoomScreen(room(-5))
    screen.store.show("map", .member("tovan"))
    await screen.settle(0.8)
    try await screen.click("อ่านทั้งหมด")
    #expect(screen.window.words().contains { $0.contains("ผลงานล่าสุด") && $0.contains("เมื่อ 23:50") })
    await screen.show(room(5))
    #expect(screen.window.words().contains("ย่อ"))
    #expect(screen.window.words().contains { $0.contains("ผลงานล่าสุด") && $0.contains("เมื่อวาน 23:50") })
  }

  /// The second click lands on whatever has come up in that place.
  @Test(arguments: [1, 2]) func aDoubleClickOnTheFirstPageIsOneClick(count: Int) async throws {
    let screen = RoomScreen(Demo.room())
    await screen.settle(0.8)
    for (label, person) in [("ดึงตารางน้ำจากสถานีวัด", "elio"), ("Bram เงียบ 14 นาที", "bram"), ("Ode ว่าง", "ode"), ("Elio พัง", "elio")] {
      let spot = try screen.window.centre(of: label)
      screen.window.click(at: spot)
      await screen.settle(0.12)
      #expect(screen.store.place == .team("compass", .member(person)))
      screen.window.click(at: spot, count: count)
      await screen.settle()
      #expect(screen.store.place == .team("compass", .member(person)), "\(label)")
      screen.store.goHome()
      await screen.settle()
    }
  }

  /// Neither the keyboard nor a screen reader clicks twice by accident.
  @Test func aPageThatHasJustComeUpAnswersAScreenReader() async throws {
    let screen = RoomScreen(Demo.room())
    screen.store.show("compass")
    await screen.settle(0.1)
    #expect(try screen.window.press("Suri เสร็จ · ภาพตัวอย่าง 3 แบบ"))
    await screen.settle(0.1)
    #expect(screen.store.place == .team("compass", .member("suri")))
  }

  /// The computer was last heard an hour before midnight. A time alone would be one of today.
  @Test func noTimeOfYesterdayStandsWithoutItsDay() async throws {
    let day = Calendar.current.startOfDay(for: Date())
    let room = Demo.room(trouble: .unreachable, readAt: day.addingTimeInterval(-3600))
    let screen = RoomScreen(room)
    func times() -> [String] { (screen.window.words() + screen.window.hints()).filter { $0.contains(/[0-9]{2}:[0-9]{2}/) } }
    await screen.settle(0.8)
    for person in [nil, HuddleStore.Person.head, .member("tovan"), .member("elio"), .member("noor")] {
      if let person { screen.store.show("compass", person) }
      await screen.settle()
      let times = times()
      #expect(times.count > 5 && times.contains { $0.contains("ข้อมูลเมื่อวาน 23:00") } && times.contains { $0.contains("เห็นครั้งสุดท้าย เมื่อวาน 23:00") })
      #expect(times.contains { $0.hasPrefix("เมื่อวาน 23:00: Tovan") })
      for text in times { #expect(!text.replacing(/(เมื่อวาน|\.) [0-9]{2}:[0-9]{2}/, with: "").contains(/[0-9]{2}:[0-9]{2}/), "\(text)") }
    }
  }

  /// In the smallest window, with roles as long as a description can be.
  @Test func everybodyOnThePageHasARole() async throws {
    let role = String(repeating: "เขียนโค้ดหน้าเว็บ รับงานที่มีแบบแล้ว ", count: 9).prefix(300)
    for (count, size) in [(10, ControlRoomView.smallest), (14, ControlRoomView.usual), (20, ControlRoomView.smallest)] {
      let members = (0..<count).map { index in
        ControlRoom.Member(
          id: "p\(index)", role: index == 1 ? nil : "\(index) \(role)", state: index % 2 == 0 ? .working : .idle,
          task: index % 2 == 0 ? "ตรวจงานหน้าเลือกท่าเรือของแผนที่น้ำขึ้นน้ำลง" : nil)
      }
      let screen = RoomScreen(
        ControlRoom(host: "harbor", readAt: Date(), center: .init(id: ".", name: "work"), teams: [.init(id: "map", name: "Map", members: members)]),
        size: size)
      screen.store.show("map")
      await screen.settle(0.8)
      let words = screen.window.words()
      #expect(words.contains("0 \(role)") && words.contains("3 \(role)") && words.contains("P3 ว่าง"))
    }
  }

  /// `TeamRing` keeps this much room for it, and what is taller would lie on somebody else.
  @Test func theWordsBelowAPictureFitTheirPlace() {
    func height(_ name: String, _ role: String?, _ task: String?) -> CGFloat {
      let words = PersonWords(name: name, role: role, task: task, state: "ทำงาน", nameInk: .white, ink: .white)
      return NSHostingView(rootView: words.frame(width: 140)).fittingSize.height
    }
    let long = String(repeating: "ตรวจงานหน้าเลือกท่าเรือ ที่ปรึกษา ", count: 9)
    #expect(height(long, long, long) <= TeamRing.labelHeight && height(long, long, long) > height("Tovan", nil, long))
    // Whoever has no role, or no task, has no empty line for it.
    #expect(height("Tovan", nil, "a") == height("Tovan", "", "a") && height("Tovan", nil, "a") == height("Tovan", long, nil))
  }

  /// Whoever rests has the role where a task would be, or nobody could tell what they are for.
  @Test(arguments: [
    ("ที่ปรึกษา", nil, "ว่าง · ที่ปรึกษา"), (nil, nil, "ว่าง"), ("", nil, "ว่าง"), ("ที่ปรึกษา", "a", "ว่าง · a"),
  ] as [(String?, String?, String)]) func whoeverRestsShowsTheRole(role: String?, task: String?, words: String) {
    #expect(PersonWords(name: "Ode", role: role, task: task, state: "ว่าง", nameInk: .white, ink: .white).below == words)
  }

  @Test(arguments: [nil, .unreachable, .unreadable] as [ControlRoom.Trouble?])
  func thePageOfATeamInThePastOpensNothing(trouble: ControlRoom.Trouble?) async throws {
    let screen = RoomScreen(Demo.room(trouble: trouble))
    screen.store.show("signal")
    await screen.settle(0.8)
    var words = screen.window.words()
    #expect(words.contains("เปิดใน Claude") == (trouble == nil) && words.contains("เปิด จัดหน้าสไลด์") == (trouble == nil))
    #expect(words.contains("Ansel \(trouble == nil ? "" : "ตอนนั้น")ทำงาน · รวมคำตอบสัมภาษณ์"))
    #expect(words.contains { $0.hasPrefix("ไม่รู้ว่าตอนนี้มีอะไรรอคุณไหม") } == (trouble != nil))
    screen.store.show("compass")
    await screen.settle()
    words = screen.window.words()
    #expect(words.contains("เปิดใน Claude เพื่อตอบ") == (trouble == nil) && words.contains("เปิดใน Claude") == (trouble == nil))
    #expect(!words.contains { $0.contains("ไม่มีอะไรรอคุณ") })
  }

  @Test func aLongResultIsReadToItsEndOnDemand() async throws {
    let screen = RoomScreen(Self.longRoom())
    screen.store.show("map", .member("p0"))
    await screen.settle(0.8)
    #expect(!screen.window.words().contains { $0.contains("END 0") })
    try await screen.click("อ่านทั้งหมด")
    // Its height is known only once all of it was in sight.
    for _ in 1...3 {
      try Screen.scrollTextToEnd(in: screen.window.contentView!)
      await screen.settle()
    }
    #expect(screen.window.words().contains { $0.contains("END 0") } && screen.window.words().contains("ย่อ"))
    // The next one starts folded, and at its top.
    screen.store.show("map", .member("p1"))
    await screen.settle()
    #expect(screen.window.words().contains("อ่านทั้งหมด") && !screen.window.words().contains { $0.contains("END 1") })
  }

  /// The owner should not feel that there is a lot to read behind the click.
  @Test func aLongResultDoesNotHoldUpTheClick() async throws {
    let screen = RoomScreen(Self.longRoom("Nobody has read this one yet"))
    screen.store.show("map")
    await screen.settle(0.8)
    var shown: [Double] = [], read: [Double] = []
    for index in 0..<5 {
      let spot = try screen.window.centre(of: "P\(index) เสร็จ · Task \(index)")
      let start = ContinuousClock.now
      func passed() -> Double { (ContinuousClock.now - start) / .milliseconds(1) }
      screen.window.click(at: spot)
      screen.draw()
      shown.append(passed())
      #expect(screen.store.place == .team("map", .member("p\(index)")))
      while ResultCache.cached(.text(Self.longResult(index, "Nobody has read this one yet"))) == nil { try await Task.sleep(for: .milliseconds(1)) }
      try await Task.sleep(for: .milliseconds(1))
      screen.draw()
      read.append(passed())
      await screen.settle(0.2)
      #expect(screen.window.words().contains("อ่านทั้งหมด"))
    }
    // The best of them, because other tests and the owner's own work take their share of this Mac.
    #expect(shown.min()! < 100 && read.min()! < 100, "the card after \(shown) ms, the start of the result after \(read) ms")
  }

  /// Also when it is one endless line, or thousands of tiny ones.
  @Test func allOfAResultShowsAtOnce() async throws {
    let texts = [
      Self.longResult(0, "NOTE"), String(repeating: "กราฟน้ำขึ้นน้ำลงตรงกับตารางของสถานีวัดทุกจุด ", count: 750),
      (0..<9000).map { "\($0 % 10)" }.joined(separator: "\n"),
    ]
    for text in texts {
      let member = ControlRoom.Member(id: "tovan", state: .done(at: Date()), work: [Self.work("a", .done(at: Date()), result: text)])
      let screen = RoomScreen(ControlRoom(
        host: "harbor", readAt: Date(), center: .init(id: ".", name: "work"), teams: [.init(id: "map", name: "Map", members: [member])]))
      var shown: [Double] = []
      for _ in 0..<3 {
        // Folded again, because somebody else was on show.
        screen.store.show("map")
        await screen.settle(0.2)
        screen.store.show("map", .member("tovan"))
        await screen.settle()
        let spot = try screen.window.centre(of: "อ่านทั้งหมด")
        let start = ContinuousClock.now
        screen.window.click(at: spot)
        screen.draw()
        shown.append((ContinuousClock.now - start) / .milliseconds(1))
        await screen.settle()
        #expect(!screen.window.words().contains("อ่านทั้งหมด"))
      }
      #expect(shown.min()! < 150, "after \(shown) ms")
    }
  }

  private static func longResult(_ index: Int, _ note: String) -> String {
    let lines = (1...230).map { line in
      "- **LINE \(line) ข้อ \(index)** แก้ `chart.tsx` แล้ว ดู [รายละเอียด](https://example.com) กราฟน้ำขึ้นน้ำลงตรงกับตารางของสถานีวัดทุกจุด\n"
    }
    return "## สรุป\n\n\(note)\n\n" + lines.joined() + "\nEND \(index)"
  }

  private static func work(_ name: String, _ state: MemberState, result: String?) -> ControlRoom.Work {
    let at = if case .done(let at) = state { at } else { Date() }
    return ControlRoom.Work(
      id: name, type: "tovan", task: name, state: state, session: SessionID(raw: "a"), startedAt: at.addingTimeInterval(-600), movedAt: at,
      result: result.map { .text($0) })
  }

  private static func longRoom(_ note: String = "NOTE", waiting: Int = 0, trouble: ControlRoom.Trouble? = nil) -> ControlRoom {
    let members = (0..<5).map { index in
      let at = Date(timeIntervalSinceNow: -300)
      return ControlRoom.Member(id: "p\(index)", state: .done(at: at), task: "Task \(index)", work: [
        work("Task \(index)", .done(at: at), result: longResult(index, note))
      ])
    }
    let waits = (0..<waiting).map { index in
      Session(
        id: SessionID(raw: "w\(index)"), kind: .terminal, title: "Wait \(index)", cwd: "/w", projectRoot: "/w", state: .waiting("input needed"),
        lastCommand: "make chart", avatar: .initials("W"), host: "harbor")
    }
    return ControlRoom(
      host: "harbor", readAt: Date(), trouble: trouble, center: .init(id: ".", name: "work"),
      teams: [.init(id: "map", name: "Map", sessions: waits, members: members)])
  }
}
