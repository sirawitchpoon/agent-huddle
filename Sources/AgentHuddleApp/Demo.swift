import AppKit
import HuddleBroker
import HuddleCore
import SwiftUI

/// Made-up sessions for `--demo` and `--render`. Answers change the sample, nothing reaches Claude.
actor DemoBroker: HuddleBroker {
  private var snapshot: Snapshot
  private var pictures: [PictureOwner: Picture] = [:]
  private var continuation: AsyncStream<Snapshot>.Continuation?

  init(_ snapshot: Snapshot) {
    self.snapshot = snapshot
    for session in snapshot.sessions { if let owner = session.pictureOwner { pictures[owner] = session.avatar.picture } }
  }

  nonisolated func snapshots() -> AsyncStream<Snapshot> {
    AsyncStream { continuation in Task { await self.attach(continuation) } }
  }

  private func attach(_ continuation: AsyncStream<Snapshot>.Continuation) {
    self.continuation = continuation
    continuation.yield(snapshot)
  }

  func answer(_ id: RequestID, _ decision: Decision, seenDigest: String) -> AnswerResult {
    finish(id)
    return .sent
  }

  func dismiss(_ id: RequestID) { finish(id) }

  func setAvatar(_ picture: Picture?, for owner: PictureOwner) {
    pictures[owner] = picture
    snapshot.defaultPicture = pictures[.everyProject]
    for index in snapshot.sessions.indices {
      let session = snapshot.sessions[index]
      let own = [PictureOwner.session(session.id), .project(session.projectRoot)].first { pictures[$0] != nil }
      snapshot.sessions[index].pictureOwner = own
      snapshot.sessions[index].avatar = pictures[own ?? .everyProject].map { .picture($0) }
        ?? .initials(Demo.initials(URL(filePath: session.projectRoot).lastPathComponent))
    }
    publish()
  }

  /// Only in the sample: the folder may be the owner's own.
  func addToLibrary(_ image: URL) -> URL {
    if !snapshot.library.contains(where: { $0.url == image }) {
      snapshot.library.append(LibraryPicture(name: image.deletingPathExtension().lastPathComponent, url: image))
      publish()
    }
    return image
  }

  func removeFromLibrary(_ picture: URL) {
    snapshot.library.removeAll { $0.url == picture }
    publish()
  }

  func setLook(_ look: AppLook) {
    snapshot.look = look
    publish()
  }

  func setHost(_ name: String, on: Bool) {
    guard let index = snapshot.hosts.firstIndex(where: { $0.name == name }) else { return }
    snapshot.hosts[index] = RemoteHost(name: name, isOn: on, contact: on ? .ok : .never)
    if !on { snapshot.sessions.removeAll { $0.host == name } }
    publish()
  }

  func setRoomOpen(_ open: Bool) {}

  private func finish(_ id: RequestID) {
    guard let request = snapshot.requests.first(where: { $0.id == id }) else { return }
    snapshot.requests.removeAll { $0.id == id }
    if let index = snapshot.sessions.firstIndex(where: { $0.id == request.session }) {
      snapshot.sessions[index].state = .working
    }
    publish()
  }

  private func publish() {
    snapshot.revision += 1
    continuation?.yield(snapshot)
  }
}

