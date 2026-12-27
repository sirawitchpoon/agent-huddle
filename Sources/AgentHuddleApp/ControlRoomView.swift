import HuddleCore
import SwiftUI

/// The window of the control room. Its first page has what waits for the owner on the left, and who does what as a chart of
/// stars. A click on somebody leads to the page of the team.
struct ControlRoomView: View {
  let store: HuddleStore
  static let smallest = CGSize(width: 1180, height: 760)
  static let usual = CGSize(width: 1440, height: 900)
  static let barHeight: CGFloat = 54
  private static let column: CGFloat = 352

  var body: some View {
    // For the ages on show. The states come with every snapshot.
    TimelineView(.periodic(from: .now, by: 10)) { context in
      if let room = store.snapshot.controlRoom { page(room, now: max(context.date, room.readAt ?? .distantPast)) } else {
        Text("ยังไม่ได้ตั้งค่าห้องควบคุม").foregroundStyle(Night.quiet).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .font(.system(size: 14)).foregroundStyle(Night.text)
    .background { NightSky(isLit: store.snapshot.controlRoom?.trouble == nil) }
    .overlay(alignment: .bottom) { NoticeBar(store: store).frame(maxWidth: 420).padding(.bottom, 16) }
    .environment(\.colorScheme, .dark)
    .ignoresSafeArea()
  }

  private func page(_ room: ControlRoom, now: Date) -> some View {
    VStack(spacing: 0) {
      if case .team(let id, let person) = store.place, let team = room.team(id) {
        bar(room, team, now: now)
        TeamPage(room: room, team: team, person: person, now: now, store: store)
      } else {
        bar(room, now: now)
        home(room, now: now)
      }
    }
  }

  private func home(_ room: ControlRoom, now: Date) -> some View {
    HStack(alignment: .top, spacing: 0) {
      ScrollView { WaitingColumn(room: room, now: now, store: store).padding(22) }
        .scrollBounceBehavior(.basedOnSize).scrollIndicators(.never).frame(width: Self.column + 22)
      if room.readAt != nil {
        ChartView(room: room, now: now, store: store).overlay(alignment: .bottom) { if room.teams.isEmpty { noTeams(room) } }
      } else {
        Color.clear
      }
    }
  }

  private func bar(_ room: ControlRoom, _ team: ControlRoom.Team? = nil, now: Date) -> some View {
    HStack(spacing: 10) {
      Image(nsImage: HuddleMark.image(size: 24)).accessibilityHidden(true)
      if let team {
        Button { store.goHome() } label: {
          Label("ห้องควบคุม", systemImage: "chevron.left").labelStyle(BackStyle()).foregroundStyle(Night.quiet)
        }
        .buttonStyle(PressStyle()).keyboardShortcut(.cancelAction).help("กลับไปห้องควบคุม (Esc)").accessibilityLabel("กลับไปห้องควบคุม")
        Text(team.label).font(.system(size: 15, weight: .bold)).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
      } else {
        Text("ห้องควบคุม").font(.system(size: 15, weight: .bold))
      }
      Spacer()
      Circle().fill(room.trouble == nil ? Night.text : Night.trouble).frame(width: 8, height: 8).accessibilityHidden(true)
      Text(room.host.isEmpty ? "ยังไม่พร้อม" : room.host).fontWeight(.semibold)
      Text(freshness(room, now: now)).foregroundStyle(room.trouble == nil ? Night.quiet : Night.trouble).monospacedDigit()
    }
    // The buttons of the window lie on the left.
    .padding(.leading, 84).padding(.trailing, 20).frame(height: Self.barHeight)
    .background(Night.bar).overlay(alignment: .bottom) { Night.line.frame(height: 1) }
  }

  private func freshness(_ room: ControlRoom, now: Date) -> String {
    guard let readAt = room.readAt else {
      return switch room.trouble {
      case nil: "กำลังอ่าน…"
      case .settings, .file: ""
      case .unreachable: "ต่อไม่ได้"
      case .unreadable: "อ่านทีมไม่ได้"
      }
    }
    if room.trouble != nil { return "ข้อมูล" + RoomTime(room, now: now).on(readAt) }
    let seconds = Int(now.timeIntervalSince(readAt))
    return seconds < 15 ? "อัปเดตเมื่อครู่" : "อัปเดต \(seconds) วินาทีก่อน"
  }

  private func noTeams(_ room: ControlRoom) -> some View {
    VStack(spacing: 6) {
      Text(room.trouble == nil ? "ยังไม่มีทีม" : "ตอนนั้นยังไม่มีทีม").font(.system(size: 17, weight: .semibold))
      Text("โฟลเดอร์ที่มีไฟล์สมาชิกใน .claude/agents จะขึ้นที่นี่เอง").foregroundStyle(Night.quiet)
    }
    .padding(.bottom, 60)
  }
}

private struct BackStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 5) {
      configuration.icon.font(.system(size: 12, weight: .semibold))
      configuration.title
    }
    .padding(.vertical, 8).padding(.trailing, 4)
  }
}

