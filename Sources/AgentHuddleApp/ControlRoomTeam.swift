import HuddleCore
import SwiftUI

extension ControlRoom.Team {
  /// Whoever works here without a name of their own, by the id of their work. Those whose work broke off come last.
  var temporary: [(id: String, member: ControlRoom.Member)] {
    func helper(_ type: String, _ state: MemberState, _ task: String?, _ work: [ControlRoom.Work]) -> ControlRoom.Member {
      let member = ControlRoom.Member(id: type, state: state, task: task, work: work)
      let role = "ผู้ช่วยชั่วคราว"
      return member.name == role ? member : ControlRoom.Member(id: type, role: role, state: state, task: task, work: work)
    }
    return helpers.map { ($0.id, helper($0.type, $0.state, $0.task, [$0])) }
      + broken.filter(\.isHelper).map { ($0.id, helper($0.member.id, $0.member.state, $0.member.task, $0.member.work)) }
  }

  /// Nil for the head, who stands for a session, and for somebody who is gone.
  func member(_ person: HuddleStore.Person) -> ControlRoom.Member? {
    switch person {
    case .head: nil
    case .member(let id): members.first { $0.id == id }
    case .helper(let id): temporary.first { $0.id == id }?.member
    }
  }
}

/// Where the owner is in the column with the cards. What is read stays where it is on the screen, whatever comes or goes
/// above it.
@MainActor @Observable final class Reading {
  var position = ScrollPosition(edge: .top)
  @ObservationIgnored var offset: CGFloat = 0
  /// All of a result shows, so somebody reads it even when nothing is scrolled yet.
  @ObservationIgnored var isUnfolded = false
  /// Where it is on its way to. Two things can move at once, and only both together tell whether it would go beyond the top.
  /// Gone after that, because it does not get there when there is nothing left to scroll.
  @ObservationIgnored private var wanted: CGFloat?

  func moved(by distance: CGFloat) {
    guard distance != 0, isUnfolded || offset > 0 else { return }
    if wanted == nil { Task { wanted = nil } }
    let next = (wanted ?? offset) + distance
    wanted = next
    position.scrollTo(y: max(0, next))
  }

  func goToTop() {
    wanted = nil
    offset = 0
    position.scrollTo(edge: .top)
  }
}

/// What stands below a picture on the page of a team. A role can be a whole description, so it gets one line and loses its
/// end. Whoever has no task leaves it that line.
struct PersonWords: View {
  let name: String
  let role: String?
  let task: String?
  let state: String
  let nameInk: Color
  let ink: Color

  var work: String { line(state, task) }
  /// What stands below the name and the role.
  var below: String { task == nil ? line(state, shownRole) : work }
  private var shownRole: String? { role.flatMap { $0.isEmpty ? nil : $0 } }
  private func line(_ first: String, _ second: String?) -> String { second.map { "\(first) · \($0)" } ?? first }

  var body: some View {
    VStack(spacing: 0) {
      Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(nameInk).lineLimit(1)
      if task != nil, let shownRole { Text(shownRole).font(.system(size: 12)).foregroundStyle(Night.quiet.opacity(0.8)).lineLimit(1) }
      Text(below).font(.system(size: 12.5)).foregroundStyle(ink)
        .lineLimit(task == nil ? 1 : 2).multilineTextAlignment(.center)
    }
    .padding(.horizontal, 5).background(Night.bar.opacity(0.86), in: .rect(cornerRadius: 6))
  }
}

/// The page of one team: its head with everybody around on the left, and on the right what waits there and the card of
/// whoever is selected.
struct TeamPage: View {
  let room: ControlRoom
  let team: ControlRoom.Team
  let person: HuddleStore.Person
  let now: Date
  let store: HuddleStore
  /// The one with the cards, and the room around them.
  static let column: CGFloat = 440
  static let edge: CGFloat = 22
  /// For the light around whoever stands at the top.
  static let top: CGFloat = 10
  /// Names what scrolls on the right, so that places in it can be measured.
  nonisolated static let cards = "cards"
  /// How much of that shows, however much waits above it.
  private static let leastOfCards: CGFloat = 340

  /// The click that a card belongs to. One on whoever is selected already is another one.
  private struct Choice: Equatable {
    let person: HuddleStore.Person
    let count: Int
  }

  @State private var reading = Reading()
  @State private var takesClicks = false