@MainActor enum Demo {
  static let snapshot: Snapshot = {
    let library = PictureLibrary.pictures(in: Paths().library)
    let cutOuts = library.filter { PictureCache.artwork(at: $0.url)?.isCutOut == true }
    var sessions: [Session] = []
    var requests: [PendingRequest] = []
    func add(
      _ id: String, _ title: String, folder: String, state: SessionState, now: String? = nil, done: Int = 0,
      steps: [String] = [], command: String? = nil, background: Bool = false, picture: String? = nil,
      cutOut: (number: Int, preset: Int)? = nil, host: String? = nil
    ) {
      let tile = cutOut.flatMap { number, preset in
        cutOuts.isEmpty ? nil : Picture(url: cutOuts[number % cutOuts.count].url, tile: TilePalette.presets[preset].color)
      }
      let shown = tile ?? picture.map { Picture(url: URL(filePath: "/Library/User Pictures/\($0).heic")) }
      sessions.append(Session(
        id: SessionID(raw: id), kind: background ? .background(jobID: id) : .desktop(localID: "local_\(id)"),
        title: title, cwd: "/demo/\(folder)", projectRoot: "/demo/\(folder)", state: state, nowDoing: now,
        lastCommand: command,
        steps: StepList(steps: steps.enumerated().map { index, text in
          Step(text: text, status: index < done ? .completed : index == done ? .inProgress : .pending)
        }),
        avatar: shown.map { .picture($0) } ?? .initials(initials(folder)),
        pictureOwner: shown == nil ? nil : tile == nil ? .project("/demo/\(folder)") : .session(SessionID(raw: id)), host: host))
    }
    func ask(_ session: String, tool: String, text: String, summary: String? = nil, body: PendingRequest.Body, age: Double) {
      requests.append(PendingRequest(
        id: RequestID(raw: UUID()), session: SessionID(raw: session), agentType: nil, toolName: tool, fullText: text,
        summary: summary, body: body, digest: session, receivedAt: Date(timeIntervalSinceNow: -age),
        matchedToolUseID: nil, phase: .open, cwd: "/demo/shop-web/.claude/worktrees/new-storefront",
        warning: tool == "Bash" ? "คำสั่งนี้ deploy ขึ้นเว็บจริง ยืนยันก่อนรัน" : nil))
    }
    add("s1", "หน้าร้านใหม่", folder: "shop-web", state: .needsAnswer(1), now: "ขอ merge เข้า main", done: 6,
      steps: ["อ่านหน้าร้านเดิม", "วางโครงหน้าใหม่", "ย้ายตะกร้าสินค้า", "เพิ่ม test ตะกร้า", "ตรวจบนมือถือ", "เปิด PR", "Merge"],
      picture: "Animals/Owl", cutOut: (0, 0))
    add("s2", "บอทเตือนรดน้ำต้นไม้", folder: "plant-bot", state: .needsAnswer(1), now: "เก็บประวัติการรดน้ำไว้ที่ไหน?", done: 2,
      steps: ["ร่างข้อความเตือน", "ทำรายการต้นไม้", "เก็บประวัติการรดน้ำ", "ตั้งเวลาเตือน", "ทดสอบส่งข้อความ"],
      cutOut: (1, 2))
    add("s3", "เว็บนามบัตร", folder: "name-card", state: .working, now: "แก้จังหวะพลิกการ์ด", done: 4,
      steps: ["อ่านโค้ดหน้าการ์ด", "แยกด้านหน้า/หลัง", "พลิกด้วยเมาส์", "พลิกด้วยคีย์บอร์ด", "ปรับจังหวะการพลิก", "ถ่ายภาพทุกขนาดจอ", "สรุปให้เลือก"],
      command: "node tools/shots.mjs --width 390", picture: "Animals/Penguin")
    add("s4", "รวมใบเสร็จธันวาคม", folder: "receipts", state: .working, now: "อ่านใบเสร็จใบที่ 31 จาก 84", done: 1,
      steps: ["รวบรวมไฟล์", "อ่านยอดแต่ละใบ", "จัดหมวด", "ทำตารางสรุป", "ตรวจยอดรวม"],
      command: "python3 read.py --month 12", background: true)
    // With cut-outs this is the project of s1 with the same picture, told apart by the colour alone.
    add("s5", "test ระบบแต้ม", folder: cutOuts.isEmpty ? "points" : "shop-web", state: .working, now: "เขียน test แต้มหมดอายุ", done: 3,
      steps: ["หาเคสที่ยังไม่มี test", "แต้มติดลบ", "แลกซ้ำ", "แต้มหมดอายุ", "รันทั้งชุด", "เปิด PR"],
      command: "npx vitest run points", background: true, picture: "Animals/Parrot", cutOut: (0, 4))
    // The project of s1 once more, on another computer.
    add("s6", "ย้ายฐานข้อมูลร้านขึ้นเครื่องใหม่", folder: "shop-web", state: .waiting("permission prompt"), now: "ตรวจข้อมูลที่ย้ายมา", done: 2,
      steps: ["สำรองข้อมูล", "ย้ายตาราง", "ตรวจข้อมูลที่ย้ายมา", "สลับไปใช้ตัวใหม่"],
      command: "pg_restore --list shop.dump", picture: "Animals/Owl", host: "studio")
    for (index, folder) in ["trip", "photos", "clips", "notes", "mail", "budget", "recipes", "garden"].enumerated() {
      add("r\(index)", "งาน \(folder)", folder: folder, state: .idle, picture: index == 0 ? "Animals/Zebra" : nil,
        cutOut: index == 1 ? (2, 5) : nil)
    }
    ask("s1", tool: "Bash",
      text: "gh pr merge 42 --squash --delete-branch --repo example/shop-web --subject \"feat(shop): new storefront\"",
      summary: "Merge PR 42 เข้า main แล้วลบ branch", body: .tool, age: 40)
    ask("s2", tool: "AskUserQuestion", text: "", body: .question([
      Question(text: "เก็บประวัติการรดน้ำไว้ที่ไหน?", header: "ที่เก็บ", options: [
        .init(label: "SQLite ในเครื่อง", detail: "ไฟล์เดียว ไม่มีค่าใช้จ่าย"),
        .init(label: "Postgres", detail: "รองรับหลายเซิร์ฟเวอร์"),
        .init(label: "ไม่เก็บ", detail: "ดูย้อนหลังไม่ได้"),
      ], multiSelect: false)
    ]), age: 20)
    let usage = PlanUsage(at: Date(), limits: [
      .init(kind: "five_hour", percent: 34, resetsAt: Date(timeIntervalSinceNow: 7300)),
      .init(kind: "seven_day", percent: 73, resetsAt: Date(timeIntervalSinceNow: 190_000)),
    ])
    let hosts = [
      RemoteHost(name: "studio", isOn: true, contact: .ok), RemoteHost(name: "build-box", isOn: false),
      RemoteHost(name: "attic", isOn: true, contact: .unreachable(since: Date())),
    ]
    return Snapshot(
      revision: 1, sessions: sessions, requests: requests, library: library, usage: usage, hosts: hosts, controlRoom: room())
  }()

