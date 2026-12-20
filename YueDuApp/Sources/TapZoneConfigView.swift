import SwiftUI
import BookSourceModel

/// Legado's real `ClickActionConfigDialog` is a 3x3 grid where each cell picks its own tap action
/// from a menu -- this mirrors that shape directly. Scroll mode and the 4 翻页 styles each keep
/// their own grid (their sensible defaults differ: chapter changes on the sides while scrolling,
/// page turns on the sides while paging), switched with the segmented control at the top.
struct TapZoneConfigView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case scroll = "滚动模式"
        case paged = "翻页模式"
        var id: String { rawValue }
    }

    @AppStorage(ReaderSettingsKey.tapZoneGrid) private var scrollGridRaw: String = ReaderTapZoneGrid.standardEncoded
    @AppStorage(ReaderSettingsKey.tapZoneGridPaged) private var pagedGridRaw: String = ReaderTapZoneGrid.pagedStandardEncoded
    @State private var mode: Mode

    init(initialMode: Mode = .scroll) {
        _mode = State(initialValue: initialMode)
    }

    private var grid: ReaderTapZoneGrid {
        switch mode {
        case .scroll: return ReaderTapZoneGrid.decode(scrollGridRaw, fallback: .standard)
        case .paged: return ReaderTapZoneGrid.decode(pagedGridRaw, fallback: .pagedStandard)
        }
    }

    private func save(_ grid: ReaderTapZoneGrid) {
        switch mode {
        case .scroll: scrollGridRaw = grid.encoded()
        case .paged: pagedGridRaw = grid.encoded()
        }
    }

    var body: some View {
        Form {
            Section {
                Picker("模式", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                VStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { row in
                        HStack(spacing: 8) {
                            ForEach(0..<3, id: \.self) { col in
                                zoneCell(row: row, col: col)
                            }
                        }
                    }
                }
                .padding(.vertical, 8)
            } header: {
                Text("点击区域")
            } footer: {
                Text(mode == .scroll
                    ? "滚动阅读时点击屏幕对应区域触发的动作。「下一页 / 上一页」在滚动模式下是滚动一屏。"
                    : "无动画、滑动、覆盖、仿真这 4 种翻页方式共用这一套。左右滑动翻页不受影响。")
            }

            Section {
                Button("恢复默认") {
                    save(mode == .scroll ? .standard : .pagedStandard)
                }
            }
        }
        .navigationTitle("点击区域设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func zoneCell(row: Int, col: Int) -> some View {
        let action = grid.action(row: row, col: col)
        Menu {
            ForEach(ReaderTapZoneAction.allCases) { candidate in
                Button {
                    var updated = grid
                    updated.setAction(candidate, row: row, col: col)
                    save(updated)
                } label: {
                    if candidate == action {
                        Label(candidate.displayName, systemImage: "checkmark")
                    } else {
                        Text(candidate.displayName)
                    }
                }
            }
        } label: {
            Text(action.displayName)
                .font(.caption)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 64)
                .background(Color.secondary.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }
}
