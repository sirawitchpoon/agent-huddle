import HuddleCore
import SwiftUI

extension PlanUsage.Limit {
  var name: String {
    switch kind {
    case "five_hour": "5 ชั่วโมง"
    case "seven_day": "สัปดาห์นี้"
    default: kind.replacingOccurrences(of: "_", with: " ")
    }
  }

  /// Rounded down, so that 100 % is only said when it is true.
  var percentText: String { "\(Int(percent))%" }
}

/// All limits of the plan, at the foot of the panel.
struct UsageBlock: View {
  let usage: PlanUsage

  var body: some View {
    // The note about old figures has to appear by itself in a window that stays open.
    TimelineView(.everyMinute) { context in
      VStack(alignment: .leading, spacing: 8) {
        ForEach(usage.limits) { limit in
          VStack(spacing: 4) {
            HStack(spacing: 5) {
              Text(limit.name)
              Text(limit.percentText).fontWeight(.semibold).monospacedDigit().foregroundStyle(Theme.text)
              Spacer()
              if let reset = limit.resetsAt { Text("เริ่มใหม่ \(UsageText.when(reset))") }
            }
            ProgressLine(done: Int(min(limit.percent, 100)), total: 100).accessibilityHidden(true)
          }
          .accessibilityElement(children: .combine)
        }
        if let age = UsageText.age(of: usage, at: context.date) { Text(age) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .font(.system(size: 12)).foregroundStyle(Theme.secondary)
  }
}

enum UsageText {
  private static let thai = Locale(identifier: "th_TH")

  /// 24-hour time whatever the system setting, and the day when it is not today.
  static func when(_ date: Date, now: Date = Date(), timeZone: TimeZone = .current) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.hour, .minute], from: date)
    let time = String(format: "%02d:%02d น.", parts.hour ?? 0, parts.minute ?? 0)
    if calendar.isDate(date, inSameDayAs: now) { return time }
    var style = Date.FormatStyle(locale: thai, calendar: calendar, timeZone: timeZone)
    style = style.weekday(.abbreviated).day().month(.abbreviated)
    return "\(date.formatted(style)) \(time)"
  }

  /// Nil while the figures are fresh.
  static func age(of usage: PlanUsage, at now: Date) -> String? {
    now.timeIntervalSince(usage.at) > 1800 ? "ตัวเลขเมื่อ \(when(usage.at, now: now))" : nil
  }
}

/// The fullest limit, for the strip.
struct UsageLine: View {
  let usage: PlanUsage?
  var body: some View {
    if let usage, let limit = usage.limits.max(by: { $0.percent < $1.percent }) {
      let age = UsageText.age(of: usage, at: Date()).map { " · \($0)" } ?? ""
      HStack(spacing: 6) {
        ProgressLine(done: Int(min(limit.percent, 100)), total: 100).frame(width: 34)
        Text(limit.percentText).font(.system(size: 11, weight: .medium)).monospacedDigit()
      }
      .foregroundStyle(Theme.secondary)
      .help("ใช้แพ็กเกจ Claude ไป \(limit.percentText) (\(limit.name))\(age)")
      .accessibilityElement().accessibilityLabel("ใช้แพ็กเกจ Claude ไป \(limit.percentText) \(limit.name)\(age)")
    }
  }
}
