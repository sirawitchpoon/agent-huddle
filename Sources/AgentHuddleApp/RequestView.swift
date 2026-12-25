import HuddleCore
import SwiftUI

/// One request with its answer buttons. Always used with `.id(request.id)`, so every request arms on its own.
struct RequestView: View {
  let request: PendingRequest
  let session: Session
  let store: HuddleStore

  /// Buttons work only after they have stood still for a moment. After one answer the next request slides under the
  /// pointer with Allow in the same spot, and rows above can push the buttons while a click is on its way.
  /// So this holds the exact state that has stood long enough, and any change of it locks the buttons at once.
  @State private var armedFor: Standing?
  @State private var place = CGRect.zero
  /// Text that does not fit must be scrolled to its end before Allow works.
  @State private var readToEnd = false
  /// Whether the block with the command is in view. The list around it scrolls too, and scrolling moves the buttons,
  /// so the time they have to stand still starts after it.
  @State private var commandInView = false
  @State private var picks: [String: [String]] = [:]

  private struct Standing: Equatable {
    let inWindow: CGRect
    let window: CGPoint
    /// Other phases show other buttons in the same place.
    let phase: PendingRequest.Phase
    let onScreen: Bool
  }

  private var standing: Standing {
    Standing(inWindow: place, window: store.windowTop, phase: request.phase, onScreen: store.onScreen)
  }
  private var armed: Bool { store.onScreen && armedFor == standing }
  private var commandRead: Bool { commandInView && readToEnd }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let agent = request.agentType {
        Text("จาก subagent \(agent.showingHiddenInProse)").font(.system(size: 12)).foregroundStyle(Theme.secondary)
      }
      if let warning = request.warning { Warning(text: warning.showingHiddenInProse) }
      if case .suspect = request.phase {
        text
        elsewhere("อาจตอบไปแล้วใน Claude")
      } else {
        switch request.body {
        case .tool:
          text
          HStack(spacing: 8) {
            Button("Deny") { store.answer(request, .deny(message: nil)) }
              .buttonStyle(PressStyle(look: .outline, fullWidth: true))
            Button("Allow") { store.answer(request, .allow) }
              .buttonStyle(PressStyle(look: .solid, fullWidth: true))
              .disabled(!commandRead)
              .opacity(commandRead ? 1 : 0.45)
          }
          .fontWeight(.semibold)
          .disabled(!armed)
          .opacity(armed ? 1 : 0.45)
        case .question(let questions):
          ForEach(questions, id: \.text) { question($0) }
          let complete = questions.allSatisfy { picks[$0.text]?.isEmpty == false }
          Button("ส่งคำตอบ") { store.answer(request, .answers(picks)) }
            .buttonStyle(PressStyle(look: .solid, fullWidth: true))
            .fontWeight(.semibold)
            .disabled(!armed || !complete)
            .opacity(armed && complete ? 1 : 0.45)
          if session.canOpen {
            Button("พิมพ์ตอบเองใน Claude") { store.open(session) }
              .buttonStyle(PressStyle()).font(.system(size: 12)).foregroundStyle(Theme.secondary)
          }
        case .viewOnly:
          text
          elsewhere("ข้อนี้ต้องตอบใน Claude")
        }
      }
    }
    .solidSurface()
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global).integral } action: { place = $0 }
    // Forgetting the old state matters when it comes back a moment later: that is a move too.
    .onChange(of: standing) { armedFor = nil }
    .task(id: standing) {
      try? await Task.sleep(for: .milliseconds(600))
      if !Task.isCancelled { armedFor = standing }
    }
  }

  @ViewBuilder private var text: some View {
    if let summary = request.summary {
      Text(summary.showingHiddenInProse).fixedSize(horizontal: false, vertical: true)
    }
    if !request.cwd.isEmpty { FolderLine(path: request.cwd) }
    CodeBlock(title: request.toolName.showingHidden, text: request.fullText, readToEnd: $readToEnd)
      .onScrollVisibilityChange(threshold: 0.99) { commandInView = $0 }
  }

  private func elsewhere(_ reason: String) -> some View {
    HStack(spacing: 8) {
      Text(reason).foregroundStyle(Theme.secondary).frame(maxWidth: .infinity, alignment: .leading)
      Button("ซ่อน") { store.dismiss(request) }.buttonStyle(PressStyle(look: .outline))
        .accessibilityLabel("ซ่อนคำขอนี้")
      if session.canOpen {
        Button("เปิด") { store.open(session) }.buttonStyle(PressStyle(look: .solid))
      }
    }
  }

  @ViewBuilder private func question(_ question: Question) -> some View {
    Text(question.text.showingHiddenInProse).fixedSize(horizontal: false, vertical: true)
    ForEach(question.options, id: \.label) { option in
      let picked = picks[question.text]?.contains(option.label) == true
      Button { toggle(option.label, in: question) } label: {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
          Image(systemName: icon(picked, question.multiSelect)).font(.system(size: 12, weight: .semibold))
            .foregroundStyle(picked ? Theme.text : Theme.secondary)
          VStack(alignment: .leading, spacing: 1) {
            Text(option.label.showingHiddenInProse).fontWeight(.semibold)
            if let detail = option.detail, !detail.isEmpty {
              Text(detail.showingHiddenInProse).font(.system(size: 12)).foregroundStyle(Theme.secondary)
            }
          }
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 7).padding(.horizontal, 11)
        .background(
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(picked ? Theme.text : Theme.line, lineWidth: picked ? 2 : 1))
      }
      .buttonStyle(PressStyle())
      .accessibilityAddTraits(picked ? .isSelected : [])
    }
  }

  private func icon(_ picked: Bool, _ multiSelect: Bool) -> String {
    if multiSelect { picked ? "checkmark.square.fill" : "square" } else { picked ? "circle.inset.filled" : "circle" }
  }

  /// Picking only marks the option. The answer goes out with the send button, after the owner has seen the mark.
  private func toggle(_ label: String, in question: Question) {
    var chosen = picks[question.text] ?? []
    if let index = chosen.firstIndex(of: label) {
      chosen.remove(at: index)
    } else if question.multiSelect {
      chosen.append(label)
    } else {
      chosen = [label]
    }
    picks[question.text] = chosen
  }
}