  /// Made-up teams on a made-up computer.
  static func room(teams: Int = 2, calm: Bool = false, trouble: ControlRoom.Trouble? = nil, readAt: Date? = nil) -> ControlRoom {
    let readAt = readAt ?? Date(timeIntervalSinceNow: trouble == nil ? -4 : -14 * 60)
    func ago(_ minutes: Double) -> Date { readAt.addingTimeInterval(-minutes * 60) }
    func session(
      _ folder: String, _ title: String, _ state: SessionState, now: String? = nil, done: Int = 0, of steps: Int = 0, command: String? = nil
    ) -> Session {
      Session(
        id: SessionID(raw: "room-\(folder)"), kind: .desktop(localID: "local_\(folder)"), title: title, cwd: "/demo/\(folder)",
        projectRoot: "/demo/\(folder)", state: state, nowDoing: calm ? nil : now, lastCommand: command,
        steps: StepList(steps: (0..<steps).map { Step(text: "\($0)", status: $0 < done ? .completed : .pending) }), avatar: .initials("?"),
        open: .deepLink(URL(string: "claude://claude.ai/epitaxy/local_\(folder)")!), host: "harbor-mini")
    }
    func member(
      _ id: String, _ role: String, _ state: MemberState = .idle, _ task: String? = nil, work: [ControlRoom.Work] = []
    ) -> ControlRoom.Member {
      ControlRoom.Member(id: id, role: role, state: calm ? .idle : state, task: calm ? nil : task, work: calm ? [] : work)
    }
    /// `from` and `to` are the minutes since it began and since it last moved.
    func work(
      _ type: String, _ task: String, _ state: MemberState? = nil, from: Double, to: Double, by session: String = "compass",
      folder: String? = nil, isPassedOn: Bool = false, phase: String? = nil, action: String? = nil, result: WorkResult? = nil
    ) -> ControlRoom.Work {
      ControlRoom.Work(
        id: "\(type)-\(from)", type: type, task: task, state: state ?? .done(at: ago(to)), session: SessionID(raw: "room-\(session)"),
        folder: folder, isPassedOn: isPassedOn, phase: phase, startedAt: ago(from), movedAt: ago(to), action: action, result: result)
    }
    func team(_ id: String, _ name: String, _ head: String, _ session: Session?, moved: Double, _ members: [ControlRoom.Member],
      helpers: [ControlRoom.Work] = [], lost: [ControlRoom.BrokenWork] = [], more: [Session] = [])
      -> ControlRoom.Team
    {
      ControlRoom.Team(
        id: id, name: name, headName: head, head: session, sessions: [session].compactMap(\.self) + (calm ? [] : more),
        movedAt: session.map { [$0.id: ago(moved)] } ?? [:], waits: session.map { [$0.id: ControlRoom.Wait(since: ago(moved))] } ?? [:],
        members: members, helpers: calm ? [] : helpers,
        broken: members.compactMap { member in member.endedAt.flatMap { member.look == .broken ? .init(id: member.id, member: member, at: $0) : nil } } + lost)
    }
    var all = [
      team("compass", "ทีมเข็มทิศ", "Mira",
        session(
          "compass", "ส่งโค้ดหน้าเลือกท่าเรือขึ้น GitHub", calm ? .idle : .waiting("permission prompt"), now: "ส่งโค้ดขึ้น GitHub", done: 4, of: 6,
          command: "git push -u origin feature/harbor-picker"),
        moved: calm ? 300 : 3, [
          member(
            "tovan", "เขียนโค้ดหน้าเว็บและมือถือของแผนที่น้ำขึ้นน้ำลง รับงานที่มีแบบชัดแล้ว ลงมือทำทีละขั้น เขียน test ทุกครั้ง และรายงานว่าแก้ไฟล์ไหน ไม่ตัดสินเรื่องหน้าตาเอง ให้ถามคนออกแบบก่อน",
            .working, "แก้กราฟน้ำขึ้นน้ำลงบนมือถือ", work: [
              work("tovan", "แก้กราฟน้ำขึ้นน้ำลงบนมือถือ", .working, from: 21, to: 1.4, action: "Edit chart.tsx"),
              work(
                "tovan", "เพิ่มหน้าเลือกท่าเรือ", from: 71, to: 34,
                result: .text("เพิ่มหน้าเลือกท่าเรือแล้ว มี **24 ท่า** ค้นด้วยชื่อหรือแตะบนแผนที่ก็ได้ test ผ่านครบ 18 ข้อ")),
              work("tovan", "ย้ายสีทั้งหมดไปไว้ที่เดียว", from: 1500, to: 1460),
              work("tovan", "ลองวาดคลื่นด้วย WebGL", .broken(at: ago(2900)), from: 2960, to: 2900),
            ]),
          member("suri", "ออกแบบหน้าจอ", .done(at: ago(8)), "ภาพตัวอย่าง 3 แบบ", work: [
            work("suri", "ภาพตัวอย่าง 3 แบบ", from: 47, to: 8, result: .text(sketches))
          ]),
          member("bram", "ตรวจโค้ด", .quiet(since: ago(14)), "ตรวจงานหน้าเลือกท่าเรือ", work: [
            work(
              "bram", "ตรวจงานหน้าเลือกท่าเรือ", .quiet(since: ago(14)), from: 26, to: 14, isPassedOn: true, phase: "ตรวจรอบแรก",
              action: "รัน test ทั้งหมด")
          ]),
          member("noor", "ตรวจความปลอดภัย", work: [
            work("noor", "ตรวจการล็อกอินของหน้าใหม่", from: 2930, to: 2885, by: "old", folder: "tide-map", phase: "สรุป", result: .fields([
              .init(name: "summary", value: .text("ไม่เจอช่องโหว่ในหน้าล็อกอิน แต่ควรจำกัดจำนวนครั้งที่ลองรหัสผ่านผิด")),
              .init(name: "is_safe", value: .flag(true)), .init(name: "open_questions", value: .count(3)), .init(name: "score", value: .number(8.5)),
            ]))
          ]),
          member("elio", "เชื่อมต่อระบบ", .broken(at: ago(30)), "ดึงตารางน้ำจากสถานีวัด", work: [
            work("elio", "ดึงตารางน้ำจากสถานีวัด", .broken(at: ago(30)), from: 52, to: 30, by: "old")
          ]),
          member("kesi", "ลองใช้แอปจริง"), member("ode", "ที่ปรึกษา"), member("halden", "ครูฝึกทีม"),
        ]),
      team("signal", "ทีมสัญญาณ", "Ansel", session("signal", "รวมคำตอบสัมภาษณ์", calm ? .idle : .working, now: "จัดกลุ่มคำตอบ", done: 2, of: 5), moved: calm ? 200 : 1, [
        member("veda", "ฟังผู้ใช้", .working, "สรุปสัมภาษณ์ชาวประมง 5 คน"), member("rook", "ตรวจข้อเท็จจริง"), member("pia", "ทำสไลด์"),
        member("corin", "หาข้อมูลตลาด", .done(at: ago(11)), "เทียบแอปคล้ายกัน 7 ตัว"), member("wren", "ค้านข้อเสนอ"), member("lio", "ตามงานค้าง"),
      ], helpers: [
        .init(id: "h1", type: "general-purpose", task: "นับจำนวนเรือในภาพ 40 ใบ", state: .working, session: SessionID(raw: "room-signal"),
          startedAt: ago(6), movedAt: ago(0.5), action: "Read pier-17.png"),
        .init(id: "h2", type: "workflow-subagent", task: "ตรวจคำแปลรอบสอง", state: .quiet(since: ago(12)), session: SessionID(raw: "room-signal"),
          phase: "ตรวจ", startedAt: ago(31), movedAt: ago(12)),
      ], more: [session("signal/slides", "จัดหน้าสไลด์", .working)]),
      team("quay", "ทีมท่าเรือ", "Orin", session("quay", "จัดตารางเรือเข้า", .working), moved: 1,
        ["aldo", "bela", "cato", "dara", "esme", "finn", "gita"].map { member($0, "", $0 == "bela" ? .working : .idle) }),
      team("beacon", "ทีมประภาคาร", "Saba", nil, moved: 0, ["hugo", "ines", "joss", "kaya", "lumi"].map { member($0, "") }),
      team("wave", "ทีมคลื่น", "Teo", session("wave", "วัดคลื่น", .working), moved: 1,
        ["moss", "nilo", "opal", "perl", "quin", "rhea", "sol", "tarn", "ula"].map { member($0, "", $0 == "opal" || $0 == "sol" ? .working : .idle) }),
      team("wind", "ทีมลม", "Yara", session("wind", "เลือกทิศใบเรือ", calm ? .idle : .waiting("input needed")), moved: calm ? 500 : 9, ["vito", "wynn", "xara", "yule"].map { member($0, "") }),
      team("fleet", "ทีมกองเรือ", "Nerys", session("fleet", "นับเรือทั้งอ่าว", .working, now: "แบ่งอ่าวเป็น 18 ช่อง"), moved: 1,
        ["anik", "beru", "cael", "doro", "elva", "fenn", "goro", "hale", "isko", "jory", "kell", "lund", "mako", "nera", "osk", "pell", "ruen", "sabi"]
          .map { $0 < "g" ? member($0, "", .working, "นับเรือในช่องของ \($0)") : member($0, "") },
        lost: [
          .init(id: "l1", member: .init(id: "workflow-subagent", state: .broken(at: ago(40)), task: "อ่านป้ายชื่อเรือ"), isHelper: true, at: ago(40))
        ]),
    ]
    all = Array(all.prefix(teams))
    let center = team(".", "งานทั้งหมด", "Haven", session("base", "ดูภาพรวมทุกทีม", .idle), moved: calm ? 400 : 6, [])
    return ControlRoom(host: "harbor-mini", readAt: readAt, trouble: trouble, center: center, teams: all)
  }

