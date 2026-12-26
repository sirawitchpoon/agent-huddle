import AppKit
import HuddleCore
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import AgentHuddleApp

/// AppKit still brings along a QuickDraw type of this name.
typealias Picture = HuddleCore.Picture

/// Pictures made for one test, in a folder that goes with it.
final class ImageFolder: Sendable {
  let url: URL

  init() throws {
    url = FileManager.default.temporaryDirectory.appending(path: "ah-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }
  deinit { try? FileManager.default.removeItem(at: url) }

  /// Clear where `draw` leaves it. Places count from the top left.
  func image(
    _ name: String, _ type: UTType = .png, width: Int = 200, height: Int = 100, frames: Int = 1, draw: (CGContext) -> Void
  ) throws -> URL {
    let context = try #require(CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    draw(context)
    let file = url.appending(path: "\(name).\(type.preferredFilenameExtension!)")
    let target = try #require(CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, frames, nil))
    for _ in 0..<frames { CGImageDestinationAddImage(target, context.makeImage()!, nil) }
    try #require(CGImageDestinationFinalize(target))
    return file
  }

  /// A round mark in one colour, on nothing.
  func mark(_ name: String, _ color: Int = 0x000000) throws -> URL {
    try image(name, width: 100, height: 100) { context in
      context.setFillColor(NSColor(hex: color).cgColor)
      context.fillEllipse(in: CGRect(x: 10, y: 10, width: 80, height: 80))
    }
  }
}

/// Inside `ClickTests`, so that they take turns: drawing needs the main thread, and the clicks count on it.
extension ClickTests {
  @Suite struct ArtworkTests {
    private let folder: ImageFolder
    init() throws { folder = try ImageFolder() }

    private func artwork(_ file: URL) throws -> Artwork { try #require(Artwork(contentsOf: file)) }

    private func fill(_ context: CGContext, _ color: Int, _ area: CGRect, alpha: CGFloat = 1) {
      context.setFillColor(NSColor(hex: color).withAlphaComponent(alpha).cgColor)
      context.fill(area)
    }

    /// The colours in a drawing of 100 x 100, by the place in 0...1 from the top left.
    private func pixels(_ draw: (CGContext) -> Void) throws -> (Double, Double) -> TileColor {
      let context = try #require(CGContext(
        data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      draw(context)
      return { x, y in
        let at = context.data!.assumingMemoryBound(to: UInt8.self) + Int(y * 100) * 400 + Int(x * 100) * 4
        return TileColor(hex: Int(at[0]) << 16 | Int(at[1]) << 8 | Int(at[2]))
      }
    }

    /// As the menu bar and the Finder show it.
    @MainActor private func icon(_ picture: Picture) throws -> (Double, Double) -> TileColor {
      let image = try #require(AppLook(picture: picture).image(size: 100))
      return try pixels { context in
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: 100, height: 100))
        NSGraphicsContext.restoreGraphicsState()
      }
    }

    /// As the list shows it.
    @MainActor private func row(_ picture: Picture) async throws -> (Double, Double) -> TileColor {
      try await row([.picture(picture)])
    }

    /// The last one, in a view that showed the others before.
    @MainActor private func row(_ avatars: [AvatarRef]) async throws -> (Double, Double) -> TileColor {
      let window = FloatingWindow()
      window.keepOutOfTheWay()
      defer { window.orderOut(nil) }
      let view = AvatarNSView()
      window.contentView = view
      window.setFrame(CGRect(x: 0, y: 0, width: 100, height: 100), display: true)
      window.orderFrontRegardless()
      for avatar in avatars { view.show(avatar, size: 100, mood: .steady) }
      try await Task.sleep(for: .seconds(0.3))
      return try pixels { context in
        context.translateBy(x: 0, y: 100)
        context.scaleBy(x: 1, y: -1)
        view.layer?.render(in: context)
      }
    }

    /// The pane is lighter at the top and darker at the bottom, and still the colour it was given.
    private func isPane(_ seen: TileColor, _ tile: TileColor) -> Bool {
      [16, 8, 0].allSatisfy { abs((seen.hex >> $0 & 0xFF) - (tile.hex >> $0 & 0xFF)) <= 40 }
    }

    // MARK: What a picture is

    @Test func aMarkInOneColourIsAOneInkCutOut() throws {
      let mark = try artwork(try folder.image("mark") { context in
        self.fill(context, 0x123456, CGRect(x: 40, y: 10, width: 100, height: 50))
        // Soft edges and shades nobody would call another colour.
        self.fill(context, 0x123456, CGRect(x: 140, y: 10, width: 10, height: 50), alpha: 0.3)
        self.fill(context, 0x18405F, CGRect(x: 60, y: 20, width: 40, height: 20))
      })
      #expect(mark.isCutOut && mark.oneInk)
      #expect(mark.bounds == CGRect(x: 0.2, y: 0.1, width: 0.55, height: 0.5))
    }

    @Test(arguments: [(40, false), (3, false), (0, true)]) func anotherColourMakesItFullColour(accent: Int, oneInk: Bool) throws {
      let mark = try artwork(try folder.image("accent") { context in
        self.fill(context, 0x111111, CGRect(x: 20, y: 20, width: 100, height: 40))
        self.fill(context, 0xFF8800, CGRect(x: 100, y: 20, width: accent, height: 40))
      })
      #expect(mark.isCutOut && mark.oneInk == oneInk)
    }

    @Test func aPhotoAndAnAppIconAreNoCutOuts() throws {
      let photo = try artwork(try folder.image("photo", .jpeg) { self.fill($0, 0x336699, CGRect(x: 0, y: 0, width: 200, height: 100)) })
      let icon = try artwork(try folder.image("icon", width: 100, height: 100) { context in
        context.setFillColor(NSColor(hex: 0x336699).cgColor)
        context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 100, height: 100), cornerWidth: 22, cornerHeight: 22, transform: nil))
        context.fillPath()
      })
      #expect(!photo.isCutOut && !icon.isCutOut)
    }

    /// Taking out a background leaves traces that nobody sees.
    @Test func faintTracesDoNotCount() throws {
      let mark = try artwork(try folder.image("traces") { context in
        self.fill(context, 0xFFFFFF, CGRect(x: 0, y: 0, width: 200, height: 100), alpha: 0.01)
        self.fill(context, 0x111111, CGRect(x: 50, y: 25, width: 100, height: 50))
      })
      #expect(mark.isCutOut && mark.bounds == CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
    }

    @Test func aHugeSourceIsReadSmall() throws {
      let big = try artwork(try folder.image("big", width: 4000, height: 1000) { self.fill($0, 0x000000, CGRect(x: 1000, y: 0, width: 2000, height: 1000)) })
      #expect(big.image.size == CGSize(width: 1024, height: 256) && big.isCutOut && big.oneInk)
      #expect(abs(big.bounds.minX - 0.25) < 0.005 && abs(big.bounds.width - 0.5) < 0.01)
    }

    @Test func aMovingPictureKeepsItsFramesAndColours() throws {
      let moving = try artwork(try folder.image("moving", .gif, frames: 3) { self.fill($0, 0x000000, CGRect(x: 50, y: 25, width: 100, height: 50)) })
      let frames = moving.image.representations.compactMap { ($0 as? NSBitmapImageRep)?.value(forProperty: .frameCount) as? Int }
      #expect(frames == [3])
      #expect(moving.isCutOut && !moving.oneInk && moving.bounds == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test @MainActor func whatIsNoPictureIsNoArtwork() throws {
      let text = folder.url.appending(path: "text.png")
      try "not a picture".write(to: text, atomically: true, encoding: .utf8)
      #expect(PictureCache.artwork(at: text) == nil && PictureCache.artwork(at: folder.url.appending(path: "gone.png")) == nil)
    }

    @Test @MainActor func aFileThatWasReplacedIsReadAgain() throws {
      let file = try folder.mark("same name")
      #expect(PictureCache.artwork(at: file)?.isCutOut == true)
      _ = try folder.image("same name") { self.fill($0, 0x336699, CGRect(x: 0, y: 0, width: 200, height: 100)) }
      #expect(PictureCache.artwork(at: file)?.isCutOut == false)
    }

    // MARK: On a tile

    @Test(arguments: [(0x111827, 0xFFFFFF), (0x2563EB, 0xFFFFFF), (0xF1F2F5, 0x0B0B0D), (0xF59E0B, 0x0B0B0D)])
    @MainActor func oneInkIsDrawnInTheInkThatReadsBest(tile: Int, ink: Int) throws {
      let pixel = try icon(Picture(url: try folder.mark("mark", 0x808080), tile: TileColor(hex: tile)))
      #expect(pixel(0.5, 0.5) == TileColor(hex: ink))
      #expect(isPane(pixel(0.5, 0.1), TileColor(hex: tile)))
    }

    @Test @MainActor func fullColourKeepsItsColours() throws {
      let file = try folder.image("two", width: 100, height: 100) { context in
        self.fill(context, 0x00AA55, CGRect(x: 20, y: 20, width: 30, height: 60))
        self.fill(context, 0xFFCC00, CGRect(x: 50, y: 20, width: 30, height: 60))
      }
      let pixel = try icon(Picture(url: file, tile: TileColor(hex: 0x111827)))
      #expect(pixel(0.4, 0.5) == TileColor(hex: 0x00AA55) && pixel(0.6, 0.5) == TileColor(hex: 0xFFCC00))
    }

    /// Clear edges in the file must not push the artwork out of the middle.
    @Test @MainActor func artworkLiesInTheMiddleOfItsTile() throws {
      let file = try folder.image("aside", width: 400, height: 400) { self.fill($0, 0x000000, CGRect(x: 300, y: 300, width: 50, height: 50)) }
      let tile = TileColor(hex: 0x111827)
      let pixel = try icon(Picture(url: file, tile: tile))
      // A square of one ink is half as wide as the tile.
      for (x, y) in [(0.3, 0.3), (0.7, 0.3), (0.3, 0.7), (0.7, 0.7)] { #expect(pixel(x, y) == .lightInk) }
      for (x, y) in [(0.2, 0.5), (0.8, 0.5), (0.5, 0.2), (0.5, 0.8)] { #expect(isPane(pixel(x, y), tile)) }
    }

    /// The tail of a J makes the picture taller, and centred by its bounds the letters would sit too high.
    @Test func aTailDoesNotPushAMarkUp() throws {
      let file = try folder.image("tail", width: 200, height: 200) { context in
        self.fill(context, 0x000000, CGRect(x: 20, y: 40, width: 160, height: 60))
        self.fill(context, 0x000000, CGRect(x: 90, y: 100, width: 20, height: 30))
      }
      let artwork = try artwork(file)
      let place = Picture(url: file, tile: TileColor(hex: 0x111827)).frame(of: artwork, box: 100)
      let letters = place.minY + 70 / 200 * place.height
      let bounds = place.minY + 85 / 200 * place.height
      #expect(abs(letters - 50) < abs(bounds - 50) && letters < 50 && bounds > 50)
      // Without a colour the file is shown as it is.
      #expect(Picture(url: file).frame(of: artwork, box: 100) == CGRect(x: 0, y: 0, width: 100, height: 100))
    }

    @Test(arguments: [0x2563EB, 0x111827, 0xF59E0B]) @MainActor func lightFallsOnTheTileFromAbove(hex: Int) async throws {
      let picture = Picture(url: try folder.mark("mark"), tile: TileColor(hex: hex))
      func brightness(_ color: TileColor) -> Int { (color.hex >> 16) + (color.hex >> 8 & 0xFF) + (color.hex & 0xFF) }
      for pixel in [try icon(picture), try await row(picture)] {
        #expect(brightness(pixel(0.5, 0.08)) > brightness(pixel(0.5, 0.92)) + 20)
        #expect(isPane(pixel(0.5, 0.08), TileColor(hex: hex)) && isPane(pixel(0.5, 0.92), TileColor(hex: hex)))
      }
    }

    /// A picture that takes the place of a tile must not keep its pane or its shadow.
    @Test @MainActor func nothingOfATileIsLeftBehind() async throws {
      let mark = try folder.mark("mark", 0x00AA55)
      let tile = AvatarRef.picture(Picture(url: mark, tile: TileColor(hex: 0x2563EB)))
      for avatar in [AvatarRef.picture(Picture(url: mark)), .initials("AH")] {
        let (reused, fresh) = (try await row([tile, avatar]), try await row([avatar]))
        let places = (0..<400).map { (Double($0 % 20) / 20, Double($0 / 20) / 20) }
        #expect(places.allSatisfy { reused($0.0, $0.1) == fresh($0.0, $0.1) })
      }
    }

    @Test @MainActor func withoutAColourTheWholeFileIsShownAsBefore() throws {
      let file = try folder.image("aside", width: 400, height: 400) { self.fill($0, 0x00AA55, CGRect(x: 0, y: 0, width: 200, height: 200)) }
      let pixel = try icon(Picture(url: file))
      #expect(pixel(0.45, 0.45) == TileColor(hex: 0x00AA55))
      #expect(try #require(PictureCache.artwork(at: file)).image(on: nil) === PictureCache.artwork(at: file)?.image)
    }

    /// Four colours, one in each corner of the artwork, and the artwork itself in a corner of the file.
    @Test(arguments: [nil, TileColor(hex: 0x111827)]) @MainActor func theListAndTheMenuBarShowTheSame(tile: TileColor?) async throws {
      let colours = [0x00AA55, 0xFFCC00, 0x3366FF, 0xFFFFFF]
      let file = try folder.image("corners", width: 200, height: 400) { context in
        for (index, colour) in colours.enumerated() {
          let place = CGPoint(x: 20 + 60 * (index % 2), y: 240 + 60 * (index / 2))
          self.fill(context, colour, CGRect(origin: place, size: CGSize(width: 60, height: 60)))
        }
      }
      // The lower half of the file, and the middle of the tile.
      let picture = Picture(url: file, crop: AvatarCrop(centerY: tile == nil ? 0.25 : 0.5), tile: tile)
      let (row, icon) = (try await row(picture), try icon(picture))
      let corners = tile == nil ? [(0.25, 0.35), (0.55, 0.35), (0.25, 0.65), (0.55, 0.65)] : [(0.3, 0.3), (0.7, 0.3), (0.3, 0.7), (0.7, 0.7)]
      for ((x, y), colour) in zip(corners, colours) {
        #expect(icon(x, y) == TileColor(hex: colour) && row(x, y) == TileColor(hex: colour), "\(x) \(y)")
      }
    }

    @Test(arguments: [nil, TileColor(hex: 0x111827)]) func aDraggedPictureFollowsThePointer(tile: TileColor?) throws {
      let file = try folder.image("tall", width: 300, height: 600) { self.fill($0, 0x000000, CGRect(x: 30, y: 60, width: 200, height: 400)) }
      let artwork = try artwork(file)
      var picture = Picture(url: file, crop: AvatarCrop(zoom: 2), tile: tile)
      let before = picture.frame(of: artwork, box: 100)
      picture.crop = picture.dragged(by: CGSize(width: 10, height: -5), artwork, box: 100)
      let after = picture.frame(of: artwork, box: 100)
      #expect(abs(after.minX - before.minX - 10) < 0.01 && abs(after.minY - before.minY + 5) < 0.01)
    }

    @Test func aWordmarkAndASquareMarkLookEquallyLarge() {
      func size(_ width: CGFloat, _ height: CGFloat, oneInk: Bool = true) -> CGSize {
        TileFit.size(of: CGSize(width: width, height: height), oneInk: oneInk, box: 100)
      }
      let (square, wide) = (size(300, 300), size(170, 100))
      #expect(abs(square.width * square.height - wide.width * wide.height) < 1)
      #expect(abs(wide.width / wide.height - 1.7) < 0.001)
      // The longest side has a limit, so a very wide mark is smaller.
      for shape in [size(1000, 100), size(100, 1000), size(300, 100, oneInk: false)] {
        #expect(abs(max(shape.width, shape.height) - TileFit.longest * 100) < 0.001)
      }
      #expect(size(300, 300, oneInk: false).width > square.width)
    }

    @Test func artworkZoomsFromItsFittedSizeAndStaysInSight() throws {
      let file = try folder.mark("mark")
      let artwork = try artwork(file)
      var picture = Picture(url: file, tile: TileColor(hex: 0x111827))
      let fitted = picture.frame(of: artwork, box: 100)
      picture.crop.zoom = 2
      #expect(abs(picture.frame(of: artwork, box: 100).width - 2 * fitted.width) < 0.01)
      picture.crop = picture.dragged(by: CGSize(width: 1000, height: 1000), artwork, box: 100)
      #expect(picture.crop.centerX == 0 && picture.crop.centerY == 1)
    }

    // MARK: The colours on offer

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua]) func noPresetReadsAsRed(look: NSAppearance.Name) throws {
      var alert = NSColor.black
      try #require(NSAppearance(named: look)).performAsCurrentDrawingAppearance {
        alert = NSColor(cgColor: NSColor(Theme.alert).cgColor)!
      }
      let red = try #require(alert.usingColorSpace(.sRGB)).hueComponent
      for (name, color) in TilePalette.presets {
        let away = abs(color.nsColor.hueComponent - red)
        #expect(min(away, 1 - away) * 360 > 30, "\(name)")
      }
    }

    @Test func theFirstFreePresetIsOffered() {
      let colors = TilePalette.presets.map(\.color)
      #expect(TilePalette.free(besides: []) == colors[0])
      #expect(TilePalette.free(besides: [colors[0], colors[2], TileColor(hex: 0x123456)]) == colors[1])
      // All taken: the one that shows least often.
      #expect(TilePalette.free(besides: colors + colors.filter { $0 != colors[3] }) == colors[3])
    }
  }
}
