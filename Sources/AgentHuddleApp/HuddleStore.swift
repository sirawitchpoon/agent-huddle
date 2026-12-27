import AppKit
import HuddleCore
import Observation
import SwiftUI

/// Everything the views read. The broker owns the truth; this holds the latest snapshot plus what is on screen.
@MainActor @Observable
final class HuddleStore {
  /// `hidden` lives in the menu bar: only the icon shows, and the panel hangs under it while `barOpen` is true.
  enum Mode: String { case panel, strip, hidden }

  /// What the panel body, or the card under the strip, is showing.
  enum Route: Equatable {
    case home
    case session(SessionID)
    case picture(SessionID)
    /// The name and picture of the app itself.
    case look
  }

  /// What the control room is showing.
  enum Place: Equatable {
    case home
    /// By the folder of the team, with whoever is selected there.
    case team(String, Person)
  }

  enum Person: Hashable {
    case head
    /// By what Claude calls it.
    case member(String)
    /// By the id of its work, because several helpers go by the same name.
    case helper(String)
  }

  private(set) var snapshot = Snapshot.empty
  private(set) var notice: String?
  var route = Route.home {
    didSet { if route != oldValue, route == .look || oldValue == .look { onChange?() } }
  }
  /// Top left corner of the window. A request locks its buttons again when this moves.
  var windowTop = CGPoint.zero
  /// Height the window may use on the display it is on.
  var roomHeight: CGFloat = 700
  var roomWidth: CGFloat = 1400
  /// The owner closed the card under the strip; stays closed until a new request arrives.
  var stripCollapsed = false
  private(set) var barOpen = false
  /// The window with the teams. It opens on its first page, because what waits has to be the first thing seen.
  var roomOpen = false {
    didSet {
      guard roomOpen != oldValue else { return }
      if !roomOpen { place = .home }
      onChange?()
    }
  }
  private(set) var place = Place.home
  /// Counts the clicks on somebody, because one on whoever is selected already changes no place and has to do something too.
  private(set) var choices = 0

  var mode: Mode {
    didSet {
      guard mode != oldValue else { return }
      UserDefaults.standard.set(mode.rawValue, forKey: "mode")
      barOpen = false
      route = .home
      onChange?()
    }
  }

  /// Leaves out the sessions that neither work nor wait.
  var onlyActive = UserDefaults.standard.bool(forKey: "onlyActive") {
    didSet { UserDefaults.standard.set(onlyActive, forKey: "onlyActive") }
  }

  /// Set when the floating window has to stay on one display.
  var displayLock = UserDefaults.standard.data(forKey: "display").flatMap { try? JSONDecoder().decode(DisplayLock.self, from: $0) } {
    didSet {
      guard displayLock != oldValue else { return }
      UserDefaults.standard.set(displayLock.flatMap { try? JSONEncoder().encode($0) }, forKey: "display")
      onChange?()
    }
  }
  /// The connected ones, the one with the menu bar first.
  var displays: [Display] = []

  var showsWindow: Bool { mode != .hidden || barOpen }

  @ObservationIgnored var onChange: (() -> Void)?
  @ObservationIgnored var onShowRoom: (() -> Void)?
  @ObservationIgnored private let broker: any HuddleBroker
  @ObservationIgnored private var noticeTask: Task<Void, Never>?

  init(broker: any HuddleBroker) {
    self.broker = broker
    mode = UserDefaults.standard.string(forKey: "mode").flatMap(Mode.init) ?? .panel
  }

  func follow() async {
    for await next in broker.snapshots() { apply(next) }
  }

  func apply(_ next: Snapshot) {
    let known = Set(snapshot.requests.map(\.id))
    if next.requests.contains(where: { !known.contains($0.id) && !$0.phase.isClosed }) { stripCollapsed = false }
    snapshot = next
    if let id = routeSession, !next.sessions.contains(where: { $0.id == id }) { route = .home }
    go(to: place)
    onChange?()
  }

  // MARK: Groups

  var waiting: [Session] {
    snapshot.sessions.filter(\.state.needsOwner).sorted { firstArrival($0) < firstArrival($1) }
  }
  var working: [Session] { snapshot.sessions.filter { $0.state == .working } }
  var resting: [Session] {
    snapshot.sessions.filter { !$0.state.needsOwner && $0.state != .working && $0.state != .gone }
  }

  var restingShown: [Session] { onlyActive ? [] : resting }

  /// The session in the card under the strip: the chosen one, or the one that has waited longest unless its card was closed.
  var stripSession: Session? {
    switch route {
    case .session(let id), .picture(let id): session(id)
    case .look: nil
    case .home: stripCollapsed ? nil : waiting.first { !requests(of: $0).isEmpty }
    }
  }
  var stripCardOpen: Bool { route == .look || stripSession != nil }

  func session(_ id: SessionID) -> Session? { snapshot.sessions.first { $0.id == id } }

  /// Oldest first, so a new request never replaces the one being read.
  func requests(of session: Session) -> [PendingRequest] {
    snapshot.requests.filter { $0.session == session.id && !$0.phase.isClosed }.sorted { $0.receivedAt < $1.receivedAt }
  }

  private var routeSession: SessionID? {
    switch route {
    case .home, .look: nil
    case .session(let id), .picture(let id): id
    }
  }