  /// As many people as stand around a head, with roles as long as Claude's own descriptions, and more that waits than has room.
  static func fullRoom() -> ControlRoom {
    let readAt = Date(timeIntervalSinceNow: -4)
    let roles = [
      "เขียนโค้ดหน้าเว็บและมือถือ รับงานที่มีแบบชัดแล้ว", "ตรวจโค้ดก่อนส่งทุกครั้ง ใช้เมื่อมีโค้ดใหม่", "Use this one to look things up in the charts of the harbor", "ที่ปรึกษา",
    ].map { $0 + String(repeating: " แล้วรายงานว่าทำอะไรไป", count: 11) }
    let tasks = ["แก้กราฟน้ำขึ้นน้ำลงบนมือถือให้ตรงกับตารางของสถานีวัด", "ตรวจหน้าเลือกท่าเรือ", "Compare the tables of all stations with last year"]
    let states: [MemberState] = [.working, .idle, .quiet(since: readAt.addingTimeInterval(-900)), .broken(at: readAt), .working, .done(at: readAt)]
    let members = ["anik", "beru", "cael", "doro", "elva", "fenn", "goro", "hale", "isko", "jory", "kell", "lund", "mako", "nera"].enumerated().map {
      ControlRoom.Member(id: $1, role: roles[$0 % 4], state: states[$0 % 6], task: states[$0 % 6] == .idle ? nil : tasks[$0 % 3])
    }
    let waits = (1...5).map { number in
      Session(
        id: SessionID(raw: "full-\(number)"), kind: .desktop(localID: "local_full"), title: "เลือกแบบที่ \(number) ของหน้าท่าเรือ", cwd: "/demo/fleet",
        projectRoot: "/demo/fleet", state: .waiting("input needed"), avatar: .initials("?"),
        open: .deepLink(URL(string: "claude://claude.ai/epitaxy/local_full")!), host: "harbor-mini")
    }
    let team = ControlRoom.Team(
      id: "fleet", name: "ทีมกองเรือ", headName: "Nerys", head: waits[0], sessions: waits,
      waits: Dictionary(uniqueKeysWithValues: waits.map { ($0.id, .init(since: readAt.addingTimeInterval(-300))) }), members: members)
    return ControlRoom(host: "harbor-mini", readAt: readAt, center: .init(id: ".", name: "งานทั้งหมด", headName: "Haven"), teams: [team])
  }

