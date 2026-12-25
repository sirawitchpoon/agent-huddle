import AppKit
import HuddleCore
import SwiftUI

/// What the picture is doing. Motion runs on the layer, so an always-on widget costs no CPU for it.
enum Mood { case still, steady, working, waiting }

struct AvatarView: NSViewRepresentable {
  let avatar: AvatarRef
  let size: CGFloat
  var mood: Mood = .still

  func makeNSView(context: Context) -> AvatarNSView { AvatarNSView() }

  func updateNSView(_ view: AvatarNSView, context: Context) {
    view.show(avatar, size: size, mood: mood)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: AvatarNSView, context: Context) -> CGSize? {
    CGSize(width: size, height: size)
  }
}

final class AvatarNSView: NSView {
  /// The shadow of a tile. `frameView` cuts off all that lies outside of it.
  private let ground = CALayer()
  private let frameView = NSView()
  private let pane = CALayer()
  private let imageView = NSImageView()
  private let initials = CATextLayer()
  private var shown: (avatar: AvatarRef, size: CGFloat)?
  private var mood: Mood?

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = false
    frameView.wantsLayer = true
    frameView.layer?.masksToBounds = true
    frameView.layer?.cornerCurve = .continuous
    imageView.imageScaling = .scaleAxesIndependently
    imageView.animates = true
    initials.alignmentMode = .center
    initials.isWrapped = false
    ground.shadowColor = .black
    layer?.addSublayer(ground)
    addSubview(frameView)
    frameView.layer?.addSublayer(pane)
    imageView.wantsLayer = true
    imageView.layer?.masksToBounds = false
    imageView.layer?.shadowColor = .black
    frameView.addSubview(imageView)
    frameView.layer?.addSublayer(initials)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  func show(_ avatar: AvatarRef, size: CGFloat, mood: Mood) {
    if shown?.avatar != avatar || shown?.size != size {
      shown = (avatar, size)
      frameView.frame = CGRect(x: 0, y: 0, width: size, height: size)
      frameView.layer?.cornerRadius = size * 0.24
      layoutContent(avatar, size: size)
    }
    if self.mood != mood {
      self.mood = mood
      alphaValue = mood == .still ? 0.55 : 1
      imageView.animates = mood != .still
      startMotion()
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // Layers drop their animations when they leave the window.
    if window != nil { startMotion() }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    if let shown { layoutContent(shown.avatar, size: shown.size) }
  }

  private func layoutContent(_ avatar: AvatarRef, size: CGFloat) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    layoutTile(avatar.picture?.tile, size: size)
    switch avatar {
    case .picture(let picture):
      guard let artwork = PictureCache.artwork(at: picture.url) else { return showInitials("?", size: size) }
      initials.isHidden = true
      imageView.isHidden = false
      imageView.image = artwork.image(on: picture.tile)
      var place = picture.frame(of: artwork, box: size)
      place.origin.y = size - place.maxY  // This view counts from the top, `frameView` from the bottom.
      imageView.frame = place
      frameView.layer?.backgroundColor = NSColor(light: 0xF1F2F5, dark: 0x26282D).cgColor(in: self)
      frameView.layer?.borderWidth = 0
    case .initials(let text):
      showInitials(text, size: size)
    }
  }

  private func layoutTile(_ tile: TileColor?, size: CGFloat) {
    let box = CGRect(x: 0, y: 0, width: size, height: size)
    pane.frame = box
    pane.contents = tile.flatMap { TilePane.image($0, size: size) }
    ground.frame = box
    ground.shadowPath = TilePane.outline(box)
    // The shadow counts from the bottom in a view of AppKit's own, and from the top in this one.
    func cast(_ layer: CALayer?, _ shadow: (alpha: CGFloat, radius: CGFloat, drop: CGFloat), down: CGFloat) {
      layer?.shadowOpacity = tile == nil ? 0 : Float(shadow.alpha)
      layer?.shadowRadius = shadow.radius
      layer?.shadowOffset = CGSize(width: 0, height: down * shadow.drop)
    }
    cast(ground, TilePane.ground(size: size), down: 1)
    if let tile { cast(imageView.layer, TilePane.lift(tile, size: size), down: -1) } else { imageView.layer?.shadowOpacity = 0 }
  }

  private func showInitials(_ text: String, size: CGFloat) {
    imageView.isHidden = true
    imageView.image = nil
    initials.isHidden = false
    // Half the projects get black on white, so neighbours without a picture still differ.
    let inverted = text.unicodeScalars.reduce(0) { $0 + Int($1.value) } % 2 == 0
    let ink = NSColor(hex: 0x0B0B0D)
    frameView.layer?.backgroundColor = (inverted ? NSColor.white : ink).cgColor
    frameView.layer?.borderColor = (inverted ? ink : NSColor(light: 0x0B0B0D, dark: 0x6B6E77)).cgColor(in: self)
    frameView.layer?.borderWidth = max(1, size / 40)
    let font = NSFont.systemFont(ofSize: size * 0.56, weight: .black, width: .condensed)
    initials.string = NSAttributedString(
      string: text, attributes: [.font: font, .foregroundColor: inverted ? ink : NSColor.white])
    initials.contentsScale = window?.backingScaleFactor ?? 2
    let height = font.ascender - font.descender
    initials.frame = CGRect(x: 0, y: (size - height) / 2, width: size, height: height)
  }

  private func startMotion() {
    let layers = [ground, frameView.layer].compactMap(\.self)
    layers.forEach { $0.removeAllAnimations() }
    guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
    let motion = CAKeyframeAnimation(keyPath: "transform.translation.y")
    motion.repeatCount = .infinity
    switch mood {
    case .working:
      motion.values = [0, -2, 0]
      motion.duration = 4.4
      motion.calculationMode = .cubic
    case .waiting:
      motion.values = [0, 0, -6, 0, -3, 0, 0]
      motion.keyTimes = [0, 0.7, 0.77, 0.84, 0.89, 0.94, 1]
      motion.duration = 3.2
    case .still, .steady, nil:
      return
    }
    layers.forEach { $0.add(motion, forKey: "mood") }
  }
}

extension NSColor {
  @MainActor fileprivate func cgColor(in view: NSView) -> CGColor {
    var result = cgColor
    view.effectiveAppearance.performAsCurrentDrawingAppearance { result = self.cgColor }
    return result
  }
}
