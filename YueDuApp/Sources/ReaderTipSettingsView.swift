import SwiftUI
import BookSourceModel

/// 页眉页脚: what the reading page shows at its top and bottom edges while the menu is closed --
/// left / center / right for each, or hide a bar entirely (Legado's 页眉&页脚 settings).
struct ReaderTipSettingsView: View {
    @AppStorage(ReaderSettingsKey.tipLayout) private var layoutRaw = ReaderTipLayout.standard.encoded()

    private var layout: ReaderTipLayout { ReaderTipLayout.decode(layoutRaw) }

    private func binding<T>(_ keyPath: WritableKeyPath<ReaderTipLayout, T>) -> Binding<T> {
        Binding(
            get: { layout[keyPath: keyPath] },
            set: { newValue in
                var updated = layout
                updated[keyPath: keyPath] = newValue
                layoutRaw = updated.encoded()
            }
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle("显示页眉", isOn: binding(\.showHeader))
                if layout.showHeader {
                    slotPicker("左", binding(\.headerLeft))
                    slotPicker("中", binding(\.headerCenter))
                    slotPicker("右", binding(\.headerRight))
                }
            } header: {
                Text("页眉")
            }
            Section {
                Toggle("显示页脚", isOn: binding(\.showFooter))
                if layout.showFooter {
                    slotPicker("左", binding(\.footerLeft))
                    slotPicker("中", binding(\.footerCenter))
                    slotPicker("右", binding(\.footerRight))
                }
            } header: {
                Text("页脚")
            } footer: {
                Text("菜单收起时显示在屏幕最上和最下。时间和电量每半分钟刷新一次。")
            }
            Section {
                Button("恢复默认") { layoutRaw = ReaderTipLayout.standard.encoded() }
            }
        }
        .navigationTitle("页眉页脚")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func slotPicker(_ title: String, _ selection: Binding<ReaderTipSlot>) -> some View {
        Picker(title, selection: selection) {
            ForEach(ReaderTipSlot.allCases) { slot in
                Text(slot.displayName).tag(slot)
            }
        }
    }
}

/// One 页眉 / 页脚 bar: three slots, refreshed every 30 s for the clock and battery.
struct ReaderTipBar: View {
    let left: ReaderTipSlot
    let center: ReaderTipSlot
    let right: ReaderTipSlot
    let context: (Date) -> ReaderTipContext

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let ctx = context(timeline.date)
            HStack(spacing: 8) {
                label(left, ctx).frame(maxWidth: .infinity, alignment: .leading)
                if center != .none {
                    label(center, ctx).frame(maxWidth: .infinity, alignment: .center)
                }
                label(right, ctx).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .font(.caption2)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .onAppear { UIDevice.current.isBatteryMonitoringEnabled = true }
    }

    /// Text, with the battery icon where the slot shows the battery ("20:51 🔋65" like the reference).
    @ViewBuilder
    private func label(_ slot: ReaderTipSlot, _ ctx: ReaderTipContext) -> some View {
        let level = ReaderTipText.battery(ctx.batteryLevel)
        switch slot {
        case .battery where !level.isEmpty:
            HStack(spacing: 2) {
                Image(systemName: ReaderTipText.batterySymbol(ctx.batteryLevel))
                Text(level)
            }
        case .timeAndBattery where !level.isEmpty:
            HStack(spacing: 4) {
                Text(ReaderTipText.time(ctx.now))
                Image(systemName: ReaderTipText.batterySymbol(ctx.batteryLevel))
                Text(level)
            }
        default:
            Text(ReaderTipText.text(slot, ctx)).lineLimit(1)
        }
    }
}
