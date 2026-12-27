import HuddleCore
import SwiftUI

/// The control room is a room at sea at night, whatever the Mac looks like. Light means that something happens there.
enum Night {
  static let sky = [Color(hex: 0x080D19), Color(hex: 0x0C1A2E), Color(hex: 0x0E2237)]
  static let card = Color(hex: 0x121C30)
  static let bar = Color(hex: 0x0D1526)
  static let code = Color(hex: 0x0A101D)
  static let text = Color(hex: 0xEDF2FB)
  static let quiet = Color(hex: 0xA9B6CE)
  static let line = Color.white.opacity(0.11)
  static let alert = Color(hex: 0xFF5A74)
  static let alertText = Color(hex: 0xFF8DA0)
  static let trouble = Color(hex: 0xF2B84B)
  static let work = Color(hex: 0xDDF0FF)
}

extension Color {
  fileprivate init(hex: Int) { self.init(nsColor: NSColor(hex: hex)) }
}

/// How somebody shows on the chart. A head and a member differ in what can be known about them, not in how they look.
enum PersonLook: Equatable {
  case waiting, working, quiet, broken, done, idle, notOpen, unknown

  init(_ state: MemberState) {
    self = switch state {
    case .working: .working
    case .quiet: .quiet
    case .broken: .broken
    case .done: .done
    case .idle: .idle
    case .unknown: .unknown
    }
  }

  init(head: Session?) {
    self = switch head?.state {
    case nil, .gone: .notOpen
    case .needsAnswer, .waiting: .waiting
    case .working: .working
    case .failed: .broken
    case .idle, .done: .idle
    }
  }

  var word: String {
    switch self {
    case .waiting: "รอคุณ"
    case .working: "ทำงาน"
    case .quiet: "เงียบ"
    case .broken: "พัง"
    case .done: "เสร็จ"
    case .idle: "ว่าง"
    case .notOpen: "ยังไม่เปิดห้อง"
    case .unknown: "ไม่รู้"
    }
  }

  var isBright: Bool { self == .waiting || self == .working }
  var isDim: Bool { self == .idle || self == .notOpen || self == .unknown }

  var weight: StarChart.Weight {
    switch self {
    case .waiting, .broken: .trouble
    case .working, .quiet, .unknown: .atWork
    case .done: .news
    case .idle, .notOpen: .resting
    }
  }
}

extension ControlRoom.Member {
  var look: PersonLook { PersonLook(state) }
  /// Claude knows members by a word in small letters.
  var name: String {
    // What Claude calls somebody in a workflow who was given no name.
    if id == "workflow-subagent" { return "ผู้ช่วยชั่วคราว" }
    return id.showingHiddenInProse.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
  }

  func words(at now: Date) -> String {
    if case .quiet(let since) = state { "เงียบ \(span(from: since, to: now))" } else { look.word }
  }

  /// Since when it is done, or broken.
  var endedAt: Date? {
    switch state {
    case .broken(let at), .done(let at): at
    default: nil
    }
  }

  func help(at now: Date) -> String {
    let when = endedAt.map { "เมื่อ \(span(from: $0, to: now))ก่อน" }
    return [[name, words(at: now), when].compactMap(\.self).joined(separator: " "), task.map { "งาน: \($0)" }, role]
      .compactMap(\.self).joined(separator: "\n")
  }
}

/// How long that is, in one unit.
func span(from start: Date, to end: Date) -> String {
  let seconds = min(max(0, end.timeIntervalSince(start)), 86400 * 9999)
  return switch seconds {
  case ..<60: "ไม่ถึงนาที"
  case ..<3600: "\(Int(seconds / 60)) นาที"
  case ..<86400: "\(Int(seconds / 3600)) ชั่วโมง"
  default: "\(Int(seconds / 86400)) วัน"
  }
}

func clock(_ date: Date) -> String { date.formatted(Date.FormatStyle(locale: Locale(identifier: "en_GB")).hour().minute()) }

/// The owner's picture of somebody, or a small constellation drawn from the name, in a ring that tells the state.
struct PersonMark: View {
  let name: String
  /// Its date is part of it, so that another picture under the same name shows.
  let picture: ControlRoom.Portrait?
  var color: String? = nil
  let look: PersonLook
  /// What shows is no longer known to be true, so nothing shines.
  let isPast: Bool
  let size: CGFloat
  /// Read away from the main thread, because a dozen large pictures would hold up the floating window as well.
  @State private var loaded: Artwork?

  var body: some View {
    ZStack {
      Circle().fill(Color(hex: 0x111B30))
      face
      ring
    }
    .frame(width: size, height: size)
    .shadow(color: glow, radius: size * 0.2)
    .overlay(alignment: look == .waiting ? .topTrailing : .bottomTrailing) { badge }
    .accessibilityHidden(true)
    .task(id: picture) {
      if let picture { loaded = await PictureCache.load(picture.url) } else { loaded = nil }
    }
  }

  private var isDim: Bool { isPast || look.isDim }

