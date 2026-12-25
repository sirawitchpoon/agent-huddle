import HuddleCore
import SwiftUI

/// Layout C: a bar of pictures that behaves like the Dock. A request drops its card underneath.
struct StripView: View {
  let store: HuddleStore
  /// The last place of the pointer. It stays after the pointer has left, so that the pictures can shrink from there.
  @State private var pointer: CGFloat = 0
  @State private var inside = false
  @State private var lift: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private static let picture: CGFloat = 42
  private static let slot: CGFloat = 52
  private static let height: CGFloat = 64
  /// How far a picture under the pointer hangs out of the bar.
  private static let overhang = picture * DockMath.growth
  private static let tagHeight: CGFloat = 26
  /// Room on both sides for the pictures to push each other apart.
  private static let give: CGFloat = 60
  private static let spacing: CGFloat = 10
  /// Counts, usage and buttons beside the pictures.
  private static let sides: CGFloat = 190

  var body: some View {
    VStack(spacing: Self.spacing) {
      bar
      if store.stripCardOpen {
        FittedScroll(limit: store.roomHeight - Self.height - 40) { card.padding(14) }
          .frame(width: Theme.dropWidth, alignment: .leading)
          .glassSurface(.panel)
          // It fades in without moving, or its buttons would stay locked until it has come to rest. It leaves at once:
          // a card that fades out keeps its buttons unlocked, and so does one that comes back during the fade.
          .transition(.asymmetric(insertion: .opacity, removal: .identity))
      } else {
        // The window ends where its content ends, so grown pictures and their names need this room.
        Color.clear.frame(height: Self.overhang + Self.tagHeight)
      }
    }
    .padding(Glass.bleed)
    .animation(.easeOut(duration: 0.18), value: store.stripCardOpen)
  }

  @ViewBuilder private var card: some View {
    if store.route == .look {
      SettingsPage(store: store)
    } else if let session = store.stripSession {
      if case .picture = store.route {
        PicturePage(session: session, store: store)
      } else {
        SessionDetail(session: session, store: store)
      }
    }
  }

  /// How far the window reaches past what shows, beyond the clear edge that every surface has. That much of it may hang
  /// over the side of the display.
  static func slack(window: CGFloat, cardOpen: Bool) -> (side: CGFloat, bottom: CGFloat) {
    guard cardOpen else { return (give, overhang + tagHeight + spacing) }
    return (max(0, min(give, (window - 2 * Glass.bleed - Theme.dropWidth) / 2)), 0)
  }

  // MARK: The bar

  private var bar: some View {
    let active = store.waiting + store.working
    let fits = Int((store.roomWidth - Self.sides - 2 * Self.give) / Self.slot)
    let resting = store.restingShown.prefix(max(0, fits - active.count))
    let left = store.restingShown.count - resting.count
    let sessions = active + resting
    let math = DockMath(widths: sessions.map { _ in Self.slot }, pointer: pointer, lift: lift)
    let rest = CGFloat(sessions.count) * Self.slot
    let hovered = inside ? zip(sessions, math.slots).min { abs($0.1.x - pointer) < abs($1.1.x - pointer) } : nil
    return HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 3) {
        Counts(store: store)
        UsageLine(usage: store.snapshot.usage)
      }
      .padding(.leading, 6).padding(.trailing, 10)
      .offset(x: math.left)
      ZStack(alignment: .topLeading) {
        ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
          icon(session, scale: math.slots[index].scale)
            .offset(x: math.slots[index].x - Self.picture * math.slots[index].scale / 2)
            .zIndex(math.slots[index].scale)
        }
      }
      .frame(width: rest, height: Self.height - 18, alignment: .topLeading)
      .overlay(alignment: .topLeading) {
        if let hovered {
          NameTag(text: hovered.0.title).frame(width: 260)
            // Over an open card it moves up onto the picture, to leave the heading of the request free.
            .offset(x: hovered.1.x - 130, y: Self.picture * hovered.1.scale + (store.stripCardOpen ? -10 : 14))
        }
      }
      .background(PointerReader(onMove: follow).padding(.vertical, -9))
      .animation(.spring(duration: 0.4, bounce: 0.2), value: sessions.map(\.id))
      if left > 0 { Text("+\(left)").foregroundStyle(Theme.secondary).monospacedDigit().offset(x: math.right - rest) }
      VStack(spacing: 0) {
        IconButton(symbol: "sidebar.right", label: "ขยายเป็นแผง") { store.mode = .panel }
        ToBarButton(store: store)
      }
      .padding(.leading, 8)
      .offset(x: math.right - rest)
    }
    .padding(.horizontal, 10).padding(.vertical, 9)
    .fixedSize()
    // The glass grows with the pictures while the space it takes up stays the same, so nothing below it moves.
    .background {
      Color.clear.glassSurface(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.leading, math.left).padding(.trailing, rest - math.right)
        .gesture(WindowDragGesture())
    }
    .overlay(alignment: .top) { NoticeBar(store: store).frame(width: 320).padding(.top, 12) }
    .padding(.horizontal, Self.give)
    .zIndex(1)
  }

  private func icon(_ session: Session, scale: CGFloat) -> some View {
    let selected = store.stripSession?.id == session.id
    return Button {
      store.stripCollapsed = selected
      store.route = selected ? .home : .session(session.id)
    } label: {
      VStack(spacing: 4) {
        AvatarView(avatar: session.avatar, size: Self.picture, mood: session.mood)
          .scaleEffect(scale, anchor: .top)
        Marker(session: session).offset(y: Self.picture * (scale - 1))
      }
      // A scale effect only draws larger. The frame makes the whole picture answer a click.
      .frame(width: Self.picture * scale, height: Self.picture * scale + 8, alignment: .top)
      .contentShape(Rectangle())
    }
    .buttonStyle(PressStyle()).accessibilityLabel(session.title)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func follow(_ place: CGPoint?) {
    if let place { pointer = place.x }
    guard inside != (place != nil) else { return }
    inside = place != nil
    if !reduceMotion { withAnimation(.spring(duration: 0.28, bounce: 0.12)) { lift = inside ? 1 : 0 } }
  }
}

/// Under a picture, like the dot under a running app: red while it waits, a line of progress while it works.
private struct Marker: View {
  let session: Session
  var body: some View {
    ZStack {
      if session.state.needsOwner {
        Capsule().fill(Theme.alert).frame(width: 14)
      } else if session.state == .working {
        if let progress = session.steps.progress {
          ProgressLine(done: progress.done, total: progress.total).frame(width: 28)
        } else {
          Circle().fill(Theme.text)
        }
      }
    }
    .frame(width: 42, height: 4)
  }
}

private struct NameTag: View {
  let text: String
  var body: some View {
    Text(text.showingHiddenInProse).font(.system(size: 12, weight: .medium)).lineLimit(1)
      .padding(.horizontal, 10).padding(.vertical, 5)
      .foregroundStyle(Theme.text)
      .background(Theme.background.opacity(0.92), in: Capsule())
      .allowsHitTesting(false)
  }
}
