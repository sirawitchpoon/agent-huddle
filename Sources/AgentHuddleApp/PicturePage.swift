import AppKit
import HuddleCore
import SwiftUI
import UniformTypeIdentifiers

/// Choose, zoom and place a picture. `placeholder` shows what is used without one.
struct PictureEditor<Placeholder: View>: View {
  static var box: CGFloat { 112 }

  @Binding var picture: URL?
  @Binding var crop: AvatarCrop
  let message: String
  @ViewBuilder let placeholder: Placeholder
  @State private var dragStart: AvatarCrop?
  @State private var targeted = false

  var body: some View {
    HStack(spacing: 14) {
      preview
      VStack(alignment: .leading, spacing: 8) {
        Button("เลือกรูป…", action: choose).buttonStyle(PressStyle(look: .outline))
        if picture != nil {
          Slider(value: $crop.zoom, in: 1...4) { Text("ซูม") }.labelsHidden().accessibilityLabel("ซูม")
          Text("ลากรูปเพื่อจัดตำแหน่ง").font(.system(size: 12)).foregroundStyle(Theme.secondary)
        } else {
          Text("หรือลากไฟล์รูปมาวางที่นี่").font(.system(size: 12)).foregroundStyle(Theme.secondary)
        }
      }
    }
    .contentShape(Rectangle())
    .dropDestination(for: URL.self) { urls, _ in
      guard let url = urls.first(where: isImage) else { return false }
      use(url)
      return true
    } isTargeted: { targeted = $0 }
  }

  @ViewBuilder private var preview: some View {
    Group {
      if let picture {
        AvatarView(avatar: .picture(picture, crop), size: Self.box, mood: .working)
          .gesture(DragGesture(minimumDistance: 1).onChanged(drag).onEnded { _ in dragStart = nil })
      } else {
        placeholder.frame(width: Self.box, height: Self.box)
      }
    }
    .overlay(RoundedRectangle(cornerRadius: Self.box * 0.24, style: .continuous)
      .strokeBorder(Theme.text, lineWidth: targeted ? 2 : 0))
    .accessibilityLabel("ตัวอย่างรูป")
  }

  private func drag(_ value: DragGesture.Value) {
    guard let picture, let size = PictureCache.image(at: picture)?.size else { return }
    let start = dragStart ?? crop
    dragStart = start
    let full = start.frame(imageSize: size, box: Self.box).size
    func moved(_ centre: Double, by distance: CGFloat, length: CGFloat) -> Double {
      let margin = Self.box / 2 / length
      return min(1 - margin, max(margin, centre - distance / length))
    }
    crop.centerX = moved(start.centerX, by: value.translation.width, length: full.width)
    crop.centerY = moved(start.centerY, by: value.translation.height, length: full.height)
  }

  private func isImage(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image) == true
  }

  private func use(_ url: URL) { (picture, crop) = (url, AvatarCrop()) }

  private func choose() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.message = message
    NSApp.activate()
    if panel.runModal() == .OK, let url = panel.url { use(url) }
  }
}

/// The picture of one project.
struct PicturePage: View {
  let session: Session
  let store: HuddleStore
  @State private var picture: URL?
  @State private var crop = AvatarCrop()
  @State private var forEveryProject = false

  private var projectName: String { URL(filePath: session.projectRoot).lastPathComponent }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("รูปของ \(projectName)").font(.system(size: 14, weight: .semibold))
      PictureEditor(picture: $picture, crop: $crop, message: "เลือกรูปสำหรับ \(projectName)") {
        AvatarView(avatar: session.avatar, size: PictureEditor<EmptyView>.box, mood: .working)
      }
      if picture != nil {
        Toggle("ใช้กับทุกโปรเจกต์ที่ยังไม่มีรูปด้วย", isOn: $forEveryProject).toggleStyle(.checkbox)
      }
      HStack(spacing: 8) {
        if ownPicture != nil {
          Button("ใช้ตัวย่อแทน") { finish { await store.setPicture(nil, folder: session.projectRoot) } }
            .buttonStyle(PressStyle(look: .outline))
        }
        Button("บันทึก", action: save)
          .buttonStyle(PressStyle(look: .solid, fullWidth: true)).fontWeight(.semibold)
          .disabled(picture == nil).opacity(picture == nil ? 0.45 : 1)
      }
    }
    .onAppear {
      if case .picture(let url, let saved) = ownPicture { (picture, crop) = (url, saved) }
    }
  }

  /// Nil when the session shows the default picture. That one belongs to the settings page.
  private var ownPicture: AvatarRef? {
    session.avatar.url == nil || session.avatar == store.snapshot.defaultPicture ? nil : session.avatar
  }

  private func save() {
    guard let picture else { return }
    finish {
      await store.setPicture(picture, crop: crop, folder: session.projectRoot)
      if forEveryProject { await store.setPicture(picture, crop: crop, folder: nil) }
    }
  }

  private func finish(_ work: @escaping () async -> Void) {
    Task {
      await work()
      store.route = .home
    }
  }
}

