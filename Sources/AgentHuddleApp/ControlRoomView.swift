import HuddleCore
import SwiftUI

/// The first page of the control room: what waits for the owner on the left, and who does what as a chart of stars.
struct ControlRoomView: View {
  let store: HuddleStore
  static let smallest = CGSize(width: 1180, height: 760)
  static let usual = CGSize(width: 1440, height: 900)
  private static let barHeight: CGFloat = 54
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
      bar(room, now: now)
      HStack(alignment: .top, spacing: 0) {
        ScrollView { WaitingColumn(room: room, now: now, store: store).padding(22) }
          .scrollBounceBehavior(.basedOnSize).scrollIndicators(.never).frame(width: Self.column + 22)
        if room.readAt != nil {
          if room.teams.isEmpty { noTeams(room) } else { ChartView(room: room, now: now, store: store) }
        } else {
          Color.clear
        }
      }
    }
  }

  private func bar(_ room: ControlRoom, now: Date) -> some View {
    HStack(spacing: 10) {
      Image(nsImage: HuddleMark.image(size: 24)).accessibilityHidden(true)
      Text("ห้องควบคุม").font(.system(size: 15, weight: .bold))
      Spacer()
      Circle().fill(room.trouble == nil ? Night.text : Night.trouble).frame(width: 8, height: 8).accessibilityHidden(true)
      Text(room.host).fontWeight(.semibold)
      Text(freshness(room, now: now)).foregroundStyle(room.trouble == nil ? Night.quiet : Night.trouble).monospacedDigit()
    }
    // The buttons of the window lie on the left.
    .padding(.leading, 84).padding(.trailing, 20).frame(height: Self.barHeight)
    .background(Night.bar).overlay(alignment: .bottom) { Night.line.frame(height: 1) }
  }

  private func freshness(_ room: ControlRoom, now: Date) -> String {
    guard let readAt = room.readAt else { return room.trouble == nil ? "กำลังอ่าน…" : "ต่อไม่ได้" }
    if room.trouble != nil { return "ข้อมูลเมื่อ \(clock(readAt))" }
    let seconds = Int(now.timeIntervalSince(readAt))
    return seconds < 15 ? "อัปเดตเมื่อครู่" : "อัปเดต \(seconds) วินาทีก่อน"
  }

  private func noTeams(_ room: ControlRoom) -> some View {
    VStack(spacing: 6) {
      Text("ยังไม่มีทีม").font(.system(size: 17, weight: .semibold))
      Text("โฟลเดอร์ที่มีไฟล์สมาชิกใน .claude/agents จะขึ้นที่นี่เอง").foregroundStyle(Night.quiet)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
    /// When something was last written about it, if that is known.
    var movedAt: Date? { team.movedAt[session.id] }
  }
  /// Whoever has waited longest comes first.
  let waiting: [Entry]
  /// A turn can end with a question in plain text, and Claude reports that as resting.
  let ended: [Entry]
  let headline: String

  init(_ room: ControlRoom) {
    let entries = ([room.center] + room.teams).flatMap { team in team.sessions.map { Entry(session: $0, team: team) } }
    func moved(_ entry: Entry) -> Date { entry.movedAt ?? .distantPast }
    waiting = entries.filter { $0.session.state.needsOwner }.sorted { moved($0) < moved($1) }
    ended = entries.filter { entry in
      guard entry.session.state == .idle, let at = entry.movedAt, let readAt = room.readAt else { return false }
      return readAt.timeIntervalSince(at) < 3600
    }.sorted { moved($0) > moved($1) }
    headline =
      if let readAt = room.readAt, room.trouble != nil {
        "ตอน \(clock(readAt)) " + (waiting.isEmpty ? "ไม่มีเรื่องรออยู่" : "มี \(waiting.count) เรื่องรออยู่")
      } else if waiting.isEmpty {
        // Not "nothing waits" while somebody may have asked in plain text a moment ago.
        ended.isEmpty ? "ไม่มีอะไรรอคุณ" : "ไม่มีคำขอค้างอยู่"
      } else {
        "\(waiting.count) เรื่องรอคุณ"
      }
  }
}