/// Why the owner's own gate stopped this command.
private struct Warning: View {
  let text: String
  var body: some View {
    Label(text, systemImage: "exclamationmark.triangle.fill")
      .fontWeight(.semibold)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 8).padding(.horizontal, 11)
      .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.text, lineWidth: 1.5))
  }
}

/// Where the command will run. Both ends stay readable: the start tells the project, the end tells the worktree.
struct FolderLine: View {
  let path: String
  var body: some View {
    let short = (path as NSString).abbreviatingWithTildeInPath.showingHidden
    Label(short, systemImage: "folder")
      .font(.system(size: 12)).foregroundStyle(Theme.secondary)
      .lineLimit(1).truncationMode(.middle)
      .help(path).accessibilityLabel("รันใน \(short)")
  }
}

/// The whole text, never shortened. Long text scrolls inside the block and says so.
struct CodeBlock: View {
  var title: String?
  let text: String
  var limit: CGFloat = 168
  var readToEnd: Binding<Bool>?
  @State private var height: CGFloat = 0
  /// How high the text was when its end was last in view.
  @State private var seenHeight: CGFloat = 0

  /// Worked out anew each time: a narrower column makes the text longer, and then its end is out of view again.
  private var isRead: Bool { height > 0 && (height <= limit || seenHeight >= height - 1) }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      if let title {
        HStack {
          Text(title)
          Spacer()
          if readToEnd != nil, height > 0, !isRead {
            Text("เลื่อนอ่านให้จบก่อน Allow").foregroundStyle(Theme.alert)
          }
        }
        .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondary)
      }
      ScrollView {
        Text(text)
          .font(.system(size: 12, design: .monospaced))
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
      }
      .frame(height: min(max(height, 16), limit))
      .scrollIndicators(height > limit ? .visible : .never)
      .onScrollGeometryChange(for: CGFloat?.self) { geometry in
        geometry.visibleRect.maxY >= geometry.contentSize.height - 6 ? geometry.contentSize.height : nil
      } action: { _, height in
        if let height { seenHeight = height }
      }
      .onChange(of: isRead) { readToEnd?.wrappedValue = isRead }
    }
    .padding(.vertical, 9).padding(.horizontal, 11)
    .background(Theme.code, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
  }
}