/// Stars mean that the computer answers. They do not move.
private struct NightSky: View {
  let isLit: Bool
  var body: some View {
    ZStack {
      LinearGradient(colors: Night.sky, startPoint: .top, endPoint: .bottom)
      if isLit {
        Canvas { context, size in
          var seed: UInt32 = 7
          func random() -> CGFloat {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return CGFloat(seed) / CGFloat(UInt32.max)
          }
          for _ in 0..<130 {
            let radius = random() * 1.1 + 0.35
            let spot = CGRect(x: random() * size.width, y: random() * size.height * 0.85, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: spot), with: .color(.white.opacity(random() * 0.35 + 0.1)))
          }
        }
      }
    }
    .accessibilityHidden(true)
  }
}

// MARK: What waits

/// What the owner has to know first, and how sure that is.
struct RoomNews {
  struct Entry {
    let session: Session
    let team: ControlRoom.Team
    /// When something was last said in it. Nil when nothing ever was.
    var movedAt: Date? { team.movedAt[session.id] }
    var wait: ControlRoom.Wait? { team.waits[session.id] }
  }
  struct Broken {
    let work: ControlRoom.BrokenWork
    let team: ControlRoom.Team
  }
  /// Whoever has waited longest comes first.
  let waiting: [Entry]
  /// The last one comes first.
  let broken: [Broken]
  /// A turn can end with a question in plain text, and Claude reports that as resting.
  let ended: [Entry]

  init(_ room: ControlRoom) {
    let teams = [room.center] + room.teams
    let entries = teams.flatMap { team in team.sessions.map { Entry(session: $0, team: team) } }
    func moved(_ entry: Entry) -> Date { entry.movedAt ?? .distantPast }
    // Those that nobody saw begin come first, by what was last said in them.
    func order(_ entry: Entry) -> (Date, Date) { (entry.wait?.since ?? .distantPast, moved(entry)) }
    waiting = entries.filter { $0.session.state.needsOwner }.sorted { order($0) < order($1) }
    broken = teams.flatMap { team in team.broken.map { Broken(work: $0, team: team) } }.sorted { $0.work.at > $1.work.at }
    ended = entries.filter { entry in
      // A background session is done or failed where any other one is idle.
      guard [.idle, .done, .failed].contains(entry.session.state), let at = entry.movedAt, let readAt = room.readAt else { return false }
      return readAt.timeIntervalSince(at) < 3600
    }.sorted { moved($0) > moved($1) }
  }

  func headline(_ time: RoomTime) -> String {
    // Not "nothing waits" while somebody may have asked in plain text a moment before.
    let mayHaveAsked = ended.isEmpty ? nil : "ไม่มีคำขอค้างอยู่"
    if time.isPast { return time.on(time.shownAt) + " " + (waiting.isEmpty ? mayHaveAsked ?? "ไม่มีเรื่องรออยู่" : "มี \(waiting.count) เรื่องรออยู่") }
    return waiting.isEmpty ? mayHaveAsked ?? "ไม่มีอะไรรอคุณ" : "\(waiting.count) เรื่องรอคุณ"
  }
}

private struct WaitingColumn: View {
  let room: ControlRoom
  let now: Date
  let store: HuddleStore

  private var isPast: Bool { room.trouble != nil }
  private var time: RoomTime { RoomTime(room, now: now) }

