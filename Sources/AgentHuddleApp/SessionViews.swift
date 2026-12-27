import HuddleCore
import SwiftUI

extension Session {
  var mood: Mood {
    if state.needsOwner { .waiting } else if state == .working { .working } else { .still }
  }

  var opensInTerminal: Bool { if case .terminalAttach = open { true } else { false } }
  var canOpen: Bool { if case .none = open { false } else { true } }

  /// Two rooms of one project can run on two computers, so one that is not on this Mac says where it is.
  var titleWithHost: String { host.map { "\(title) · \($0)" } ?? title }

  /// Why this session wants the owner, in one or two words.
  func waitingLabel(_ requests: [PendingRequest]) -> String {
    guard let request = requests.first else { return "รอคุณใน Claude" }
    if case .question = request.body { return "รอคำตอบ" }
    return "รออนุญาต"
  }

  var restingLabel: String {
    switch state {
    case .failed: "หยุดเพราะมีข้อผิดพลาด"
    case .done: "เสร็จแล้ว"
    default: "ว่าง"
    }
  }
}

/// The title, and after it the computer when that is not this Mac.
struct SessionTitle: View {
  let session: Session
  var lines = 1
  var font = Font.system(size: 14, weight: .semibold)

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(session.title.showingHiddenInProse).font(font).lineLimit(lines)
      if let host = session.host {
        Text(host).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle)
      }
    }
  }
}

/// Picture that opens the picture page when clicked.
struct PictureButton: View {
  let session: Session
  let size: CGFloat
  let store: HuddleStore
  @State private var hovering = false

  var body: some View {
    Button { store.route = .picture(session.id) } label: {
      AvatarView(avatar: session.avatar, size: size, mood: session.mood)
        .overlay(alignment: .bottom) {
          if hovering {
            Text("เปลี่ยนรูป").font(.system(size: 9.5, weight: .medium))
              .foregroundStyle(Theme.background)
              .padding(.horizontal, 4).padding(.vertical, 1)
              .background(Theme.text, in: Capsule())
              .fixedSize()
          }
        }
    }
    .buttonStyle(LiftStyle())
    .onHover { hovering = $0 }
    .accessibilityLabel("เปลี่ยนรูปของ \(session.title)")
  }
}

/// Everything about one session: its requests first, then steps and the latest command.
struct SessionDetail: View {
  let session: Session
  let store: HuddleStore
  var pictureSize: CGFloat = 64

  var body: some View {
    let requests = store.requests(of: session)
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        PictureButton(session: session, size: pictureSize, store: store)
        VStack(alignment: .leading, spacing: 2) {
          if session.state.needsOwner {
            AlertLabel(session.waitingLabel(requests))
          }
          SessionTitle(session: session, lines: 2)
          if !session.state.needsOwner {
            Text(session.nowDoing ?? session.restingLabel).foregroundStyle(Theme.secondary).lineLimit(2)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if let progress = session.steps.progress {
          Text("\(progress.done)/\(progress.total)").fontWeight(.semibold).monospacedDigit()
        }
      }
      if let request = requests.first {
        RequestView(request: request, session: session, store: store).id(request.id)
        if requests.count > 1 {
          Text("รออีก \(requests.count - 1) ข้อในห้องนี้").font(.system(size: 12))
            .foregroundStyle(Theme.secondary)
        }
      } else {
        if !session.steps.steps.isEmpty { StepsView(steps: session.steps.steps) }
        if let command = session.lastCommand { CodeBlock(text: command.showingHidden, limit: 96) }
      }
      HStack(spacing: 8) {
        if session.canOpen {
          Button(session.opensInTerminal ? "เปิดใน Terminal" : "เปิดใน Claude") { store.open(session) }
            .buttonStyle(PressStyle(look: .outline))
        }
        Button("เปลี่ยนรูป") { store.route = .picture(session.id) }
          .buttonStyle(PressStyle(look: .outline))
      }
    }
  }
}

struct StepsView: View {
  let steps: [Step]

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
        HStack(alignment: .firstTextBaseline, spacing: 9) {
          Image(systemName: icon(step.status))
            .font(.system(size: 12, weight: .semibold)).frame(width: 14)
            .foregroundStyle(step.status == .inProgress ? Theme.text : Theme.secondary)
          Text(step.text)
            .fontWeight(step.status == .inProgress ? .semibold : .regular)
            .foregroundStyle(step.status == .inProgress ? Theme.text : Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  private func icon(_ status: Step.Status) -> String {
    switch status {
    case .completed: "checkmark"
    case .inProgress: "circle.inset.filled"
    case .pending: "circle"
    }
  }
}

/// White on red, so that the one signal that matters can be read over any wallpaper.
struct AlertLabel: View {
  private let text: String
  init(_ text: String) { self.text = text }
  var body: some View {
    Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white)
      .padding(.horizontal, 7).padding(.vertical, 1.5)
      .background(Color(light: 0xD80029, dark: 0xD80029), in: Capsule())
  }
}

struct Counts: View {
  let store: HuddleStore

  var body: some View {
    HStack(spacing: 5) {
      if !store.waiting.isEmpty {
        AlertLabel("รอคุณ \(store.waiting.count)")
      }
      Text("ทำอยู่ \(store.working.count)").foregroundStyle(Theme.secondary)
    }
    .monospacedDigit().lineLimit(1).fixedSize()
  }
}

struct IconButton: View {
  let symbol: String
  let label: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 12, weight: .medium))
        .foregroundStyle(Theme.secondary).frame(width: 26, height: 26)
    }
    .buttonStyle(PressStyle()).help(label).accessibilityLabel(label)
  }
}
