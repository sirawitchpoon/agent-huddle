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
  private let frameView = NSView()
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
    addSubview(frameView)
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
    switch avatar {
    case .picture(let url, let crop):
      guard let image = PictureCache.image(at: url), image.size.width > 0 else {
        return showInitials("?", size: size)
      }
      initials.isHidden = true
      imageView.isHidden = false
      imageView.image = image
      imageView.frame = crop.frame(imageSize: image.size, box: size)
      frameView.layer?.backgroundColor = NSColor(light: 0xF1F2F5, dark: 0x26282D).cgColor(in: self)
      frameView.layer?.borderWidth = 0
    case .initials(let text):
      showInitials(text, size: size)
    }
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
    guard let layer = frameView.layer else { return }
    layer.removeAllAnimations()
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
    layer.add(motion, forKey: "mood")
  }
}

extension NSColor {
  @MainActor fileprivate func cgColor(in view: NSView) -> CGColor {
    var result = cgColor
    view.effectiveAppearance.performAsCurrentDrawingAppearance { result = self.cgColor }
    return result
  }
}

extension AvatarCrop {
  /// Where the whole picture goes so that the crop centre lands in the middle of the box.
  /// Zoom 1 means the shorter side fills the box, so no crop shows an empty edge.
  func frame(imageSize: CGSize, box: CGFloat) -> CGRect {
    let scale = box / min(imageSize.width, imageSize.height) * zoom
    let width = imageSize.width * scale
    let height = imageSize.height * scale
    func origin(_ centre: Double, _ length: CGFloat) -> CGFloat {
      min(0, max(box - length, box / 2 - centre * length))
    }
    return CGRect(x: origin(centerX, width), y: origin(centerY, height), width: width, height: height)
  }
}

extension AppLook {
  /// The owner's picture as a small rounded image, for the menu bar and the Finder. Nil without a picture.
  @MainActor func image(size: CGFloat) -> NSImage? {
    guard let picture, let source = PictureCache.image(at: picture), source.size.width > 0 else { return nil }
    let place = crop.frame(imageSize: source.size, box: size)
    return NSImage(size: CGSize(width: size, height: size), flipped: true) { box in
      NSBezierPath(roundedRect: box, xRadius: size * 0.24, yRadius: size * 0.24).addClip()
      source.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      return true
    }
  }
}

@MainActor enum PictureCache {
  private static let cache = NSCache<NSURL, NSImage>()

  static func image(at url: URL) -> NSImage? {
    if let hit = cache.object(forKey: url as NSURL) { return hit }
    guard let image = NSImage(contentsOf: url) else { return nil }
    cache.setObject(image, forKey: url as NSURL)
    return image
  }
}
