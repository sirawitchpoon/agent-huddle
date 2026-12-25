import HuddleCore
import SwiftUI

/// Which other computers are shown as well. A switch works at once, so this stands below what the page saves.
struct HostSection: View {
  /// An ssh config can name dozens of computers, and most of them will never run Claude.
  private static let few = 4

  let store: HuddleStore
  @State private var showsAll = false

  var body: some View {
    let hosts = store.snapshot.hosts
    let shown = showsAll || hosts.count <= Self.few ? hosts : hosts.filter(\.isOn)
    if !hosts.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        Text("ห้องจากเครื่องอื่น").font(.system(size: 14, weight: .semibold))
        Text("อ่านผ่าน ssh ของคุณ ดูได้อย่างเดียว ถ้าห้องไหนรอคุณ ให้ตอบใน Claude").font(.system(size: 12))
          .foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        ForEach(shown) { HostSwitch(host: $0, store: store) }
        if shown.count < hosts.count {
          Button(shown.isEmpty ? "เลือกเครื่อง" : "เลือกเครื่องอื่นอีก") { showsAll = true }
            .buttonStyle(PressStyle(look: .outline))
        }
      }
      .padding(.top, 10)
    }
  }
}

private struct HostSwitch: View {
  let host: RemoteHost
  let store: HuddleStore

  var body: some View {
    Toggle(isOn: Binding { host.isOn } set: { store.setHost(host.name, on: $0) }) {
      VStack(alignment: .leading, spacing: 1) {
        Text(host.name).lineLimit(1).truncationMode(.middle)
        if host.isOn { Text(contact).font(.system(size: 12)).foregroundStyle(Theme.secondary) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .toggleStyle(.switch).controlSize(.small)
    .accessibilityLabel(host.name)
  }

  private var contact: String {
    switch host.contact {
    case .never: return "กำลังติดต่อ"
    case .unreachable: return "ติดต่อไม่ได้"
    case .ok:
      let count = store.snapshot.sessions.count { $0.host == host.name && $0.state != .gone }
      return count == 0 ? "ยังไม่มีห้องที่เปิดอยู่" : "เห็น \(count) ห้อง"
    }
  }
}
