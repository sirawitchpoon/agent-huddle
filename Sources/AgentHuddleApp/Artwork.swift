import AppKit
import CryptoKit
import HuddleCore
import ImageIO
import UniformTypeIdentifiers

/// AppKit still brings along a QuickDraw type of this name.
typealias Picture = HuddleCore.Picture

/// A picture ready to draw, and what its pixels say about it. Nothing of this is stored.
final class Artwork: Sendable {
  /// Sources can be 8000 pixels wide, and no frame shows more than this.
  static let longestSide = 1024

  let image: NSImage
  /// Clear enough around the edges for a colour to show behind it.
  let isCutOut: Bool
  /// The part that is not clear, in 0...1 from the top left.
  let bounds: CGRect
  /// How far the middle of what one sees lies from the middle of `bounds`, as parts of it. The tail of a J pulls the
  /// bounds down, but not the eye.
  let lean: CGPoint
  /// All of it has nearly the same colour, so another colour may take its place.
  let oneInk: Bool
  /// Tells whether two files hold the same picture.
  let digest: SHA256.Digest
  fileprivate let modified: Date?
  /// Drawn once per ink.
  @MainActor private var inked: [TileColor: NSImage] = [:]

  init?(contentsOf url: URL) {
    modified = Self.modified(url)
    guard let data = try? Data(contentsOf: url), let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    digest = SHA256.hash(data: data)
    let frames = CGImageSourceGetCount(source)
    let moves = frames > 1 && CGImageSourceGetType(source) as String? == UTType.gif.identifier
    // An icon file holds several sizes, and the first need not be the largest.
    let best = moves ? 0 : (0..<frames).max { Self.width(source, $0) < Self.width(source, $1) } ?? 0
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: Self.longestSide, kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let still = CGImageSourceCreateThumbnailAtIndex(source, best, options as CFDictionary) else { return nil }
    let pixels = Pixels(still)
    isCutOut = pixels.isCutOut
    // A moving picture keeps its frame and its colours: only its first frame was looked at.
    bounds = moves ? CGRect(x: 0, y: 0, width: 1, height: 1) : pixels.bounds
    lean = moves ? .zero : pixels.lean
    oneInk = !moves && pixels.oneInk
    guard let image = moves ? NSImage(data: data) : NSImage(cgImage: still, size: .zero), image.size.width > 0 else { return nil }
    self.image = image
  }

  private static func width(_ source: CGImageSource, _ index: Int) -> Int {
    (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyPixelWidth] as? Int ?? 0
  }

  fileprivate static func modified(_ url: URL) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
  }

  /// One-ink artwork in the ink that reads best on the tile, any other picture as it is.
  @MainActor func image(on tile: TileColor?) -> NSImage {
    guard oneInk, let ink = tile?.ink else { return image }
    if let done = inked[ink] { return done }
    let size = image.size
    guard let context = CGContext.bitmap(width: Int(size.width), height: Int(size.height)),
      let shape = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    else { return image }
    let area = CGRect(origin: .zero, size: size)
    context.draw(shape, in: area)
    context.setBlendMode(.sourceIn)
    context.setFillColor(ink.nsColor.cgColor)
    context.fill(area)
    guard let result = context.makeImage() else { return image }
    let done = NSImage(cgImage: result, size: size)
    inked[ink] = done
    return done
  }
}

/// What can be read off the pixels of a picture.
private struct Pixels {
  /// So little that nobody sees it: traces that are left when a background is taken out.
  private static let clearBelow: UInt8 = 8
  private static let solidFrom: UInt8 = 128
  /// The rounded corners of an app icon are 4 % and must not count.
  private static let cutOutShare = 0.1
  /// How far a channel may be from the average of an ink (0...255), and how many pixels may be further away.
  private static let inkSpread = 24.0
  private static let strayShare = 0.01
  /// How much of the way to its centre of gravity artwork moves, and the furthest it goes, so it never nears the edge.
  private static let (follow, furthest) = (0.7, 0.15)