  var body: some View {
    let news = RoomNews(room)
    VStack(alignment: .leading, spacing: 14) {
      if isPast { Unsure(room: room, now: now) }
      if room.readAt != nil {
        Text(news.headline(time)).font(.system(size: isPast ? 15 : 27, weight: isPast ? .semibold : .bold))
          .foregroundStyle(isPast ? Night.quiet : news.waiting.isEmpty ? Night.text : Night.alertText).accessibilityAddTraits(.isHeader)
        ForEach(news.waiting, id: \.session.id) {
          WaitingCard(session: $0.session, team: $0.team, wait: $0.wait, room: room, now: now, store: store)
        }
        if !news.broken.isEmpty { brokenWork(news.broken) }
        if !news.ended.isEmpty { endedTurns(news.ended) }
      } else if !isPast {
        Text("กำลังอ่านจาก \(room.host)…").font(.system(size: 17, weight: .semibold)).foregroundStyle(Night.quiet)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func brokenWork(_ broken: [RoomNews.Broken]) -> some View {
    card(isPast ? "ตอนนั้นพัง \(broken.count) งาน" : "พัง \(broken.count) งาน", note: "เริ่มแล้วไม่จบ หรือจบด้วยข้อผิดพลาด") {
      ForEach(broken.prefix(6), id: \.work.id) { entry in
        let member = entry.work.member
        let (title, detail) = (member.task?.showingHiddenInProse ?? "ไม่มีชื่องาน", "\(member.name) · \(entry.team.label) · \(time.ago(entry.work.at))")
        Button { store.show(entry.team.id, entry.work.isHelper ? .helper(entry.work.id) : .member(member.id)) } label: {
          PersonRow(
            mark: PersonMark(name: member.id, picture: member.picture, color: member.color, look: .broken, isPast: isPast, size: 28),
            title: title, detail: detail)
        }
        .buttonStyle(PressStyle()).accessibilityLabel(title).accessibilityValue(detail)
      }
      if broken.count > 6 { Text("และอีก \(broken.count - 6) งาน").font(.system(size: 12.5)).foregroundStyle(Night.quiet) }
    }
  }

  private func endedTurns(_ ended: [RoomNews.Entry]) -> some View {
    card(isPast ? "ตอนนั้นจบรอบแล้ว" : "จบรอบแล้ว", note: "อาจมีคำถามทิ้งไว้ในข้อความ") {
      ForEach(ended, id: \.session.id) { entry in
        HStack(spacing: 10) {
          PersonRow(
            mark: PersonMark(name: entry.team.sign, picture: entry.team.headPicture, look: PersonLook(head: entry.session), isPast: isPast, size: 28),
            title: entry.session.title.showingHiddenInProse, detail: entry.team.who(entry.session) + (entry.movedAt.map { " · " + time.ago($0) } ?? ""))
          Spacer(minLength: 0)
          if entry.session.canOpen, !isPast {
            Button("เปิด") { store.open(entry.session) }.buttonStyle(PressStyle(look: .outline)).font(.system(size: 13, weight: .medium))
              .accessibilityLabel("เปิด \(entry.session.title)")
          }
        }
      }
    }
  }

  private func card(_ title: String, note: String, @ViewBuilder _ rows: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).fontWeight(.semibold)
      Text(note).font(.system(size: 12.5)).foregroundStyle(Night.quiet)
      rows()
    }
    .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Night.card, in: .rect(cornerRadius: 18))
  }
}

/// It must not look like "nothing waits" when nobody knows.
struct Unsure: View {
  let room: ControlRoom
  let now: Date

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(title).font(.system(size: 19, weight: .bold))
        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
      Text(reason).fixedSize(horizontal: false, vertical: true)
    }
    .foregroundStyle(Color(nsColor: NSColor(hex: 0xFFE1A1)))
    .padding(.vertical, 13).padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(nsColor: NSColor(hex: 0x2B2210)), in: .rect(cornerRadius: 14))
    .overlay { RoundedRectangle(cornerRadius: 14).stroke(Color(nsColor: NSColor(hex: 0x8A6A22))) }
    .accessibilityElement(children: .combine)
  }

  private var title: String {
    switch room.trouble {
    case .settings: "ใช้ค่าตั้งห้องควบคุมไม่ได้"
    case .file: "อ่านไฟล์ค่าตั้งไม่ได้"
    case .unreachable, .unreadable, nil: "ไม่รู้ว่าตอนนี้มีอะไรรอคุณไหม"
    }
  }

  private var reason: String {
    let what: String
    switch room.trouble {
    case .file:
      return "รูปที่ตั้งไว้และห้องควบคุมจึงไม่ขึ้น มักเป็น , หรือ \" ที่ขาดไปใน config.json ดูวิธีหาจุดที่ผิดใน README แก้แล้วเปิดแอปใหม่"
    case .settings: return "ส่วน controlRoom ใน config.json ต้องมี host กับ root และ root ต้องขึ้นต้นด้วย / หรือ ~/ แก้แล้วเปิดแอปใหม่"
    case .unreadable: what = "\(room.host) ตอบ แต่อ่านข้อมูลทีมไม่ได้"
    case .unreachable, nil: what = "ต่อ \(room.host) ไม่ได้"
    }
    guard let readAt = room.readAt else {
      let hint = room.trouble == .unreadable ? " ตรวจว่า root ใน config.json เป็นโฟลเดอร์ที่มีอยู่จริงบนเครื่องนั้น" : ""
      return "\(what) และยังไม่เคยอ่านได้ กำลังลองใหม่\(hint)"
    }
    return "\(what) เห็นครั้งสุดท้าย \(RoomTime(room, now: now).at(readAt)) (\(span(from: readAt, to: now))ก่อน) กำลังลองใหม่"
  }
}