  private static let sketches = """
    ## ภาพตัวอย่าง 3 แบบ

    เลือก **แบบที่ 2** ให้ลองก่อน เพราะเห็นเวลาน้ำขึ้นโดยไม่ต้องเลื่อนจอ

    - แบบที่ 1: กราฟเต็มจอ ปุ่มอยู่ล่าง
    - แบบที่ 2: กราฟครึ่งจอ รายชื่อท่าเรืออยู่ข้างล่าง
    - แบบที่ 3: แผนที่ก่อน แตะท่าเรือแล้วค่อยเห็นกราฟ

    ### ไฟล์

    - ภาพอยู่ใน `design/harbor-picker`
    - ดูทั้งหมดได้ที่ [หน้ารวมภาพ](https://example.com/sketches)

    ถ้าชอบแบบไหน บอกได้เลย จะทำภาพของจอเล็กต่อ
    """

  /// A command too long for the block, to see the read-to-the-end rule.
  static let longCommand = (1...24).map { "echo step-\($0) && \\" }.joined(separator: "\n") + "\nrm -rf build"

  fileprivate nonisolated static func initials(_ folder: String) -> String {
    let words = folder.split(separator: "-")
    return (words.count > 1 ? "\(words[0].prefix(1))\(words[1].prefix(1))" : "\(folder.prefix(2))").uppercased()
  }
}