private struct WaitingColumn: View {
  let room: ControlRoom
  let now: Date
  let store: HuddleStore

  var body: some View {
    let news = RoomNews(room)
    VStack(alignment: .leading, spacing: 14) {
      if room.trouble != nil { Unsure(room: room, now: now) }
      if room.readAt != nil {
        Text(news.headline).font(.system(size: room.trouble == nil ? 27 : 19, weight: .bold))
          .foregroundStyle(news.waiting.isEmpty || room.trouble != nil ? Night.text : Night.alertText).accessibilityAddTraits(.isHeader)
        ForEach(news.waiting, id: \.session.id) {
          WaitingCard(session: $0.session, team: $0.team, since: $0.movedAt, room: room, now: now, store: store)
        }
        if !news.ended.isEmpty { endedTurns(news.ended) }
      } else if room.trouble == nil {
        Text("กำลังอ่านจาก \(room.host)…").font(.system(size: 17, weight: .semibold)).foregroundStyle(Night.quiet)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func endedTurns(_ ended: [RoomNews.Entry]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("จบรอบแล้ว").fontWeight(.semibold)
      Text("อาจมีคำถามทิ้งไว้ในข้อความ").font(.system(size: 12.5)).foregroundStyle(Night.quiet)
      ForEach(ended, id: \.session.id) { entry in
        HStack(spacing: 10) {
          PersonMark(name: entry.team.sign, picture: entry.team.headPicture, look: .idle, isPast: room.trouble != nil, size: 28)
          VStack(alignment: .leading, spacing: 0) {
            Text(entry.session.title.showingHiddenInProse).lineLimit(1)
            Text("\(entry.team.who(entry.session)) · \(span(from: entry.movedAt ?? now, to: now))ก่อน").font(.system(size: 12.5))
              .foregroundStyle(Night.quiet).lineLimit(1)
          }
          Spacer(minLength: 0)
          if entry.session.canOpen, room.trouble == nil {
            Button("เปิด") { store.open(entry.session) }.buttonStyle(PressStyle(look: .outline)).font(.system(size: 13, weight: .medium))
              .accessibilityLabel("เปิด \(entry.session.title)")
          }
        }
      }
    }
    .padding(16).background(Night.card, in: .rect(cornerRadius: 18))
  }
}

/// It must not look like "nothing waits" when nobody knows.
private struct Unsure: View {
  let room: ControlRoom
  let now: Date

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text("ไม่รู้ว่าตอนนี้มีอะไรรอคุณไหม").fontWeight(.semibold)
      Text(reason).fixedSize(horizontal: false, vertical: true)
    }
    .foregroundStyle(Color(nsColor: NSColor(hex: 0xFFE1A1)))
    .padding(.vertical, 13).padding(.horizontal, 16).frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(nsColor: NSColor(hex: 0x2B2210)), in: .rect(cornerRadius: 14))
    .overlay { RoundedRectangle(cornerRadius: 14).stroke(Color(nsColor: NSColor(hex: 0x8A6A22))) }
    .accessibilityElement(children: .combine)
  }

  private var reason: String {
    let what = room.trouble == .unreadable ? "\(room.host) ตอบ แต่อ่านข้อมูลทีมไม่ได้" : "ต่อ \(room.host) ไม่ได้"
    guard let readAt = room.readAt else { return "\(what) และยังไม่เคยอ่านได้ กำลังลองใหม่" }
    return "\(what) เห็นครั้งสุดท้าย \(clock(readAt)) ซึ่งผ่านมา \(span(from: readAt, to: now)) กำลังลองใหม่"
  }
}