struct WaitingCard: View {
  let session: Session
  let team: ControlRoom.Team
  let wait: ControlRoom.Wait?
  let room: ControlRoom
  let now: Date
  let store: HuddleStore

  private var isPast: Bool { room.trouble != nil }

  var body: some View {
    VStack(alignment: .leading, spacing: 11) {
      HStack(alignment: .top, spacing: 12) {
        PersonMark(name: team.sign, picture: team.headPicture, look: .waiting, isPast: isPast, size: 42)
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 8) {
            if isPast { Text("ตอนนั้น\(kind)").foregroundStyle(Night.quiet) } else { AlertLabel(kind) }
            if let wait {
              Text(age(of: wait)).font(.system(size: 12.5)).foregroundStyle(Night.quiet)
            }
          }
          Text(session.title.showingHiddenInProse).font(.system(size: 15.5, weight: .bold)).lineLimit(3)
          Text(team.who(session)).foregroundStyle(Night.quiet).lineLimit(1)
        }
      }
      if let command = session.lastCommand {
        VStack(alignment: .leading, spacing: 5) {
          // What it asks about is not known here, only what it did last.
          Text("คำสั่งล่าสุดในห้องนี้").font(.system(size: 12.5)).foregroundStyle(Night.quiet)
          Text(command.showingHidden).font(.system(size: 12.5, design: .monospaced)).lineLimit(5)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Night.code, in: .rect(cornerRadius: 11))
        }
      }
      if isPast {
        Text("เปิดไปตอบได้เมื่อต่อ \(room.host) ได้อีกครั้ง").foregroundStyle(Night.trouble).font(.system(size: 13, weight: .medium))
      } else if session.canOpen {
        Button("เปิดใน Claude เพื่อตอบ") { store.open(session) }.buttonStyle(PressStyle(look: .solid, fullWidth: true)).fontWeight(.semibold)
      } else {
        Text("ห้องนี้เปิดจาก Claude ในเครื่องนี้ไม่ได้ ต้องตอบที่ \(room.host)").font(.system(size: 13)).foregroundStyle(Night.quiet)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Night.card, in: .rect(cornerRadius: 18))
    .overlay { RoundedRectangle(cornerRadius: 18).stroke(isPast ? Night.line : Color(nsColor: NSColor(hex: 0xD80029))) }
  }

  private func age(of wait: ControlRoom.Wait) -> String {
    if isPast { return (wait.isExact ? "ตั้งแต่ " : "ก่อน ") + RoomTime(room, now: now).at(wait.since) }
    return (wait.isExact ? "รอมา " : "รอมาอย่างน้อย ") + span(from: wait.since, to: now)
  }

  private var kind: String {
    if case .waiting(let what) = session.state, what.contains("permission") { "รออนุญาต" } else { "รอคุณ" }
  }
}

extension ControlRoom {
  func team(_ id: String) -> Team? { ([center] + teams).first { $0.id == id } }
  func session(_ id: SessionID) -> Session? { ([center] + teams).lazy.flatMap(\.sessions).first { $0.id == id } }
}

extension ControlRoom.Team {
  var headLabel: String { (headName ?? "หัวหน้า").showingHiddenInProse }
  var label: String { name.showingHiddenInProse }
  /// What its head goes by. The centre is no team, so there its own name says more than the word for a head.
  var leader: String { id == "." ? headName?.showingHiddenInProse ?? label : headLabel }
  /// What the constellation of its head is drawn from.
  var sign: String { id + " " + (headName ?? "") }
  /// Whose session that is. One in a folder below the team is not the head's.
  func who(_ session: Session) -> String {
    if session.projectRoot == head?.projectRoot { return id == "." ? leader : "\(headLabel) · \(label)" }
    return "\((session.projectRoot as NSString).lastPathComponent.showingHiddenInProse) · \(label)"
  }