/// `--render <folder>` draws every state over a colourful backdrop, so a visual change can be checked without clicking.
/// Glass exists only on the real screen, so this shows its windows for a moment and takes a picture of them. They lie
/// behind every other window, on the last display, because the owner goes on working meanwhile. It can see no window but
/// its own.
@MainActor
enum Renderer {
  static func run(into folder: URL) {
    NSApplication.shared.setActivationPolicy(.accessory)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for dark in [false, true] {
      let suffix = dark ? "-dark" : ""
      shot("panel\(suffix)", dark, folder) { $0.mode = .panel }
      shot("strip\(suffix)", dark, folder) { $0.mode = .strip }
      shot("dock\(suffix)", dark, folder, pointer: 190) { $0.mode = .strip; $0.stripCollapsed = true }
      shot("dock-remote\(suffix)", dark, folder, pointer: 130) { $0.mode = .strip; $0.stripCollapsed = true }
      shot("question\(suffix)", dark, folder) { $0.mode = .panel; $0.route = .session(SessionID(raw: "s2")) }
      shot("detail\(suffix)", dark, folder) { $0.mode = .panel; $0.route = .session(SessionID(raw: "s3")) }
      shot("detail-remote\(suffix)", dark, folder) { $0.mode = .panel; $0.route = .session(SessionID(raw: "s6")) }
      shot("settings\(suffix)", dark, folder) { $0.mode = .panel; $0.route = .look }
      // The hardest wallpapers to read on: a white window in dark mode, a black one in light mode.
      shot("panel-worst\(suffix)", dark, folder, plain: dark ? .white : .black) { $0.mode = .panel }
      shot("strip-worst\(suffix)", dark, folder, plain: dark ? .white : .black) { $0.mode = .strip }
    }
    roomShot("room", Demo.room(), folder)
    roomShot("room-off", Demo.room(trouble: .unreachable), folder)
    roomShot("room-calm", Demo.room(calm: true), folder)
    roomShot("room-crowd", Demo.room(teams: 6), folder)
    roomShot("room-small", Demo.room(teams: 4), folder, size: ControlRoomView.smallest)
    roomShot("room-crowd-off", Demo.room(teams: 6, trouble: .unreadable), folder)
    roomShot(
      "room-settings", ControlRoom(host: "", readAt: nil, trouble: .settings, center: .init(id: ".", name: ""), teams: []), folder)
    roomShot(
      "room-file", ControlRoom(host: "", readAt: nil, trouble: .file, center: .init(id: ".", name: ""), teams: []), folder)
    let shown = [("", "tovan"), ("-done", "suri"), ("-quiet", "bram"), ("-fields", "noor"), ("-broken", "elio"), ("-none", "kesi")]
    for (kind, person) in shown { roomShot("team\(kind)", Demo.room(), folder) { $0.show("compass", .member(person)) } }
    roomShot("team-head", Demo.room(), folder) { $0.show("compass") }
    roomShot("team-off", Demo.room(trouble: .unreachable), folder) { $0.show("compass", .member("tovan")) }
    roomShot("team-off-head", Demo.room(trouble: .unreachable), folder) { $0.show("compass") }
    roomShot("team-small", Demo.room(), folder, size: ControlRoomView.smallest) { $0.show("compass", .member("tovan")) }
    roomShot("team-helper", Demo.room(), folder) { $0.show("signal", .helper("h2")) }
    roomShot("team-crowd", Demo.room(teams: 7), folder) { $0.show("fleet", .member("beru")) }
    roomShot("team-crowd-small", Demo.room(teams: 7), folder, size: ControlRoomView.smallest) { $0.show("fleet", .helper("l1")) }
    roomShot("team-full", Demo.fullRoom(), folder) { $0.show("fleet", .member("anik")) }
    roomShot("team-full-small", Demo.fullRoom(), folder, size: ControlRoomView.smallest) { $0.show("fleet", .member("mako")) }
    roomShot("team-empty", Demo.room(teams: 4), folder) { $0.show("beacon") }
    roomShot("team-centre", Demo.room(), folder) { $0.show(".") }
    roomShot("room-first", ControlRoom(host: "harbor-mini", readAt: nil, center: .init(id: ".", name: ""), teams: []), folder)
    roomShot(
      "room-never", ControlRoom(host: "harbor-mini", readAt: nil, trouble: .unreachable, center: .init(id: ".", name: ""), teams: []), folder)
    shot("only-active", false, folder) { $0.mode = .panel; $0.onlyActive = true }
    shot("picture", false, folder) { $0.mode = .panel; $0.route = .picture(SessionID(raw: "s3")) }
    if let tiled = Demo.snapshot.sessions.first(where: { $0.avatar.picture?.tile != nil }) {
      for dark in [false, true] {
        shot("picture-colour\(dark ? "-dark" : "")", dark, folder) { $0.mode = .panel; $0.route = .picture(tiled.id) }
      }
      shot("strip-picture", false, folder, pointer: 234) { $0.mode = .strip; $0.route = .picture(tiled.id) }
    }
    shot("long-command", false, folder) { store in
      store.mode = .panel
      var next = Demo.snapshot
      let old = next.requests[0]
      next.requests[0] = PendingRequest(
        id: old.id, session: old.session, agentType: "reviewer", toolName: old.toolName, fullText: Demo.longCommand,
        summary: old.summary, body: old.body, digest: old.digest, receivedAt: old.receivedAt, cwd: old.cwd)
      store.apply(next)
    }
  }