private struct WaitingCard: View {
  let session: Session
  let team: ControlRoom.Team
  let since: Date?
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
            if !isPast, let since {
              Text("รอมา \(span(from: since, to: now))").font(.system(size: 12.5)).foregroundStyle(Night.quiet)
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
    .padding(16).background(Night.card, in: .rect(cornerRadius: 18))
    .overlay { RoundedRectangle(cornerRadius: 18).stroke(isPast ? Night.line : Color(nsColor: NSColor(hex: 0xD80029))) }
  }

  private var kind: String {
    if case .waiting(let what) = session.state, what.contains("permission") { "รออนุญาต" } else { "รอคุณ" }
  }
}

extension ControlRoom.Team {
  var headLabel: String { (headName ?? "หัวหน้า").showingHiddenInProse }
  var label: String { name.showingHiddenInProse }
  /// What the constellation of its head is drawn from.
  var sign: String { id + " " + (headName ?? "") }
  /// Whose session that is. One in a folder below the team is not the head's.
  func who(_ session: Session) -> String {
    if session.projectRoot == head?.projectRoot { return id == "." ? headName ?? label : "\(headLabel) · \(label)" }
    return "\((session.projectRoot as NSString).lastPathComponent.showingHiddenInProse) · \(label)"
  }
}

// MARK: Who does what

private struct ChartView: View {
  let room: ControlRoom
  let now: Date
  let store: HuddleStore

  private var isPast: Bool { room.trouble != nil }
  /// Nothing goes on in what is past, so no age in it grows.
  private var shownAt: Date { isPast ? room.readAt ?? now : now }

  var body: some View {
    VStack(spacing: 0) {
      GeometryReader { geometry in
        let chart = StarChart(room.teams.map { $0.members.map(\.look.weight) }, in: geometry.size)
        ZStack {
          Canvas { context, _ in draw(chart, in: context) }.accessibilityHidden(true)
          ForEach(chart.teams, id: \.index) { place in
            let team = room.teams[place.index]
            ForEach(place.members, id: \.member) { star in
              let member = team.members[star.member]
              person(
                member.name, seed: member.id, picture: member.picture, color: member.color, look: member.look, words: member.words(at: shownAt),
                size: chart.memberSize, at: star.at
              )
              .help((isPast ? "ตอน \(clock(shownAt)): " : "") + member.help(at: shownAt))
            }
            head(team, size: chart.headSize, at: place.head)
            teamLabel(team, drawn: place.members.map(\.member))
              .position(x: place.head.x, y: place.head.y + chart.headSize / 2 + StarChart.gap + StarChart.label.height + StarChart.teamLabel.height / 2)
          }
          head(room.center, size: chart.centerSize, at: chart.center)
        }
        .accessibilityElement(children: .contain)
      }
      others
    }
  }