  /// The sessions that nobody on the chart stands for.
  var otherSessions: [Session] { sessions.filter { $0.id != head?.id } }

  /// How much the team has to be seen, its members aside.
  var weight: StarChart.Weight { sessions.map { PersonLook(head: $0).weight }.max() ?? .resting }

  /// Who has no place on the chart, by what they do, so that nobody is missing without a word. `drawn` holds the members
  /// who do have one.
  func uncounted(drawn: [Int]) -> [String] {
    func counts(_ looks: [PersonLook]) -> [String] {
      [PersonLook.waiting, .broken, .working, .quiet, .unknown, .done, .idle].compactMap { look in
        let count = looks.count { $0 == look }
        return count == 0 ? nil : "\(look.word) \(count)"
      }
    }
    func group(_ name: String, _ looks: [PersonLook]) -> [String] { looks.isEmpty ? [] : [name + counts(looks).joined(separator: " ")] }
    let others = otherSessions.map { PersonLook(head: $0) }
    let rest = counts(members.indices.filter { !drawn.contains($0) }.map { members[$0].look }) + group("ผู้ช่วย ", helpers.map { PersonLook($0.state) })
    // The end is what gets lost when there is no room.
    return others.contains(.waiting) ? group("ห้องอื่น ", others) + rest : rest + group("ห้องอื่น ", others)
  }
}

// MARK: Who does what

private struct ChartView: View {
  let room: ControlRoom
  let now: Date
  let store: HuddleStore

  private var isPast: Bool { room.trouble != nil }
  private var time: RoomTime { RoomTime(room, now: now) }
  private var then: String { time.then }

  private func chart(in size: CGSize) -> StarChart {
    StarChart(room.teams.map { $0.members.map(\.look.weight) }, heads: room.teams.map(\.weight), in: size)
  }

  var body: some View {
    VStack(spacing: 0) {
      GeometryReader { geometry in
        let chart = chart(in: geometry.size)
        ZStack {
          Canvas { context, _ in draw(chart, in: context) }.accessibilityHidden(true)
          ForEach(chart.teams, id: \.index) { place in
            let team = room.teams[place.index]
            ForEach(place.members, id: \.member) { star in
              let member = team.members[star.member]
              person(
                member.name,
                PersonMark(
                  name: member.id, picture: member.picture, color: member.color, look: member.look, isPast: isPast, size: chart.memberSize),
                words: member.words(at: time.shownAt), help: member.help(time), at: star.at
              ) { store.show(team.id, .member(member.id)) }
            }
            head(team, size: chart.headSize, at: place.head)
            let rest = team.uncounted(drawn: place.members.map(\.member))
            teamLabel(team, rest)
              .position(x: place.head.x, y: place.head.y + chart.headSize / 2 + StarChart.gap + StarChart.label.height + StarChart.teamLabel.height / 2)
          }
          head(room.center, size: chart.centerSize, at: chart.center)
          let rest = room.center.uncounted(drawn: [])
          if !rest.isEmpty {
            note(rest).lineLimit(2).frame(width: StarChart.centerNote.width, height: StarChart.centerNote.height, alignment: .top)
              .position(
                x: chart.center.x,
                y: chart.center.y + chart.centerSize / 2 + StarChart.gap + StarChart.label.height + StarChart.centerNote.height / 2)
          }
        }
        .accessibilityElement(children: .contain)
      }
      others(chart(in: ControlRoomView.usual).others)
    }
  }

  private func draw(_ chart: StarChart, in context: GraphicsContext) {
    for place in chart.teams {
      let team = room.teams[place.index]
      context.link(chart.center, place.head, isLit: PersonLook(head: team.head).isBright, isPast: isPast)
      for star in place.members { context.link(place.head, star.at, isLit: team.members[star.member].look.isBright, isPast: isPast) }
    }
  }

  private func headHelp(_ team: ControlRoom.Team) -> String {
    let session = team.head.map { "ห้อง: \($0.title.showingHiddenInProse)" } ?? "\(then)ไม่มีห้องเปิดอยู่ในโฟลเดอร์นี้"
    return "\(team.leader) · \(team.label)\n\(session)"
  }