  var isCutOut = false
  var bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
  var lean = CGPoint.zero
  var oneInk = false

  init(_ image: CGImage) {
    let (width, height) = (image.width, image.height)
    guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo),
      let context = CGContext.bitmap(width: width, height: height)
    else { return }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let data = context.data else { return }
    let row = context.bytesPerRow
    let bytes = UnsafeRawBufferPointer(start: data, count: row * height)

    var clear = 0
    var (left, right, top, bottom) = (width, -1, height, -1)
    var sum = SIMD3<Double>.zero
    var solid = 0
    /// Every pixel counts by how solid it is.
    var (weight, across, down) = (0.0, 0.0, 0.0)
    /// The colour without the alpha that the bitmap has multiplied in.
    func color(_ at: Int) -> SIMD3<Double> {
      SIMD3(Double(bytes[at]), Double(bytes[at + 1]), Double(bytes[at + 2])) * (255 / Double(bytes[at + 3]))
    }
    for y in 0..<height {
      for x in 0..<width {
        let at = y * row + x * 4
        let alpha = bytes[at + 3]
        if alpha < Self.clearBelow {
          clear += 1
          continue
        }
        (left, right, top, bottom) = (min(left, x), max(right, x), min(top, y), max(bottom, y))
        weight += Double(alpha)
        across += Double(alpha) * (Double(x) + 0.5)
        down += Double(alpha) * (Double(y) + 0.5)
        if alpha >= Self.solidFrom {
          sum += color(at)
          solid += 1
        }
      }
    }
    isCutOut = Double(clear) >= Self.cutOutShare * Double(width * height)
    guard isCutOut, right >= 0 else { return }
    bounds = CGRect(
      x: CGFloat(left) / CGFloat(width), y: CGFloat(top) / CGFloat(height),
      width: CGFloat(right - left + 1) / CGFloat(width), height: CGFloat(bottom - top + 1) / CGFloat(height))

    func leaning(_ centre: Double, _ from: Int, _ to: Int) -> Double {
      let away = (centre - Double(from)) / Double(to - from + 1) - 0.5
      return min(max(away * Self.follow, -Self.furthest), Self.furthest)
    }
    lean = CGPoint(x: leaning(across / weight, left, right), y: leaning(down / weight, top, bottom))

    let average = sum / Double(solid)
    var stray = 0
    for y in top...bottom {
      for x in left...right where bytes[y * row + x * 4 + 3] >= Self.solidFrom {
        let away = color(y * row + x * 4) - average
        if max(away.max(), -away.min()) > Self.inkSpread { stray += 1 }
      }
    }
    oneInk = solid > 0 && Double(stray) <= Self.strayShare * Double(solid)
  }
}

extension CGContext {
  /// Eight bits per channel in sRGB, the first row at the top.
  static func bitmap(width: Int, height: Int) -> CGContext? {
    CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  }
}

@MainActor enum PictureCache {
  private static let cache = NSCache<NSURL, Artwork>()

  /// A file that was replaced under the same name is read again.
  static func cached(_ url: URL) -> Artwork? {
    guard let hit = cache.object(forKey: url as NSURL) else { return nil }
    let modified = Artwork.modified(url)
    return modified == nil || modified == hit.modified ? hit : nil
  }

  static func artwork(at url: URL) -> Artwork? { cached(url) ?? keep(Artwork(contentsOf: url), url) }

  /// Large sources take a tenth of a second each, which is too long for the main thread when a whole library shows.
  @discardableResult
  static func load(_ url: URL) async -> Artwork? {
    if let hit = cached(url) { return hit }
    return keep(await Task.detached(priority: .userInitiated) { Artwork(contentsOf: url) }.value, url)
  }

  private static func keep(_ artwork: Artwork?, _ url: URL) -> Artwork? {
    if let artwork { cache.setObject(artwork, forKey: url as NSURL) }
    return artwork
  }
}

