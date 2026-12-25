import AppKit
import CryptoKit
import HuddleCore
import SwiftUI
import UniformTypeIdentifiers

/// Choose a picture from the library, zoom and place it, and give a cut-out its colour. `placeholder` shows what is used
/// without one.
struct PictureEditor<Placeholder: View>: View {
  static var box: CGFloat { 112 }

  @Binding var picture: Picture?
  let store: HuddleStore
  /// Whose picture this is. The colour it has now does not count as taken.
  var session: SessionID?
  @ViewBuilder let placeholder: Placeholder
  /// What was there before a picture from the library was tried on.
  @State private var before: Picture?
  @State private var dragStart: Picture?
  @State private var targeted = false

  /// The colour a cut-out has here, or would get.
  private var tile: TileColor { picture?.tile ?? store.freeTile(for: session) }
  private var artwork: Artwork? { picture.flatMap { PictureCache.artwork(at: $0.url) } }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .top, spacing: 14) {
        preview
        // As high as the preview, so the library below stays where it is when the colours come and go.
        controls.frame(minHeight: Self.box, alignment: .leading)
      }
      LibraryGrid(store: store, tile: tile, chosen: artwork?.digest, choose: use, add: add, remove: remove)
    }
    .contentShape(Rectangle())
    .dropDestination(for: URL.self) { urls, _ in
      let images = urls.filter(isImage)
      add(images)
      return !images.isEmpty
    } isTargeted: { targeted = $0 }
  }

  @ViewBuilder private var preview: some View {
    Group {
      if let picture {
        AvatarView(avatar: .picture(picture), size: Self.box, mood: .working)
          // The view lets the pointer through, so without a shape there is nothing to drag.
          .contentShape(Rectangle())
          .gesture(DragGesture(minimumDistance: 1).onChanged(drag).onEnded { _ in dragStart = nil })
      } else {
        placeholder.frame(width: Self.box, height: Self.box)
      }
    }
    .overlay(RoundedRectangle(cornerRadius: Self.box * 0.24, style: .continuous)
      .strokeBorder(Theme.text, lineWidth: targeted ? 2 : 0))
    .accessibilityElement().accessibilityLabel("ตัวอย่างรูป")
  }

  @ViewBuilder private var controls: some View {
    if picture != nil {
      let zoom = Binding { picture?.crop.zoom ?? 1 } set: { picture?.crop.zoom = $0 }
      VStack(alignment: .leading, spacing: 8) {
        if artwork?.isCutOut == true { TileColors(tile: picture?.tile, choose: paint) }
        Slider(value: zoom, in: 1...4) { Text("ซูม") }.labelsHidden()
        Text("ลากรูปเพื่อจัดตำแหน่ง").font(.system(size: 12)).foregroundStyle(Theme.secondary)
      }
    } else {
      Text("เลือกรูปจากคลัง\nหรือลากไฟล์รูปมาวางที่นี่").font(.system(size: 12)).foregroundStyle(Theme.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func drag(_ value: DragGesture.Value) {
    guard let picture, let artwork else { return }
    let start = dragStart ?? picture
    dragStart = start
    self.picture?.crop = start.dragged(by: value.translation, artwork, box: Self.box)
  }

  private func isImage(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image) == true
  }

  private func use(_ url: URL) {
    if !store.snapshot.library.contains(where: { $0.url == picture?.url }) { before = picture }
    let isCutOut = PictureCache.artwork(at: url)?.isCutOut == true
    picture = Picture(url: url, tile: isCutOut ? tile : nil)
  }

  private func paint(_ color: TileColor) {
    // Without a colour the crop was about the whole file, with one it is about the artwork in it.
    if picture?.tile == nil { picture?.crop = AvatarCrop() }
    picture?.tile = color
  }

  private func add(_ images: [URL]) {
    Task {
      guard let last = await store.addToLibrary(images) else { return }
      await PictureCache.load(last)
      use(last)
    }
  }

  private func remove(_ url: URL) {
    Task {
      // A picture that is gone could not be saved.
      if await store.removeFromLibrary(url), picture?.url == url { picture = before }
    }
  }
}

/// The presets, and the system's colour panel for any other colour.
private struct TileColors: View {
  let tile: TileColor?
  let choose: (TileColor) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 7) { ForEach(TilePalette.presets.prefix(6), id: \.name, content: swatch) }
      HStack(spacing: 7) {
        ForEach(TilePalette.presets.dropFirst(6), id: \.name, content: swatch)
        ColorPicker("สีอื่น", selection: other, supportsOpacity: false).labelsHidden()
      }
    }
    // The panel hides in an app that is not active, and this one never is.
    .onAppear { NSColorPanel.shared.hidesOnDeactivate = false }
    .onDisappear { NSColorPanel.shared.close() }
  }

  private var other: Binding<Color> {
    Binding { Color(nsColor: (tile ?? TilePalette.presets[0].color).nsColor) } set: { TileColor($0).map(choose) }
  }

  private func swatch(_ preset: (name: String, color: TileColor)) -> some View {
    let chosen = preset.color == tile
    return Button { choose(preset.color) } label: {
      Circle().fill(Color(nsColor: preset.color.nsColor))
        .overlay(Circle().strokeBorder(Theme.text.opacity(0.18), lineWidth: 1))
        .overlay(Circle().strokeBorder(Theme.text, lineWidth: chosen ? 2 : 0).padding(-3))
        .frame(width: 22, height: 22)
    }
    .buttonStyle(PressStyle()).help(preset.name).accessibilityLabel(preset.name)
    .accessibilityAddTraits(chosen ? .isSelected : [])
  }
}