/// The app's own name and picture, and the picture for projects that have none.
///
/// Name and picture show at once in the panel and the menu bar, and the picture in the Finder. The name of the file in
/// the Finder follows with the next `scripts/install-app.sh`.
struct SettingsPage: View {
  private enum Target: String, CaseIterable, Identifiable {
    case app = "ตัวแอป"
    case projects = "รูปเริ่มต้นของห้อง"
    var id: Self { self }
  }

  let store: HuddleStore
  @State private var target = Target.app
  @State private var name = ""
  @State private var app: (picture: URL?, crop: AvatarCrop) = (nil, AvatarCrop())
  @State private var projects: (picture: URL?, crop: AvatarCrop) = (nil, AvatarCrop())

  var body: some View {
    @Bindable var store = store
    VStack(alignment: .leading, spacing: 12) {
      Text("ตั้งค่า").font(.system(size: 14, weight: .semibold))
      Toggle("แสดงเฉพาะห้องที่ทำงานหรือรอคุณ", isOn: $store.onlyActive).toggleStyle(.checkbox)
      Picker("รูป", selection: $target) { ForEach(Target.allCases) { Text($0.rawValue).tag($0) } }
        .pickerStyle(.segmented).labelsHidden()
      switch target {
      case .app: appSection
      case .projects: projectSection
      }
      HStack(spacing: 8) {
        // The panel has its own way back in the header.
        if store.mode == .strip {
          Button("ยกเลิก") { store.route = .home }.buttonStyle(PressStyle(look: .outline))
        }
        Button("บันทึก", action: save).buttonStyle(PressStyle(look: .solid, fullWidth: true)).fontWeight(.semibold)
      }
    }
    .onAppear(perform: load)
  }

  @ViewBuilder private var appSection: some View {
    TextField(AppLook.standardName, text: $name)
      .textFieldStyle(.plain)
      .padding(.vertical, 7).padding(.horizontal, 11)
      .background(Theme.background.opacity(0.94), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
      .onSubmit(save)
      .accessibilityLabel("ชื่อแอป")
    PictureEditor(picture: $app.picture, crop: $app.crop, message: "เลือกรูปสำหรับแอป") {
      Image(systemName: AppLook.symbol).font(.system(size: 40))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.text.opacity(0.08), in: RoundedRectangle(cornerRadius: 27, style: .continuous))
    }
    .id(Target.app)
    note("ใช้บน menu bar ในหน้าต่าง และเป็นไอคอนใน Finder ส่วนชื่อไฟล์ใน Finder จะเปลี่ยนตอนติดตั้งรอบถัดไป")
    if app.picture != nil { clear("ใช้ไอคอนเดิม") { app.picture = nil } }
  }

  @ViewBuilder private var projectSection: some View {
    PictureEditor(picture: $projects.picture, crop: $projects.crop, message: "เลือกรูปเริ่มต้นของห้อง") {
      AvatarView(avatar: .initials("AB"), size: PictureEditor<EmptyView>.box, mood: .steady)
    }
    .id(Target.projects)
    note("ใช้กับทุกโปรเจกต์ที่ยังไม่ได้ตั้งรูปเอง ถ้าไม่ใส่จะเป็นตัวย่อของโปรเจกต์")
    if projects.picture != nil { clear("กลับไปใช้ตัวย่อ") { projects.picture = nil } }
  }

  private func note(_ text: String) -> some View {
    Text(text).font(.system(size: 12)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
  }

  private func clear(_ title: String, _ action: @escaping () -> Void) -> some View {
    Button(title, action: action).buttonStyle(PressStyle(look: .outline))
  }

  private func load() {
    let look = store.snapshot.look
    name = look.name == AppLook.standardName ? "" : look.name
    app = (look.picture, look.crop)
    if case .picture(let url, let crop) = store.snapshot.defaultPicture { projects = (url, crop) }
  }

  private func save() {
    let look = AppLook(name: name, picture: app.picture, crop: app.crop)
    let projects = projects
    Task {
      guard await store.setLook(look), await store.setPicture(projects.picture, crop: projects.crop, folder: nil)
      else { return }
      store.route = .home
    }
  }
}

extension AppLook {
  /// The menu bar icon until the owner picks a picture.
  static let symbol = "person.3.fill"
}