  private static func shot(
    _ name: String, _ dark: Bool, _ folder: URL, pointer: CGFloat? = nil, plain: Color? = nil,
    _ prepare: (HuddleStore) -> Void
  ) {
    let keys = ["mode", "onlyActive"]
    let saved = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
    defer { for (key, value) in saved { UserDefaults.standard.set(value, forKey: key) } }
    let store = HuddleStore(broker: DemoBroker(Demo.snapshot))
    store.onlyActive = false
    store.roomHeight = 1200
    store.displays = Display.connected()
    store.apply(Demo.snapshot)
    prepare(store)

    let look = NSAppearance(named: dark ? .darkAqua : .aqua)
    let backdrop = FloatingWindow()
    let window = FloatingWindow()
    var size = CGSize.zero
    let host = NSHostingView(rootView: RootView(store: store) { size = $0 })
    host.sizingOptions = []
    window.contentView = host
    let desktop = NSHostingView(rootView: Backdrop(dark: dark, plain: plain))
    desktop.sizingOptions = []
    backdrop.contentView = desktop
    for part in [backdrop, window] {
      part.appearance = look
      part.level = .behindEverything
      part.ignoresMouseEvents = true
    }
    let screen = NSScreen.screens.last!.frame
    window.setFrame(CGRect(x: screen.minX + 80, y: screen.minY + 40, width: 900, height: screen.height - 120), display: true)
    window.orderFrontRegardless()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
    let frame = CGRect(x: screen.minX + 80, y: screen.maxY - 100 - size.height, width: size.width, height: size.height)
    backdrop.setFrame(frame.insetBy(dx: -30, dy: -30), display: true)
    window.setFrame(frame, display: true)
    backdrop.orderFrontRegardless()
    window.orderFrontRegardless()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
    if let pointer {
      func readers(_ view: NSView) -> [PointerView] { view.subviews.flatMap(readers) + ((view as? PointerView).map { [$0] } ?? []) }
      readers(host).first?.pretendPointer(at: CGPoint(x: pointer, y: 20))
    }
    // Long enough for layout, pictures, springs, and the moment that keeps new buttons locked.
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.1))
    if let image = capture([window, backdrop], backdrop.frame, screenTop: NSScreen.screens[0].frame.maxY) {
      try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
        .write(to: folder.appending(path: "\(name).png"))
    }
    window.orderOut(nil)
    backdrop.orderOut(nil)
  }

  /// The control room is an ordinary window. Here it has no frame, so only its content shows.
  private static func roomShot(
    _ name: String, _ room: ControlRoom, _ folder: URL, size: CGSize = ControlRoomView.usual, _ prepare: (HuddleStore) -> Void = { _ in }
  ) {
    let store = HuddleStore(broker: DemoBroker(Demo.snapshot))
    var snapshot = Demo.snapshot
    snapshot.controlRoom = room
    store.apply(snapshot)
    prepare(store)
    let window = FloatingWindow()
    let host = NSHostingView(rootView: ControlRoomView(store: store))
    host.sizingOptions = []
    window.contentView = host
    window.appearance = NSAppearance(named: .darkAqua)
    window.level = .behindEverything
    window.ignoresMouseEvents = true
    let screen = NSScreen.screens.last!.frame
    guard let picture = CGContext(
      data: nil, width: Int(size.width) * 2, height: Int(size.height) * 2, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return }
    // Only what lies on the display can be seen, and that may be narrower than the window.
    for left in stride(from: 0, to: size.width, by: screen.width) {
      window.setFrame(CGRect(x: screen.minX - left, y: screen.maxY - size.height, width: size.width, height: size.height), display: true)
      window.orderFrontRegardless()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
      let part = CGRect(x: screen.minX, y: window.frame.minY, width: min(screen.width, size.width - left), height: size.height)
      if let image = capture([window], part, screenTop: NSScreen.screens[0].frame.maxY) {
        picture.draw(image, in: CGRect(x: left * 2, y: 0, width: part.width * 2, height: part.height * 2))
      }
    }
    if let image = picture.makeImage() {
      try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
        .write(to: folder.appending(path: "\(name).png"))
    }
    window.orderOut(nil)
  }

  private typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?

  /// ScreenCaptureKit would ask for the right to record the screen, even for a program's own windows.
  private static func capture(_ windows: [NSWindow], _ frame: CGRect, screenTop: CGFloat) -> CGImage? {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
    var ids = windows.map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
    guard let list = CFArrayCreate(nil, &ids, ids.count, nil) else { return nil }
    let area = CGRect(x: frame.minX, y: screenTop - frame.maxY, width: frame.width, height: frame.height)
    return unsafeBitCast(symbol, to: Capture.self)(area, list, 0)?.takeRetainedValue()
  }
}

/// Stands in for a desktop with a window on it: colour, and text of the other brightness.
private struct Backdrop: View {
  let dark: Bool
  let plain: Color?
  var body: some View {
    if let plain { plain } else { colourful }
  }

  private var colourful: some View {
    ZStack(alignment: .topLeading) {
      LinearGradient(
        colors: dark ? [.black, .indigo, .teal] : [.cyan, .white, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)
      VStack(alignment: .leading, spacing: 9) {
        ForEach(0..<60, id: \.self) { Text("let row\($0) = try await load(page: \($0)) // text behind the glass, line \($0)") }
      }
      .font(.system(size: 13, design: .monospaced)).foregroundStyle(dark ? .white : .black).fixedSize().padding(14)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
  }
}
