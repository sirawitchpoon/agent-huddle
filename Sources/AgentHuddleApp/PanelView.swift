import HuddleCore
import SwiftUI

/// Layout A: every session by name, with progress. The oldest request is open, the rest wait one click away.
struct PanelView: View {
  let store: HuddleStore

  var body: some View {
    VStack(spacing: 0) {
      header
      FittedScroll(limit: store.roomHeight - 44) { content.padding(.horizontal, 14).padding(.bottom, 14) }
    }
    .frame(width: Theme.panelWidth)
    .overlay(alignment: .top) { NoticeBar(store: store).padding(.top, 5).padding(.horizontal, 8) }
    .glassSurface(.panel)
    .padding(Glass.bleed)
  }

  private var header: some View {
    HStack(spacing: 8) {
      if store.route == .home {
        Button { store.route = .look } label: {
          HStack(spacing: 7) {
            if let picture = store.snapshot.look.picture {
              AvatarView(avatar: .picture(picture), size: 22, mood: .steady)
            } else {
              Image(nsImage: HuddleMark.image(size: 22))
            }
            Text(store.snapshot.look.name).fontWeight(.semibold).lineLimit(1)
          }
        }
        .buttonStyle(PressStyle()).help("ตั้งค่า").accessibilityLabel("ตั้งค่า")
        Counts(store: store).layoutPriority(1)
      } else {
        Button { store.route = .home } label: {
          Label("ทั้งหมด", systemImage: "chevron.left").foregroundStyle(Theme.secondary)
        }
        .buttonStyle(PressStyle())
      }
      Spacer(minLength: 0)
      if store.snapshot.controlRoom != nil {
        IconButton(symbol: "point.3.connected.trianglepath.dotted", label: "เปิดห้องควบคุม") { store.showRoom() }
      }
      if store.mode == .hidden {
        IconButton(symbol: "macwindow.on.rectangle", label: "ลอยเป็นแผง") { store.mode = .panel }
      }
      IconButton(symbol: "rectangle.topthird.inset.filled", label: "ย่อเป็นแถบบน") { store.mode = .strip }
      if store.mode != .hidden { ToBarButton(store: store) }
    }
    .padding(.leading, 14).padding(.trailing, 8).frame(height: 44)
    .contentShape(Rectangle()).gesture(WindowDragGesture(), isEnabled: store.mode != .hidden)
  }

  @ViewBuilder private var content: some View {
    switch store.route {
    case .session(let id):
      if let session = store.session(id) { SessionDetail(session: session, store: store, pictureSize: 72) }
    case .picture(let id):
      if let session = store.session(id) { PicturePage(session: session, store: store) }
    case .look:
      SettingsPage(store: store)
    case .home:
      home
    }
  }

  private var home: some View {
    VStack(alignment: .leading, spacing: 0) {
      if store.snapshot.sessions.isEmpty {
        Text("ยังไม่มีห้องที่เปิดอยู่").foregroundStyle(Theme.secondary).padding(.vertical, 12)
      }
      ForEach(Array(store.waiting.enumerated()), id: \.element.id) { index, session in
        if index == 0, let request = store.requests(of: session).first {
          OpenRequest(session: session, request: request, store: store)
        } else {
          SessionRow(session: session, store: store)
        }
      }
      ForEach(store.working) { SessionRow(session: $0, store: store) }
      if !store.resting.isEmpty { RestingRow(store: store) }
      if let usage = store.snapshot.usage { UsageBlock(usage: usage).padding(.top, 12) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Sends the window up into the menu bar.
struct ToBarButton: View {
  let store: HuddleStore
  var body: some View {
    IconButton(symbol: "menubar.arrow.up.rectangle", label: "เก็บขึ้น menu bar") { store.mode = .hidden }
  }
}

private struct OpenRequest: View {
  let session: Session
  let request: PendingRequest
  let store: HuddleStore

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        PictureButton(session: session, size: 56, store: store)
        Button { store.route = .session(session.id) } label: {
          VStack(alignment: .leading, spacing: 2) {
            AlertLabel(session.waitingLabel([request]))
            Text(session.title.showingHiddenInProse).font(.system(size: 14, weight: .semibold)).lineLimit(2)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(PressStyle())
      }
      RequestView(request: request, session: session, store: store).id(request.id)
    }
    .padding(.bottom, 10)
  }
}

private struct SessionRow: View {
  let session: Session
  let store: HuddleStore
  @State private var hovering = false

  var body: some View {
    let requests = store.requests(of: session)
    HStack(spacing: 12) {
      PictureButton(session: session, size: 48, store: store)
      Button { store.route = .session(session.id) } label: {
        VStack(alignment: .leading, spacing: 2) {
          if session.state.needsOwner {
            AlertLabel(session.waitingLabel(requests))
          }
          SessionTitle(session: session)
          if let now = session.nowDoing { Text(now).foregroundStyle(Theme.secondary).lineLimit(1) }
          if !session.state.needsOwner, let progress = session.steps.progress {
            HStack(spacing: 9) {
              Text("\(progress.done)/\(progress.total)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
              ProgressLine(done: progress.done, total: progress.total)
            }
            .padding(.top, 3)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .buttonStyle(PressStyle())
      // One in a terminal of another computer can be neither answered nor opened from here.
      if session.state.needsOwner, !requests.isEmpty || session.canOpen {
        Button(requests.isEmpty ? "เปิด" : "ตอบ") {
          if requests.isEmpty { store.open(session) } else { store.route = .session(session.id) }
        }
        .buttonStyle(PressStyle(look: .solid)).fontWeight(.semibold)
      }
    }
    .padding(.vertical, 8).padding(.horizontal, 8)
    .background(hovering ? Theme.text.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .padding(.horizontal, -8)
    .onHover { hovering = $0 }
    .animation(.easeOut(duration: 0.12), value: hovering)
  }
}

private struct RestingRow: View {
  let store: HuddleStore

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(store.onlyActive ? "ซ่อนห้องว่างอยู่ \(store.resting.count) ห้อง" : "ว่าง \(store.resting.count)")
          .foregroundStyle(Theme.secondary)
        Spacer()
        Button(store.onlyActive ? "แสดง" : "ซ่อนห้องว่าง") { store.onlyActive.toggle() }
          .buttonStyle(PressStyle()).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
      }
      if !store.onlyActive {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 33, maximum: 33), spacing: 7)], alignment: .leading, spacing: 7) {
          ForEach(store.resting) { session in
            Button { store.route = .session(session.id) } label: { AvatarView(avatar: session.avatar, size: 33) }
              .buttonStyle(LiftStyle()).help(session.titleWithHost).accessibilityLabel(session.titleWithHost)
          }
        }
      }
    }
    .padding(.top, 10)
  }
}

/// As tall as its content until the display runs out of room, then it scrolls.
struct FittedScroll<Content: View>: View {
  let limit: CGFloat
  @ViewBuilder let content: Content
  @State private var height: CGFloat = 0

  var body: some View {
    ScrollView {
      content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(height: min(height, max(200, limit)))
  }
}

/// Lies over the header. It must not push the content, or a button would move under the pointer when it goes away.
struct NoticeBar: View {
  let store: HuddleStore
  var body: some View {
    if let notice = store.notice {
      Text(notice).lineLimit(1).minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        .padding(.horizontal, 11)
        .foregroundStyle(Theme.background)
        .background(Theme.text, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .allowsHitTesting(false)
    }
  }
}

extension InsettableShape where Self == RoundedRectangle {
  static var panel: RoundedRectangle { RoundedRectangle(cornerRadius: 24, style: .continuous) }
}
