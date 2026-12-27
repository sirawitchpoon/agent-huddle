import HuddleCore
import SwiftUI

/// What the card of somebody says. In words and without a view, so that a test can read it.
struct PersonCard: Equatable {
  struct Row: Equatable {
    let name: String
    let value: String
    /// A second line that is not as loud.
    var detail: String?
    var isStrong = false
  }
  /// The newest work that is done.
  struct Finished: Equatable {
    /// Of the work.
    let id: String
    let task: String
    let at: Date
    /// The card tells about that work already.
    var isTold = false
    /// Nil when there is nothing to read.
    let result: WorkResult?
  }
  struct Earlier: Equatable, Identifiable {
    let id: String
    let task: String
    let end: String
  }

  let name: String
  var role: String?
  let look: PersonLook
  let state: String
  var rows: [Row] = []
  var finished: Finished?
  var earlier: [Earlier] = []
  /// Some of the earlier work still goes on.
  var hasMoreAtWork = false
  /// There is more than the card tells, or there may be. Nobody knows how much.
  var leavesOut = false
  /// Instead of rows, when there is nothing to tell.
  var note: String?
  /// Why that may not be all.
  var hint: String?
  /// The session that a button opens.
  var opens: Session?
}

extension PersonCard {
  /// How many pieces of earlier work the card has room for.
  private static let most = 8

  /// Of a member, or of a helper as `ControlRoom.Team.temporary` gives it.
  init(_ member: ControlRoom.Member, in team: ControlRoom.Team, of room: ControlRoom, _ time: RoomTime) {
    name = member.name
    role = member.role?.showingHiddenInProse
    look = member.look
    state = time.then + member.words(at: time.shownAt)
    let shown = member.work.first
    if shown == nil, member.state == .idle {
      note = member.leavesOut ? "ไม่พบงานล่าสุด" : "ไม่มีงานใน 7 วันที่ผ่านมา"
      hint = member.leavesOut ? "อ่านประวัติงานได้ไม่ครบ อาจมีงานที่ไม่ขึ้นตรงนี้" : nil
      return
    }
    rows = [Self.task(shown?.task ?? member.task, shown?.state ?? member.state, movedAt: shown?.movedAt, time)]
    if let shown { rows += Self.rows(shown, in: team, of: room, time) }
    let done = member.work.first { if case .done = $0.state { true } else { false } }
    finished = done.map { work in
      Finished(id: work.id, task: Self.words(work.task), at: work.endedAt, isTold: work.id == shown?.id, result: work.result)
    }
    let others = member.work.dropFirst().filter { $0.id != done?.id }
    earlier = others.prefix(Self.most).map { Earlier(id: $0.id, task: Self.words($0.task), end: Self.end($0.state, movedAt: $0.movedAt, time)) }
    hasMoreAtWork = others.contains { $0.state.goesOn }
    leavesOut = member.leavesOut || others.count > Self.most
  }

  init(headOf team: ControlRoom.Team, _ time: RoomTime) {
    let session = team.head
    name = team.leader
    role = team.leader == team.label ? nil : team.label
    look = PersonLook(head: session)
    state = time.then + look.word
    guard let session else {
      note = "\(time.then)ไม่มีห้องเปิดอยู่ในโฟลเดอร์นี้"
      return
    }
    rows = [Row(name: "ห้อง", value: session.title.showingHiddenInProse, isStrong: true)]
    if session.state.needsOwner, let wait = team.waits[session.id] { rows.append(Self.row(wait, time)) }
    if let doing = session.nowDoing { rows.append(Row(name: time.isPast ? "ตอนนั้นทำ" : "กำลังทำ", value: doing.showingHiddenInProse)) }
    if let steps = session.steps.progress { rows.append(Row(name: "ขั้นตอน", value: "ทำแล้ว \(steps.done) จาก \(steps.total) ขั้น")) }
    if let moved = team.movedAt[session.id] { rows.append(Row(name: "ขยับล่าสุด", value: time.ago(moved))) }
    if session.canOpen, !time.isPast { opens = session }
  }

  /// What a helper does, on one line of a list.
  static func line(_ helper: ControlRoom.Member, _ time: RoomTime) -> String {
    let work = helper.work.first
    let state = helper.state.goesOn ? time.then + helper.words(at: time.shownAt) : end(helper.state, movedAt: work?.movedAt, time)
    return [state, work?.phase.map { "ขั้น \($0.showingHiddenInProse)" }, work?.startedAt.map { "เริ่ม \(time.at($0))" }]
      .compactMap(\.self).joined(separator: " · ")
  }

  private static func words(_ task: String?) -> String { task?.showingHiddenInProse ?? "ไม่มีชื่องาน" }

  private static func task(_ task: String?, _ state: MemberState, movedAt: Date?, _ time: RoomTime) -> Row {
    if state.goesOn { return Row(name: time.isPast ? "ตอนนั้นทำ" : "กำลังทำ", value: words(task), isStrong: true) }
    return Row(name: "งานล่าสุด", value: words(task), detail: end(state, movedAt: movedAt, time))
  }