/// The pictures to choose from, and a tile that adds more.
private struct LibraryGrid: View {
  static let side: CGFloat = 46

  let store: HuddleStore
  let tile: TileColor
  /// What the editor shows, also when it is a copy that was saved earlier.
  let chosen: SHA256.Digest?
  let choose: (URL) -> Void
  let add: ([URL]) -> Void
  let remove: (URL) -> Void

  var body: some View {
    let pictures = store.snapshot.library
    LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.side, maximum: Self.side), spacing: 8)], alignment: .leading, spacing: 8) {
      ForEach(pictures) { picture in
        LibraryTile(picture: picture, tile: tile, chosen: chosen) { choose(picture.url) }
          .contextMenu { Button("ลบออกจากคลัง", role: .destructive) { remove(picture.url) } }
      }
      Button(action: pick) {
        Image(systemName: "plus").font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.secondary)
          .frame(width: Self.side, height: Self.side)
          .background(Theme.text.opacity(0.08), in: LibraryTile.shape)
      }
      .buttonStyle(LiftStyle()).help("เพิ่มรูปเข้าคลัง").accessibilityLabel("เพิ่มรูปเข้าคลัง")
      .overlay(alignment: .leading) {
        // Alone, a plus does not say what it is for.
        if pictures.isEmpty {
          Text("เพิ่มรูปเข้าคลัง").foregroundStyle(Theme.secondary).fixedSize().offset(x: Self.side + 10)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
    }
  }

  private func pick() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.allowsMultipleSelection = true
    panel.message = "เลือกรูปที่จะเพิ่มเข้าคลัง"
    NSApp.activate()
    if panel.runModal() == .OK { add(panel.urls) }
  }
}

private struct LibraryTile: View {
  static let shape = RoundedRectangle(cornerRadius: LibraryGrid.side * 0.24, style: .continuous)

  let picture: LibraryPicture
  let tile: TileColor
  let chosen: SHA256.Digest?
  let choose: () -> Void
  /// Set once the file was read, whether or not it could be.
  @State private var loaded = false

  var body: some View {
    let artwork = PictureCache.cached(picture.url)
    let isChosen = artwork != nil && artwork?.digest == chosen
    Button(action: choose) {
      if loaded || artwork != nil {
        AvatarView(
          avatar: .picture(Picture(url: picture.url, tile: artwork?.isCutOut == true ? tile : nil)), size: LibraryGrid.side,
          mood: .steady)
      } else {
        Self.shape.fill(Theme.text.opacity(0.08)).frame(width: LibraryGrid.side, height: LibraryGrid.side)
      }
    }
    .buttonStyle(LiftStyle()).help(picture.name).accessibilityLabel(picture.name)
    .accessibilityAddTraits(isChosen ? .isSelected : [])
    .overlay(Self.shape.strokeBorder(Theme.text, lineWidth: isChosen ? 2 : 0).padding(-3).allowsHitTesting(false))
    .task(id: picture.url) {
      await PictureCache.load(picture.url)
      loaded = true
    }
  }
}