  private func head(_ team: ControlRoom.Team, size: CGFloat, at point: CGPoint) -> some View {
    let look = PersonLook(head: team.head)
    return person(
      team.leader, PersonMark(name: team.sign, picture: team.headPicture, look: look, isPast: isPast, size: size), words: look.word,
      help: headHelp(team), at: point
    ) { store.show(team.id) }
  }

  private func person(
    _ name: String, _ mark: PersonMark, words: String, help: String, at point: CGPoint, _ go: @escaping () -> Void
  ) -> some View {
    let look = mark.look
    return Button(action: go) {
      VStack(spacing: StarChart.gap) {
        mark
        VStack(spacing: 0) {
          Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(look.isDim || isPast ? Night.quiet : Night.text)
          Text(then + words).font(.system(size: 12.5, weight: look == .waiting || look == .broken ? .bold : .regular))
            .foregroundStyle(look.ink(isPast: isPast))
        }
        .lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 5)
        .background(Night.bar.opacity(0.86), in: .rect(cornerRadius: 6))
        .frame(width: StarChart.label.width, height: StarChart.label.height, alignment: .top)
      }
    }
    .buttonStyle(PressStyle()).help(help + "\nคลิกเพื่อดูทีม").accessibilityLabel("\(name) \(then)\(words)")
    .position(x: point.x, y: point.y + (StarChart.gap + StarChart.label.height) / 2)
  }

  private func note(_ rest: [String]) -> some View {
    Text((isPast ? "ตอนนั้นอีก: " : "อีก: ") + rest.joined(separator: " · ")).font(.system(size: 12.5)).foregroundStyle(Night.quiet)
      .minimumScaleFactor(0.75).multilineTextAlignment(.center)
      .padding(.horizontal, 5).background(Night.bar.opacity(0.86), in: .rect(cornerRadius: 6))
      .help(rest.joined(separator: "\n"))
  }

  private func teamLabel(_ team: ControlRoom.Team, _ rest: [String]) -> some View {
    VStack(spacing: 0) {
      Button { store.show(team.id) } label: {
        Text(team.label).font(.system(size: 15, weight: .bold)).foregroundStyle(Night.text)
          .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.75)
          .padding(.horizontal, 8).background(Night.bar.opacity(0.86), in: .rect(cornerRadius: 7))
      }
      .buttonStyle(PressStyle()).help("\(team.label)\nคลิกเพื่อดูทีม")
      if !rest.isEmpty { note(rest).lineLimit(2) }
    }
    .frame(width: StarChart.teamLabel.width, height: StarChart.teamLabel.height, alignment: .top)
  }

  /// The teams that the chart has no room for. They take as many lines as they need, up to where they would push it away.
  @ViewBuilder private func others(_ others: [Int]) -> some View {
    if !others.isEmpty {
      let list = LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 10)], alignment: .leading, spacing: 8) {
        ForEach(others, id: \.self) { otherTeam(room.teams[$0]) }
      }
      .padding(.horizontal, 16).padding(.vertical, 12)
      if others.count <= 6 { list } else { ScrollView { list }.frame(height: 128).scrollIndicators(.visible) }
    }
  }

  private func otherTeam(_ team: ControlRoom.Team) -> some View {
    let look = PersonLook(head: team.head)
    let rest = team.uncounted(drawn: [])
    return Button { store.show(team.id) } label: {
      HStack(spacing: 8) {
        PersonMark(name: team.sign, picture: team.headPicture, look: look, isPast: isPast, size: 26)
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: 6) {
            Text(team.label).fontWeight(.semibold).foregroundStyle(Night.text).truncationMode(.middle)
            Text(then + look.word).font(.system(size: 12.5, weight: look == .waiting ? .bold : .regular))
              .foregroundStyle(look == .waiting && !isPast ? Night.alertText : Night.quiet).fixedSize()
          }
          Text(rest.isEmpty ? "ไม่มีสมาชิก" : then + rest.joined(separator: " · ")).font(.system(size: 12.5)).foregroundStyle(Night.quiet)
            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.vertical, 6).padding(.horizontal, 11).background(Night.card, in: .rect(cornerRadius: 14))
    }
    .buttonStyle(PressStyle()).help(([headHelp(team)] + rest + ["คลิกเพื่อดูทีม"]).joined(separator: "\n"))
  }
}