  private static func rows(_ work: ControlRoom.Work, in team: ControlRoom.Team, of room: ControlRoom, _ time: RoomTime) -> [Row] {
    let head = team.id == "." || team.headName == nil ? team.leader : "\(team.leader) หัวหน้าทีม"
    // Claude can list a session in another folder than the one that keeps its work, so the room of another team can be the
    // one. While the work goes on it is open, also when it is not found.
    let session = room.session(work.session).map { "ห้อง: \($0.title.showingHiddenInProse)" }
    var rows = [Row(
      name: "สั่งโดย", value: work.isPassedOn ? "ผู้ช่วยอีกคนในห้องนี้" : work.folder.map { "ห้องในโฟลเดอร์ \($0.showingHiddenInProse)" } ?? head,
      detail: session ?? (work.state.goesOn ? nil : "ห้องที่ปิดไปแล้ว"))]
    if let phase = work.phase { rows.append(Row(name: "ขั้น", value: phase.showingHiddenInProse)) }
    if let start = work.startedAt {
      let took: String? =
        switch work.state {
        case .working, .quiet: "\(time.isPast ? "ตอนนั้น" : "")ผ่านไป \(span(from: start, to: time.shownAt))"
        case .done(let at): "ใช้เวลา \(span(from: start, to: at))"
        case .broken(let at): "ทำไป \(span(from: start, to: at))"
        case .idle, .unknown: nil
        }
      rows.append(Row(name: "เริ่มเมื่อ", value: [time.at(start), took].compactMap(\.self).joined(separator: " · ")))
    }
    if work.state.goesOn { rows.append(Row(name: "ขยับล่าสุด", value: time.ago(work.movedAt), detail: work.action?.showingHiddenInProse)) }
    return rows
  }

  private static func end(_ state: MemberState, movedAt: Date?, _ time: RoomTime) -> String {
    switch state {
    case .working, .quiet: time.isPast ? "ตอนนั้นยังทำอยู่" : "ยังทำอยู่"
    case .done(let at): "เสร็จ\(time.on(at))"
    case .broken(let at): "พัง\(time.on(at))"
    // The last sign of it is all there is to go by.
    case .idle, .unknown: "ไม่รู้ว่าจบไหม" + (movedAt.map { " · ขยับล่าสุด \(time.at($0))" } ?? "")
    }
  }

  private static func row(_ wait: ControlRoom.Wait, _ time: RoomTime) -> Row {
    if time.isPast { return Row(name: "ตอนนั้นรอคุณ", value: (wait.isExact ? "ตั้งแต่ " : "ก่อน ") + time.at(wait.since)) }
    return Row(name: "รอคุณมา", value: (wait.isExact ? "" : "อย่างน้อย ") + span(from: wait.since, to: time.now))
  }
}

extension MemberState {
  var goesOn: Bool {
    switch self {
    case .working, .quiet: true
    case .broken, .done, .idle, .unknown: false
    }
  }
}

extension ControlRoom.Work {
  fileprivate var endedAt: Date { if case .done(let at) = state { at } else { movedAt } }
}

