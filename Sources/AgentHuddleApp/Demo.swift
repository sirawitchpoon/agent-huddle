import AppKit
import HuddleCore
import SwiftUI

/// Made-up sessions for `--demo` and `--render`. Answers change the sample, nothing reaches Claude.
actor DemoBroker: HuddleBroker {
  private var snapshot = Demo.snapshot
  private var continuation: AsyncStream<Snapshot>.Continuation?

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

  func setAvatar(_ image: URL?, crop: AvatarCrop, forFolder folder: String?) {
    for index in snapshot.sessions.indices where snapshot.sessions[index].projectRoot == folder {
      snapshot.sessions[index].avatar = image.map { .picture($0, crop) } ?? .initials("AH")
    }
    publish()
  }

  func setLook(_ look: AppLook) {
    snapshot.look = look
    publish()
  }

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

enum Demo {
  static let snapshot: Snapshot = {
    var sessions: [Session] = []
    var requests: [PendingRequest] = []
    func add(
      _ id: String, _ title: String, folder: String, state: SessionState, now: String? = nil, done: Int = 0,
      steps: [String] = [], command: String? = nil, background: Bool = false, picture: String? = nil
    ) {
      let url = picture.map { URL(filePath: "/Library/User Pictures/\($0).heic") }
      sessions.append(Session(
        id: SessionID(raw: id), kind: background ? .background(jobID: id) : .desktop(localID: "local_\(id)"),
        title: title, cwd: "/demo/\(folder)", projectRoot: "/demo/\(folder)", state: state, nowDoing: now,
        lastCommand: command,
        steps: StepList(steps: steps.enumerated().map { index, text in
          Step(text: text, status: index < done ? .completed : index == done ? .inProgress : .pending)
        }),
        avatar: url.map { .picture($0, AvatarCrop()) } ?? .initials(initials(folder)), open: .none))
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
      picture: "Animals/Owl")
    add("s2", "บอทเตือนรดน้ำต้นไม้", folder: "plant-bot", state: .needsAnswer(1), now: "เก็บประวัติการรดน้ำไว้ที่ไหน?", done: 2,
      steps: ["ร่างข้อความเตือน", "ทำรายการต้นไม้", "เก็บประวัติการรดน้ำ", "ตั้งเวลาเตือน", "ทดสอบส่งข้อความ"])
    add("s3", "เว็บนามบัตร", folder: "name-card", state: .working, now: "แก้จังหวะพลิกการ์ด", done: 4,
      steps: ["อ่านโค้ดหน้าการ์ด", "แยกด้านหน้า/หลัง", "พลิกด้วยเมาส์", "พลิกด้วยคีย์บอร์ด", "ปรับจังหวะการพลิก", "ถ่ายภาพทุกขนาดจอ", "สรุปให้เลือก"],
      command: "node tools/shots.mjs --width 390", picture: "Animals/Penguin")
    add("s4", "รวมใบเสร็จธันวาคม", folder: "receipts", state: .working, now: "อ่านใบเสร็จใบที่ 31 จาก 84", done: 1,
      steps: ["รวบรวมไฟล์", "อ่านยอดแต่ละใบ", "จัดหมวด", "ทำตารางสรุป", "ตรวจยอดรวม"],
      command: "python3 read.py --month 12", background: true)
    add("s5", "test ระบบแต้ม", folder: "points", state: .working, now: "เขียน test แต้มหมดอายุ", done: 3,
      steps: ["หาเคสที่ยังไม่มี test", "แต้มติดลบ", "แลกซ้ำ", "แต้มหมดอายุ", "รันทั้งชุด", "เปิด PR"],
      command: "npx vitest run points", background: true, picture: "Animals/Parrot")
    for (index, folder) in ["trip", "photos", "clips", "notes", "mail", "budget", "recipes", "garden"].enumerated() {
      add("r\(index)", "งาน \(folder)", folder: folder, state: .idle, picture: index == 0 ? "Animals/Zebra" : nil)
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
    return Snapshot(revision: 1, sessions: sessions, requests: requests)
  }()

  /// A command too long for the block, to see the read-to-the-end rule.
  static let longCommand = (1...24).map { "echo step-\($0) && \\" }.joined(separator: "\n") + "\nrm -rf build"

  private static func initials(_ folder: String) -> String {
    let words = folder.split(separator: "-")
    return (words.count > 1 ? "\(words[0].prefix(1))\(words[1].prefix(1))" : "\(folder.prefix(2))").uppercased()
  }
}

/// `--render <folder>` draws every state to PNG files, so a visual change can be checked without clicking.
@MainActor
enum Renderer {
  static func run(into folder: URL) {
    _ = NSApplication.shared
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for dark in [false, true] {
      let suffix = dark ? "-dark" : ""
      shot("panel\(suffix)", dark, folder) { $0.mode = .panel }
      shot("strip\(suffix)", dark, folder) { $0.mode = .strip }
      shot("question\(suffix)", dark, folder) { $0.mode = .panel; $0.route = .session(SessionID(raw: "s2")) }
      shot("detail\(suffix)", dark, folder) { $0.mode = .panel; $0.route = .session(SessionID(raw: "s3")) }
      shot("picture\(suffix)", dark, folder) { $0.mode = .panel; $0.route = .picture(SessionID(raw: "s1")) }
      shot("strip-quiet\(suffix)", dark, folder) { $0.mode = .strip; $0.stripCollapsed = true }
      shot("menu-bar\(suffix)", dark, folder) { $0.mode = .hidden; $0.setBarOpen(true) }
      shot("look\(suffix)", dark, folder) { store in
        var next = Demo.snapshot
        next.look = AppLook(name: "ห้องพักนกฮูก", picture: URL(filePath: "/Library/User Pictures/Animals/Owl.heic"))
        store.apply(next)
        store.mode = .hidden
        store.editLook()
      }
    }
    shot("long-command", false, folder) { store in
      store.mode = .panel
      var next = Demo.snapshot
      let old = next.requests[0]
      next.requests[0] = PendingRequest(
        id: old.id, session: old.session, agentType: "reviewer", toolName: old.toolName, fullText: Demo.longCommand,
        summary: old.summary, body: old.body, digest: old.digest, receivedAt: old.receivedAt, matchedToolUseID: nil,
        phase: .open)
      store.apply(next)
    }
  }

  private static func shot(_ name: String, _ dark: Bool, _ folder: URL, _ prepare: (HuddleStore) -> Void) {
    let saved = ["mode"].map { ($0, UserDefaults.standard.object(forKey: $0)) }
    defer { for (key, value) in saved { UserDefaults.standard.set(value, forKey: key) } }
    let store = HuddleStore(broker: DemoBroker())
    store.apply(Demo.snapshot)
    prepare(store)
    let window = FloatingWindow()
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    var size = CGSize(width: 720, height: 900)
    let host = NSHostingView(rootView: RootView(store: store) { size = $0 })
    host.sizingOptions = []
    window.contentView = host
    window.setFrame(CGRect(x: -20000, y: 0, width: 720, height: 900), display: true)
    window.orderFrontRegardless()
    // Long enough for layout, picture loading and the arming delay.
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.9))
    window.setContentSize(size)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "\(name).png"))
    window.orderOut(nil)
  }
}