  private func firstArrival(_ session: Session) -> Date {
    requests(of: session).first?.receivedAt ?? .distantFuture
  }

  // MARK: Actions

  /// A click on the menu bar icon: a floating window goes up into the bar, and from there the panel opens and closes.
  func iconClicked() {
    if mode == .hidden { setBarOpen(!barOpen) } else { mode = .hidden }
  }

  func setBarOpen(_ open: Bool) {
    guard mode == .hidden, open != barOpen else { return }
    barOpen = open
    route = .home
    onChange?()
  }

  /// A click elsewhere closes the panel under the icon, except while a picture is being chosen: dragging a file here
  /// starts with a click in Finder.
  func clickedElsewhere() {
    switch route {
    case .picture, .look: break
    case .home, .session: setBarOpen(false)
    }
  }

  func editLook() {
    setBarOpen(true)
    route = .look
  }

  func answer(_ request: PendingRequest, _ decision: Decision) {
    Task {
      switch await broker.answer(request.id, decision, seenDigest: request.digest) {
      case .sent: route = .home
      case .alreadyClosed: say("ตอบไปแล้วใน Claude")
      case .digestMismatch, .notAnswerable: say("คำขอนี้เปลี่ยนไปแล้ว ให้ตอบใน Claude")
      case .tooSoon: say("เพิ่งขึ้นมา อ่านก่อนแล้วกดอีกครั้ง")
      }
    }
  }

  func dismiss(_ request: PendingRequest) {
    Task { await broker.dismiss(request.id) }
  }

  @discardableResult
  func setPicture(_ picture: Picture?, for owner: PictureOwner) async -> Bool {
    do { try await broker.setAvatar(picture, for: owner) } catch {
      say("ใช้ไฟล์นี้เป็นรูปไม่ได้")
      return false
    }
    return true
  }

  /// Gives the last one that could be used.
  func addToLibrary(_ images: [URL]) async -> URL? {
    var last: URL?
    for image in images {
      do { last = try await broker.addToLibrary(image) } catch { say("ใช้ \(image.lastPathComponent) เป็นรูปไม่ได้") }
    }
    return last
  }

  func removeFromLibrary(_ picture: URL) async -> Bool {
    do { try await broker.removeFromLibrary(picture) } catch {
      say("เอารูปนี้ออกจากคลังไม่ได้")
      return false
    }
    return true
  }

  /// A colour for a new tile: one that no other session shows, as long as there is one.
  func freeTile(for session: SessionID?) -> TileColor {
    TilePalette.free(besides: snapshot.sessions.filter { $0.id != session }.compactMap { $0.avatar.picture?.tile })
  }

  /// False when the picture could not be used, so the page can stay open with the name still in it.
  func setLook(_ look: AppLook) async -> Bool {
    do { try await broker.setLook(look) } catch {
      say("ใช้ไฟล์นี้เป็นรูปไม่ได้")
      return false
    }
    return true
  }

  func setHost(_ name: String, on: Bool) {
    Task {
      do { try await broker.setHost(name, on: on) } catch { say("บันทึกการตั้งค่าไม่ได้") }
    }
  }

  /// Opens the control room, or brings it to the front when it is open already.
  func showRoom() {
    setBarOpen(false)
    roomOpen = true
    onShowRoom?()
  }

  func show(_ team: String, _ person: Person = .head) {
    choices += 1
    go(to: .team(team, person))
  }

  func goHome() { go(to: .home) }

  /// A team that is gone leads home, and somebody who is gone leads to the head.
  private func go(to wanted: Place) {
    var next = Place.home
    if case .team(let id, let person) = wanted, let team = snapshot.controlRoom?.team(id) {
      next = .team(id, team.member(person) == nil ? .head : person)
    }
    if place != next { place = next }
  }

  func setRoomVisible(_ visible: Bool) {
    Task { await broker.setRoomOpen(visible) }
  }

  func open(_ session: Session) {
    if SessionOpener.open(session.open) { setBarOpen(false) } else { say("เปิดห้องนี้จากที่นี่ไม่ได้") }
  }

  private func say(_ text: String) {
    notice = text
    noticeTask?.cancel()
    noticeTask = Task {
      try? await Task.sleep(for: .seconds(4))
      if !Task.isCancelled { notice = nil }
    }
  }
}

extension SessionState {
  var needsOwner: Bool {
    switch self {
    case .needsAnswer, .waiting: true
    default: false
    }
  }
}

enum SessionOpener {
  @MainActor static func open(_ target: OpenTarget) -> Bool {
    switch target {
    case .deepLink(let url):
      return NSWorkspace.shared.open(url)
    case .terminalAttach(let jobID):
      // The id goes into a shell script, so anything but a plain id is refused.
      guard jobID.wholeMatch(of: /[A-Za-z0-9-]{1,64}/) != nil else { return false }
      let script = FileManager.default.temporaryDirectory.appending(path: "huddle-attach-\(jobID).command")
      let body = "#!/bin/zsh -l\nrm -f \"$0\"\nexec claude attach \(jobID)\n"
      do {
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
      } catch { return false }
      return NSWorkspace.shared.open(script)
    case .none:
      return false
    }
  }
}