  private func draw(_ chart: StarChart, in context: GraphicsContext) {
    func link(_ from: CGPoint, _ to: CGPoint, lit: Bool) {
      var line = Path()
      line.move(to: from)
      line.addLine(to: to)
      let color = isPast ? Color.white.opacity(0.12) : lit ? Color(nsColor: NSColor(hex: 0xBEE1FF)).opacity(0.65) : .white.opacity(0.17)
      context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: lit && !isPast ? 2 : 1.3, dash: isPast ? [4, 6] : []))
    }
    for place in chart.teams {
      let team = room.teams[place.index]
      link(chart.center, place.head, lit: PersonLook(head: team.head).isBright)
      for star in place.members { link(place.head, star.at, lit: team.members[star.member].look.isBright) }
    }
  }

  @ViewBuilder private func head(_ team: ControlRoom.Team, size: CGFloat, at point: CGPoint) -> some View {
    let look = PersonLook(head: team.head)
    let name = team.id == "." ? team.headName?.showingHiddenInProse ?? team.label : team.headLabel
    let view = person(name, seed: team.sign, picture: team.headPicture, look: look, words: look.word, size: size, at: point)
    if let session = team.head, session.canOpen, !isPast {
      view.onTapGesture { store.open(session) }.help("\(session.title.showingHiddenInProse)\nคลิกเพื่อเปิดใน Claude")
        .accessibilityAddTraits(.isButton).accessibilityAction { store.open(session) }
    } else {
      view.help(team.head?.title.showingHiddenInProse ?? "ไม่มีห้องเปิดอยู่ในโฟลเดอร์ \(team.label)")
    }
  }

  private func person(
    _ name: String, seed: String, picture: URL?, color: String? = nil, look: PersonLook, words: String, size: CGFloat, at point: CGPoint
  ) -> some View {
    VStack(spacing: StarChart.gap) {
      PersonMark(name: seed, picture: picture, color: color, look: look, isPast: isPast, size: size)
      VStack(spacing: 0) {
        Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(look.isDim || isPast ? Night.quiet : Night.text)
        Text(isPast ? "ตอนนั้น\(words)" : words).font(.system(size: 12.5, weight: look == .waiting || look == .broken ? .bold : .regular))
          .foregroundStyle(isPast ? Night.quiet : look == .waiting ? Night.alertText : look == .broken ? Night.trouble : Night.quiet)
      }
      .lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 5)
      .background(Night.bar.opacity(0.86), in: .rect(cornerRadius: 6))
      .frame(width: StarChart.label.width, height: StarChart.label.height, alignment: .top)
    }
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore).accessibilityLabel("\(name) \(isPast ? "ตอนนั้น" : "")\(words)")
    .position(x: point.x, y: point.y + (StarChart.gap + StarChart.label.height) / 2)
  }

  private func teamLabel(_ team: ControlRoom.Team, drawn: [Int]) -> some View {
    VStack(spacing: 0) {
      Text(team.label).font(.system(size: 15, weight: .bold))
      if let rest = notDrawn(team, drawn) { Text(rest).font(.system(size: 12.5)).foregroundStyle(Night.quiet) }
    }
    .lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 8)
    .background(Night.bar.opacity(0.86), in: .rect(cornerRadius: 7))
    .frame(width: StarChart.teamLabel.width, height: StarChart.teamLabel.height, alignment: .top)
  }

  /// Whoever has no place on the chart is counted, so that nobody is missing without a word.
  private func notDrawn(_ team: ControlRoom.Team, _ drawn: [Int]) -> String? {
    let looks = team.members.indices.filter { !drawn.contains($0) }.map { team.members[$0].look }
    let parts = counts(looks) + (team.helpers > 0 ? ["ผู้ช่วย \(team.helpers)"] : [])
    return parts.isEmpty ? nil : "+ " + parts.joined(separator: " · ")
  }

  private func counts(_ looks: [PersonLook]) -> [String] {
    [PersonLook.waiting, .broken, .working, .quiet, .unknown, .done, .idle].compactMap { look in
      let count = looks.count { $0 == look }
      return count == 0 ? nil : "\(look.word) \(count)"
    }
  }

  /// The teams that the chart has no room for.
  @ViewBuilder private var others: some View {
    let chart = StarChart(room.teams.map { $0.members.map(\.look.weight) }, in: ControlRoomView.usual)
    if !chart.others.isEmpty {
      ScrollView(.horizontal) {
        HStack(spacing: 10) {
          ForEach(chart.others, id: \.self) { index in
            let team = room.teams[index]
            let head = PersonLook(head: team.head)
            HStack(spacing: 8) {
              PersonMark(name: team.sign, picture: team.headPicture, look: head, isPast: isPast, size: 26)
              Text(team.label).fontWeight(.semibold)
              Text(((isPast ? ["ตอนนั้น\(head.word)"] : [head.word]) + counts(team.members.map(\.look))).joined(separator: " · "))
                .font(.system(size: 12.5)).foregroundStyle(Night.quiet)
            }
            .padding(.vertical, 7).padding(.horizontal, 11).background(Night.card, in: .capsule)
          }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
      }
      .scrollIndicators(.never)
    }
  }
}