/// The card of whoever is selected.
struct PersonCardView: View {
  let card: PersonCard
  let mark: PersonMark
  let time: RoomTime
  let store: HuddleStore
  let reading: Reading
  /// The result that is unfolded, as it was then. It stays until it is folded, or the text would change under whoever reads it.
  @State private var opened: PersonCard.Finished?

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .top, spacing: 14) {
        mark
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 10) {
            Text(card.name).font(.system(size: 20, weight: .bold)).lineLimit(2).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            state
          }
          if let role = card.role, !role.isEmpty {
            Text(role).font(.system(size: 13)).foregroundStyle(Night.quiet).lineLimit(3).fixedSize(horizontal: false, vertical: true).help(role)
          }
        }
        .frame(minHeight: mark.size)
      }
      if let note = card.note {
        VStack(alignment: .leading, spacing: 1) {
          Text(note).foregroundStyle(Night.quiet)
          if let hint = card.hint { small(hint).fixedSize(horizontal: false, vertical: true) }
        }
      }
      if !card.rows.isEmpty {
        VStack(alignment: .leading, spacing: 9) { ForEach(card.rows, id: \.name) { row($0) } }
      }
      if let finished = opened ?? card.finished { result(finished) }
      if !card.earlier.isEmpty || card.leavesOut { earlier }
      if let session = card.opens {
        Button("เปิดใน Claude") { store.open(session) }.buttonStyle(PressStyle(look: .outline, fullWidth: true)).fontWeight(.semibold)
      }
    }
    .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Night.card, in: .rect(cornerRadius: 18))
    .overlay { RoundedRectangle(cornerRadius: 18).stroke(Night.line) }
    .onChange(of: opened != nil, initial: true) { reading.isUnfolded = $1 }
  }

  @ViewBuilder private var state: some View {
    if card.look == .waiting, !mark.isPast { AlertLabel(card.state) } else {
      Text(card.state).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
        .foregroundStyle(card.look == .broken || mark.isPast ? card.look.ink(isPast: mark.isPast) : Night.text)
        .padding(.horizontal, 9).padding(.vertical, 2).overlay { Capsule().stroke(.white.opacity(0.28)) }.fixedSize()
    }
  }

  private func row(_ row: PersonCard.Row) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(row.name).foregroundStyle(Night.quiet).frame(width: 88, alignment: .leading)
      VStack(alignment: .leading, spacing: 1) {
        Text(row.value).fontWeight(row.isStrong ? .bold : .regular).lineLimit(4)
        if let detail = row.detail { Text(detail).font(.system(size: 12.5)).foregroundStyle(Night.quiet).lineLimit(2) }
      }
      .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .combine)
  }

  private func result(_ finished: PersonCard.Finished) -> some View {
    let newest = card.finished
    let hasNewer = newest.map { $0.at > finished.at && $0.result != nil && ($0.id != finished.id || $0.result != finished.result) } ?? false
    let isTold = !hasNewer && newest?.id == finished.id && newest?.isTold == true
    // Said anew each time, because one that stays open over midnight is of yesterday then.
    let when = time.on(finished.at)
    return VStack(alignment: .leading, spacing: 9) {
      if hasNewer {
        Button { opened = nil } label: {
          Text("มีผลงานใหม่กว่านี้ · ").foregroundStyle(Night.quiet) + Text("ดู").foregroundStyle(Night.text).underline()
        }
        .buttonStyle(PressStyle()).font(.system(size: 13))
      }
      row(.init(
        name: hasNewer ? "กำลังอ่าน" : "ผลงานล่าสุด", value: isTold ? when : finished.task, detail: isTold ? nil : when))
      if let result = finished.result {
        ResultView(result: result, isOpen: opened != nil) { opened = opened == nil ? finished : nil }
          // Another text starts as if nothing had been there before it.
          .id(finished.id)
          .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TeamPage.cards)).minY } action: { reading.moved(by: $1 - $0) }
      } else {
        ResultView.nothing
      }
    }
  }

  private var earlier: some View {
    VStack(alignment: .leading, spacing: 7) {
      if !card.earlier.isEmpty { Text(card.hasMoreAtWork ? "งานอื่น" : "งานก่อนหน้า").foregroundStyle(Night.quiet) }
      ForEach(card.earlier) { work in
        VStack(alignment: .leading, spacing: 0) {
          Text(work.task).lineLimit(1)
          small(work.end)
        }
        .help(work.task).accessibilityElement(children: .combine)
      }
      if card.leavesOut { small("แสดงเฉพาะงานล่าสุด") }
    }
  }

  private func small(_ text: String) -> some View { Text(text).font(.system(size: 12.5)).foregroundStyle(Night.quiet) }
}

/// The first lines of a result, and all of it on demand.
private struct ResultView: View {
  let result: WorkResult
  let isOpen: Bool
  let toggle: () -> Void
  @State private var loaded: ResultText?
  /// How high the first lines are, and how high they would be if none was left out.
  @State private var heights: (shown: CGFloat, whole: CGFloat) = (0, 0)

  private static let leading: CGFloat = 2
  static var nothing: some View { Text("ยังไม่มีข้อความสรุปให้อ่าน").foregroundStyle(Night.quiet) }

  var body: some View {
    let text = ResultCache.cached(result) ?? loaded
    Group {
      if let text, text.isEmpty { Self.nothing } else if let text { block(text) } else { Color.clear.frame(height: 1) }
    }
    .task(id: result) { loaded = await ResultCache.load(result) }
  }

  private func block(_ text: ResultText) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if isOpen {
        LazyVStack(alignment: .leading, spacing: Self.leading) {
          ForEach(text.blocks.indices, id: \.self) { Text(text.blocks[$0]).fixedSize(horizontal: false, vertical: true) }
        }
      } else {
        start(text.start)
      }
      if text.isCut || heights.whole > heights.shown + 1 {
        Button(isOpen ? "ย่อ" : "อ่านทั้งหมด") { toggle() }.buttonStyle(PressStyle(look: .outline)).font(.system(size: 13, weight: .medium))
      }
    }
    .font(.system(size: 13.5)).lineSpacing(Self.leading).textSelection(.enabled)
    .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Night.code, in: .rect(cornerRadius: 11))
  }

  private func start(_ text: AttributedString) -> some View {
    Text(text).lineLimit(ResultText.lines).fixedSize(horizontal: false, vertical: true)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.shown = $0 }
      .background(alignment: .topLeading) {
        Text(text).fixedSize(horizontal: false, vertical: true).hidden()
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.whole = $0 }
      }
  }
}