  @ViewBuilder private var face: some View {
    if let picture, let artwork = PictureCache.cached(picture.url) ?? loaded {
      Image(nsImage: artwork.image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
        // Inside the ring, which would get lost on light hair.
        .frame(width: size * 0.85, height: size * 0.85).clipShape(Circle())
        .saturation(isPast ? 0.25 : 1).opacity(isDim ? 0.6 : 1)
    } else {
      Canvas { context, box in
        let sign = Sign(name)
        let ink = isPast ? Color(hex: 0x8290AB) : Color(hex: Sign.ink(color, name))
        func at(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * box.width, y: point.y * box.height) }
        var lines = Path()
        for (from, to) in sign.lines {
          lines.move(to: at(sign.stars[from]))
          lines.addLine(to: at(sign.stars[to]))
        }
        context.stroke(lines, with: .color(ink.opacity(isDim ? 0.45 : 0.85)), lineWidth: box.width * 0.03)
        for (index, star) in sign.stars.enumerated() {
          let radius = box.width * (index == sign.brightest ? 0.08 : 0.048)
          let spot = CGRect(origin: at(star), size: .zero).insetBy(dx: -radius, dy: -radius)
          context.fill(Path(ellipseIn: spot), with: .color(ink.opacity(isDim ? 0.6 : 1)))
        }
      }
    }
  }

  private var ring: some View {
    let (color, width, dash): (Color, CGFloat, [CGFloat]) =
      if isPast { (.white.opacity(0.3), 0.025, [0.05, 0.07]) } else {
        switch look {
        case .waiting: (Night.alert, 0.07, [])
        case .working: (Night.work, 0.04, [])
        case .quiet: (Night.work.opacity(0.6), 0.03, [])
        case .broken: (Night.trouble, 0.05, [0.3, 0.18])
        case .done: (.white.opacity(0.5), 0.025, [])
        case .idle: (.white.opacity(0.2), 0.025, [])
        case .notOpen, .unknown: (.white.opacity(0.3), 0.025, [0.05, 0.07])
        }
      }
    return Circle().inset(by: size * 0.04)
      .stroke(color, style: StrokeStyle(lineWidth: size * width, lineCap: .round, dash: dash.map { $0 * size }))
  }

  private var glow: Color {
    if isPast || !look.isBright { return .clear }
    return look == .waiting ? Color(hex: 0xFF4664).opacity(0.85) : Color(hex: 0xAADCFF).opacity(0.75)
  }

  /// A shape as well as a colour, for whoever cannot tell the colours apart.
  private var mark: (symbol: String, ink: Color, ground: Color)? {
    switch look {
    case .waiting: ("exclamationmark", .white, Color(hex: 0xD80029))
    case .broken: ("xmark", Color(hex: 0x1A1304), Night.trouble)
    case .done: ("checkmark", Night.code, Night.text)
    case .quiet: ("clock", Night.code, Night.quiet)
    case .working, .idle, .notOpen, .unknown: nil
    }
  }

  @ViewBuilder private var badge: some View {
    if !isPast, let mark {
      Image(systemName: mark.symbol).font(.system(size: size * 0.19, weight: .black)).foregroundStyle(mark.ink)
        .frame(width: size * 0.34, height: size * 0.34).background(mark.ground, in: Circle())
        .offset(x: size * 0.02, y: look == .waiting ? -size * 0.02 : size * 0.02)
    }
  }
}

/// Six stars and the lines between them. The same name always gives the same sign.
struct Sign: Equatable {
  /// In 0...1 from the top left.
  let stars: [CGPoint]
  let lines: [(Int, Int)]
  let brightest: Int

  static func == (one: Sign, other: Sign) -> Bool { one.stars == other.stars }

  init(_ name: String) {
    var seed = Self.hash(name)
    func random() -> CGFloat {
      seed = seed &* 1_664_525 &+ 1_013_904_223
      return CGFloat(seed) / CGFloat(UInt32.max)
    }
    func distance(_ one: CGPoint, _ other: CGPoint) -> CGFloat { hypot(one.x - other.x, one.y - other.y) }
    var stars: [CGPoint] = []
    for _ in 0..<400 where stars.count < 6 {
      let star = CGPoint(x: 0.18 + random() * 0.64, y: 0.18 + random() * 0.64)
      if distance(star, CGPoint(x: 0.5, y: 0.5)) < 0.33, stars.allSatisfy({ distance($0, star) > 0.19 }) { stars.append(star) }
    }
    // Each star joins the nearest one that is part of the sign already.
    var lines: [(Int, Int)] = []
    var (joined, free) = ([0], Array(stars.indices.dropFirst()))
    while !free.isEmpty {
      let nearest = joined.flatMap { from in free.map { (from, $0) } }
        .min { distance(stars[$0.0], stars[$0.1]) < distance(stars[$1.0], stars[$1.1]) }!
      lines.append(nearest)
      joined.append(nearest.1)
      free.removeAll { $0 == nearest.1 }
    }
    self.stars = stars
    self.lines = lines
    brightest = Int(Self.hash(name) % UInt32(max(1, stars.count)))
  }

  private static func hash(_ name: String) -> UInt32 { name.unicodeScalars.reduce(5381) { ($0 &* 33) ^ $1.value } }

  private static let named = [
    "red": 0xFF9A9A, "orange": 0xFFB27A, "yellow": 0xFFE08A, "green": 0x9BE0A8, "cyan": 0x7FD6FF, "blue": 0x8FA8FF,
    "purple": 0xC39BFF, "pink": 0xF58FC0,
  ]
  private static let inks = [0xFF9E6B, 0x8FA8FF, 0x6FD6D0, 0xF58FC0, 0xFFE08A, 0x9BE0A8, 0xC39BFF, 0x7FD6FF]

  /// The colour from the member's own file, or one that goes with the name.
  static func ink(_ color: String?, _ name: String) -> Int {
    color.flatMap { named[$0] } ?? inks[Int(hash(name) % UInt32(inks.count))]
  }
}