/// The picture of one session, which can also be given to its project or to every project without one.
struct PicturePage: View {
  let session: Session
  let store: HuddleStore
  @State private var picture: Picture?
  @State private var owner: PictureOwner

  init(session: Session, store: HuddleStore) {
    self.session = session
    self.store = store
    _owner = State(initialValue: .session(session.id))
  }

  private var projectName: String { URL(filePath: session.projectRoot).lastPathComponent }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("รูปของ \(session.title.showingHiddenInProse)").font(.system(size: 14, weight: .semibold)).lineLimit(2)
      PictureEditor(picture: $picture, store: store, session: session.id) {
        AvatarView(avatar: session.avatar, size: PictureEditor<EmptyView>.box, mood: .working)
      }
      if picture != nil {
        Picker("ใช้กับ", selection: $owner) {
          Text("เฉพาะห้องนี้").tag(PictureOwner.session(session.id))
          Text("ห้องนี้ และห้องอื่นใน \(projectName.showingHiddenInProse) ที่ยังไม่มีรูป").lineLimit(2).tag(PictureOwner.project(session.projectRoot))
          Text("ทุกโปรเจกต์ที่ยังไม่มีรูป").tag(PictureOwner.everyProject)
        }
        .pickerStyle(.radioGroup)
      }
      HStack(spacing: 8) {
        if let owner = session.pictureOwner {
          Button(owner == .session(session.id) ? "เอารูปของห้องนี้ออก" : "เอารูปของโปรเจกต์ออก") {
            Task { if await store.setPicture(nil, for: owner) { store.route = .home } }
          }
          .buttonStyle(PressStyle(look: .outline))
        }
        Button("บันทึก", action: save)
          .buttonStyle(PressStyle(look: .solid, fullWidth: true)).fontWeight(.semibold)
          .disabled(picture == nil).opacity(picture == nil ? 0.45 : 1)
      }
    }
    // A picture from elsewhere is not loaded, or saving would make a copy of it for this session.
    .onAppear { if session.pictureOwner != nil { picture = session.avatar.picture } }
  }

  private func save() {
    guard let picture else { return }
    Task {
      guard await store.setPicture(picture, for: owner) else { return }
      // The session's own picture would hide the one its project just got.
      if case .project = owner, case .session = session.pictureOwner {
        await store.setPicture(nil, for: .session(session.id))
      }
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
  @State private var app: Picture?
  @State private var projects: Picture?

  var body: some View {
    @Bindable var store = store
    VStack(alignment: .leading, spacing: 12) {
      Text("ตั้งค่า").font(.system(size: 14, weight: .semibold))
      Toggle("แสดงเฉพาะห้องที่ทำงานหรือรอคุณ", isOn: $store.onlyActive).toggleStyle(.checkbox)
      DisplayPicker(store: store)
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
      HostSection(store: store)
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
    PictureEditor(picture: $app, store: store) {
      Image(systemName: AppLook.symbol).font(.system(size: 40))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.text.opacity(0.08), in: RoundedRectangle(cornerRadius: 27, style: .continuous))
    }
    .id(Target.app)
    note("ใช้บน menu bar ในหน้าต่าง และเป็นไอคอนใน Finder ส่วนชื่อไฟล์ใน Finder จะเปลี่ยนตอนติดตั้งรอบถัดไป")
    if app != nil { clear("ใช้ไอคอนเดิม") { app = nil } }
  }

  @ViewBuilder private var projectSection: some View {
    PictureEditor(picture: $projects, store: store) {
      AvatarView(avatar: .initials("AB"), size: PictureEditor<EmptyView>.box, mood: .steady)
    }
    .id(Target.projects)
    note("ใช้กับทุกโปรเจกต์ที่ยังไม่ได้ตั้งรูปเอง ถ้าไม่ใส่จะเป็นตัวย่อของโปรเจกต์")
    if projects != nil { clear("กลับไปใช้ตัวย่อ") { projects = nil } }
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
    app = look.picture
    projects = store.snapshot.defaultPicture
  }

  private func save() {
    let look = AppLook(name: name, picture: app)
    let projects = projects
    Task {
      guard await store.setLook(look), await store.setPicture(projects, for: .everyProject) else { return }
      store.route = .home
    }
  }
}

extension AppLook {
  /// The menu bar icon until the owner picks a picture.
  static let symbol = "person.3.fill"
}
