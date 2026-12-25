import HuddleCore
import SwiftUI

/// Layout C: one pill of pictures with progress rings. A request drops its card underneath.
struct StripView: View {
  let store: HuddleStore
  private let restingShown = 6

  var body: some View {
    VStack(spacing: 8) {
      pill
      if shown != nil || store.route == .look {
        FittedScroll(limit: store.roomHeight - 60) { card.padding(14) }
          .frame(width: Theme.dropWidth, alignment: .leading)
          .card(.panel)
          .transition(.opacity.combined(with: .offset(y: -8)))
      }
    }
    .overlay(alignment: .top) { NoticeBar(store: store).frame(width: 320).padding(.top, 9) }
    .animation(Theme.easeOut, value: shown?.id)
  }

  @ViewBuilder private var card: some View {
    if store.route == .look {
      LookPage(store: store)
    } else if let session = shown {
      if case .picture = store.route {
        PicturePage(session: session, store: store)
      } else {
        SessionDetail(session: session, store: store)
      }
    }
  }

  /// The chosen session, or the one that has waited longest unless the owner closed it.
  private var shown: Session? {
    switch store.route {
    case .session(let id), .picture(let id): store.session(id)
    case .look: nil
    case .home: store.stripCollapsed ? nil : store.waiting.first { !store.requests(of: $0).isEmpty }
    }
  }

  private var pill: some View {
    HStack(spacing: 5) {
      Counts(store: store).padding(.leading, 6).padding(.trailing, 4)
      ForEach(store.waiting + store.working) { session in
        dot(session) {
          ZStack {
            ring(session)
            AvatarView(avatar: session.avatar, size: 30, mood: session.mood)
          }
          .frame(width: 42, height: 42)
        }
      }
      if !store.resting.isEmpty {
        Rectangle().fill(Theme.line).frame(width: 1, height: 24).padding(.horizontal, 4)
        ForEach(store.resting.prefix(restingShown)) { session in
          dot(session) { AvatarView(avatar: session.avatar, size: 26).frame(width: 32, height: 42) }
        }
        if store.resting.count > restingShown {
          Text("+\(store.resting.count - restingShown)").foregroundStyle(Theme.secondary).monospacedDigit()
        }
      }
      IconButton(symbol: "sidebar.right", label: "ขยายเป็นแผง") { store.mode = .panel }
      ToBarButton(store: store)
    }
    .padding(.vertical, 5).padding(.horizontal, 9)
    .fixedSize()
    .card(.capsule(style: .circular))
    .gesture(WindowDragGesture())
  }

  private func dot(_ session: Session, @ViewBuilder label: () -> some View) -> some View {
    let selected = shown?.id == session.id
    return Button {
      store.stripCollapsed = selected
      store.route = selected ? .home : .session(session.id)
    } label: {
      label().background(selected ? Theme.fill : .clear, in: Circle())
    }
    .buttonStyle(PressStyle()).help(session.title).accessibilityLabel(session.title)
  }

  private func ring(_ session: Session) -> some View {
    let progress = session.steps.progress
    let done = session.state.needsOwner ? 1 : progress.map { Double($0.done) / Double(max($0.total, 1)) } ?? 0
    return ZStack {
      Circle().stroke(Theme.line, lineWidth: 2.4)
      Circle().trim(from: 0, to: done)
        .stroke(session.state.needsOwner ? Theme.alert : Theme.text, style: .init(lineWidth: 2.4, lineCap: .round))
        .rotationEffect(.degrees(-90))
    }
    .padding(1.5)
  }
}