  private var time: RoomTime { RoomTime(room, now: now) }

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      GeometryReader { geometry in
        let area = CGSize(width: geometry.size.width, height: geometry.size.height - Self.top)
        if let ring = TeamRing(team.members.count, in: area) { circle(ring).padding(.top, Self.top) } else { grid }
      }
      column.frame(width: Self.column + 2 * Self.edge)
    }
    // Whoever clicks twice on the first page hits this one with the second click, and whatever has just come up there.
    // That holds up the mouse alone, not the keyboard or a screen reader.
    .allowsHitTesting(takesClicks)
    .task {
      // Whoever has set a very slow one still gets to click soon.
      try? await Task.sleep(for: .seconds(min(NSEvent.doubleClickInterval, 1)))
      takesClicks = true
    }
  }

  // MARK: Who does what

  private func circle(_ ring: TeamRing) -> some View {
    ZStack {
      Canvas { context, _ in
        for (member, place) in zip(team.members, ring.members) {
          context.link(ring.head, place, isLit: member.look.isBright, isPast: time.isPast)
        }
      }
      .accessibilityHidden(true)
      ForEach(ring.members.indices, id: \.self) { index in
        tile(team.members[index], width: ring.labelWidth).position(Self.middle(ring.members[index]))
      }
      head(width: ring.labelWidth).position(Self.middle(ring.head))
    }
    .accessibilityElement(children: .contain)
  }

  /// Of the picture and the text below it. `point` is the middle of the picture.
  private static func middle(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x, y: point.y + (TeamRing.gap + TeamRing.labelHeight) / 2) }

  /// For a team that is too large to stand around its head.
  private var grid: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(spacing: 24) {
          head(width: 260)
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10, alignment: .top)], spacing: 16) {
            ForEach(team.members) { tile($0, width: 150) }
          }
        }
        .padding(Self.edge)
      }
      .scrollBounceBehavior(.basedOnSize)
      // Whoever was clicked on the first page can stand further down.
      .task { if case .member(let id) = person { proxy.scrollTo(id) } }
    }
  }

  private func head(width: CGFloat) -> some View {
    tile(
      .head, team.leader, team.id == "." || team.headName == nil ? nil : "หัวหน้าทีม", size: TeamRing.headSize, team.head?.title,
      PersonLook(head: team.head).word,
      help: "\(team.leader) · \(team.label)" + (team.head.map { "\nห้อง: \($0.title.showingHiddenInProse)" } ?? ""), width: width)
  }

  private func tile(_ member: ControlRoom.Member, width: CGFloat) -> some View {
    // What somebody who rests did last is on the card. Here it would look like work.
    tile(
      .member(member.id), member.name, member.role?.showingHiddenInProse, size: TeamRing.memberSize, member.state == .idle ? nil : member.task,
      member.words(at: time.shownAt), help: member.help(time), width: width)
  }

  private func tile(
    _ who: HuddleStore.Person, _ name: String, _ role: String?, size: CGFloat, _ task: String?, _ state: String, help: String, width: CGFloat
  ) -> some View {
    let isSelected = who == person
    let mark = mark(who, size: size, isSelected: isSelected)
    let words = PersonWords(
      name: name, role: role, task: task?.showingHiddenInProse, state: time.then + state,
      nameInk: isSelected || !(mark.look.isDim || time.isPast) ? Night.text : Night.quiet, ink: mark.look.ink(isPast: time.isPast))
    return Button { store.show(team.id, who) } label: {
      VStack(spacing: TeamRing.gap) {
        mark
        words.frame(width: width, height: TeamRing.labelHeight, alignment: .top)
      }
    }
    .buttonStyle(PressStyle()).help(help).accessibilityLabel("\(name) \(words.work)").accessibilityValue(role ?? "")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private func mark(_ who: HuddleStore.Person, size: CGFloat, isSelected: Bool = false) -> PersonMark {
    guard let member = team.member(who) else {
      return PersonMark(
        name: team.sign, picture: team.headPicture, look: PersonLook(head: team.head), isPast: time.isPast, size: size, isSelected: isSelected)
    }
    // Helpers share their names, so the sign of each comes from its work.
    let sign = if case .helper(let id) = who { id } else { member.id }
    return PersonMark(
      name: sign, picture: member.picture, color: member.color, look: member.look, isPast: time.isPast, size: size, isSelected: isSelected)
  }

  // MARK: The column

  /// What waits stays in sight while the rest is scrolled. When a lot does, it has to scroll by itself.
  private var column: some View {
    let waiting = RoomNews(room).waiting.filter { $0.team.id == team.id }
    let hasNews = time.isPast || !waiting.isEmpty
    return VStack(spacing: 0) {
      if hasNews {
        let news = news(waiting).padding(.horizontal, Self.edge).padding(.top, Self.edge)
        ViewThatFits(in: .vertical) {
          news
          ScrollView { news }.scrollIndicators(.visible)
        }
        .layoutPriority(1)
      }
      ScrollView { cards.padding([.horizontal, .bottom], Self.edge).padding(.top, hasNews ? 12 : Self.edge).coordinateSpace(.named(Self.cards)) }
        .scrollBounceBehavior(.basedOnSize).scrollIndicators(.never).frame(minHeight: Self.leastOfCards)
        .scrollPosition($reading.position)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { reading.offset = $1 }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { reading.moved(by: $1 - $0) }
        // A click must not seem to do nothing while the card lies out of sight.
        .task(id: Choice(person: person, count: store.choices)) { reading.goToTop() }
    }
  }

  private func news(_ waiting: [RoomNews.Entry]) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      if time.isPast { Unsure(room: room, now: now) }
      if !waiting.isEmpty { title(time.then + "รอคุณ" + (waiting.count > 1 ? " \(waiting.count) เรื่อง" : "")) }
      ForEach(waiting, id: \.session.id) { WaitingCard(session: $0.session, team: team, wait: $0.wait, room: room, now: now, store: store) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var cards: some View {
    let others = team.otherSessions.filter { !$0.state.needsOwner }
    return VStack(alignment: .leading, spacing: 12) {
      title(selected)
      card
      if !team.temporary.isEmpty { helpers }
      if !others.isEmpty {
        title(time.isPast ? "ห้องอื่นที่เปิดอยู่ตอนนั้น" : "ห้องอื่นที่เปิดอยู่")
        box { ForEach(others) { otherRoom($0) } }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func title(_ text: String) -> some View {
    Text(text).fontWeight(.semibold).padding(.top, 4).accessibilityAddTraits(.isHeader)
  }

  private func box(@ViewBuilder _ rows: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 4, content: rows)
      .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Night.card, in: .rect(cornerRadius: 18))
  }

  private var selected: String {
    switch person {
    case .head: "หัวหน้าที่เลือก"
    case .member: "สมาชิกที่เลือก"
    case .helper: "ผู้ช่วยที่เลือก"
    }
  }

  private var card: some View {
    let member = team.member(person)
    return PersonCardView(
      card: member.map { PersonCard($0, in: team, of: room, time) } ?? PersonCard(headOf: team, time), mark: mark(person, size: 62), time: time,
      store: store, reading: reading
    )
    .id(person)
  }

  private var helpers: some View {
    Group {
      title(time.isPast ? "ผู้ช่วยชั่วคราวตอนนั้น" : "ผู้ช่วยชั่วคราว")
      box {
        ForEach(team.temporary, id: \.id) { id, member in
          let who = HuddleStore.Person.helper(id)
          let (task, line) = (member.task?.showingHiddenInProse ?? "ไม่มีชื่องาน", PersonCard.line(member, time))
          Button { store.show(team.id, who) } label: {
            PersonRow(mark: mark(who, size: 28), title: task, detail: line)
              .padding(8).frame(maxWidth: .infinity, alignment: .leading)
              .overlay { if who == person { RoundedRectangle(cornerRadius: 12).stroke(.white, lineWidth: 1.5) } }
          }
          .buttonStyle(PressStyle()).accessibilityLabel(task).accessibilityValue(line)
          .accessibilityAddTraits(who == person ? .isSelected : [])
        }
      }
    }
  }

  private func otherRoom(_ session: Session) -> some View {
    let look = PersonLook(head: session)
    let folder = (session.projectRoot as NSString).lastPathComponent.showingHiddenInProse
    let line = [time.then + look.word, folder, team.movedAt[session.id].map(time.ago)].compactMap(\.self).joined(separator: " · ")
    return HStack(spacing: 10) {
      PersonRow(
        mark: PersonMark(name: session.id.raw, picture: nil, look: look, isPast: time.isPast, size: 28),
        title: session.title.showingHiddenInProse, detail: line)
      Spacer(minLength: 0)
      if session.canOpen, !time.isPast {
        Button("เปิด") { store.open(session) }.buttonStyle(PressStyle(look: .outline)).font(.system(size: 13, weight: .medium))
          .accessibilityLabel("เปิด \(session.title.showingHiddenInProse)")
      }
    }
    .padding(8)
  }
}