// MARK: Where a picture lies in its square frame

/// How large artwork is on a tile, as parts of the tile's side. A wide wordmark and a square mark look equally large when
/// they cover the same area, so the square root of the area is what counts, up to a longest side.
enum TileFit {
  static let oneInk: CGFloat = 0.50
  static let fullColour: CGFloat = 0.66
  static let longest: CGFloat = 0.74

  static func size(of artwork: CGSize, oneInk: Bool, box: CGFloat) -> CGSize {
    let even = (oneInk ? Self.oneInk : fullColour) / (artwork.width * artwork.height).squareRoot()
    let scale = min(even, longest / max(artwork.width, artwork.height)) * box
    return CGSize(width: artwork.width * scale, height: artwork.height * scale)
  }
}

extension Picture {
  /// Where the whole picture goes in a box, counted from the top left. The crop is about all of a photo, and on a tile
  /// about the artwork alone, so clear edges in the file do not push it aside.
  func frame(of artwork: Artwork, box: CGFloat) -> CGRect {
    let image = artwork.image.size
    let part = part(of: artwork)
    let trimmed = CGSize(width: image.width * part.width, height: image.height * part.height)
    // The shorter side of a photo fills the box, so no crop shows an empty edge.
    let unzoomed = tile == nil
      ? box / min(trimmed.width, trimmed.height)
      : TileFit.size(of: trimmed, oneInk: artwork.oneInk, box: box).width / trimmed.width
    let (width, height) = (image.width * unzoomed * crop.zoom, image.height * unzoomed * crop.zoom)
    let lean = tile == nil ? .zero : artwork.lean
    var x = box / 2 - (part.minX + (crop.centerX + lean.x) * part.width) * width
    var y = box / 2 - (part.minY + (1 - crop.centerY + lean.y) * part.height) * height
    if tile == nil { (x, y) = (min(0, max(box - width, x)), min(0, max(box - height, y))) }
    return CGRect(x: x, y: y, width: width, height: height)
  }

  private func part(of artwork: Artwork) -> CGRect {
    tile == nil ? CGRect(x: 0, y: 0, width: 1, height: 1) : artwork.bounds
  }

  /// The crop after the picture was dragged in a box, by a distance that counts down and to the right.
  func dragged(by distance: CGSize, _ artwork: Artwork, box: CGFloat) -> AvatarCrop {
    let whole = frame(of: artwork, box: box).size
    let part = part(of: artwork)
    func moved(_ centre: Double, by distance: CGFloat, length: CGFloat) -> Double {
      // A photo has to fill its frame. On a tile the middle only has to stay on the artwork.
      let margin = tile == nil ? box / 2 / length : 0
      return min(1 - margin, max(margin, centre - distance / length))
    }
    var moving = crop
    moving.centerX = moved(crop.centerX, by: distance.width, length: whole.width * part.width)
    moving.centerY = moved(crop.centerY, by: -distance.height, length: whole.height * part.height)
    return moving
  }
}

extension AppLook {
  /// The owner's picture as a small rounded image, for the menu bar and the Finder. Nil without a picture.
  @MainActor func image(size: CGFloat) -> NSImage? {
    guard let picture, let artwork = PictureCache.artwork(at: picture.url) else { return nil }
    let source = artwork.image(on: picture.tile)
    let place = picture.frame(of: artwork, box: size)
    return NSImage(size: CGSize(width: size, height: size), flipped: true) { box in
      NSBezierPath(roundedRect: box, xRadius: size * 0.24, yRadius: size * 0.24).addClip()
      if let tile = picture.tile, let context = NSGraphicsContext.current?.cgContext {
        TilePane.draw(tile, size: size, in: context)
        let lift = TilePane.lift(tile, size: size)
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(lift.alpha)
        shadow.shadowBlurRadius = 2 * lift.radius
        shadow.shadowOffset = CGSize(width: 0, height: -lift.drop)
        shadow.set()
      }
      source.draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      return true
    }
  }
}
