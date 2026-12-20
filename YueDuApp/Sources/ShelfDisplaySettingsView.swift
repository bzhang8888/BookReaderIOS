import SwiftUI
import Persistence

/// How the shelf presents groups -- Legado offers a group tab bar; this app already had sectioned
/// lists, so both are kept as options alongside a plain ungrouped list.
enum ShelfGroupDisplayMode: String, CaseIterable, Identifiable {
    case sections, tabs, flat

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .sections: return "按分组分区显示"
        case .tabs: return "顶部分组标签页"
        case .flat: return "不分组"
        }
    }
}

/// `@AppStorage` keys shared by `ShelfView` (reads) and `ShelfDisplaySettingsView` (writes).
enum ShelfDisplaySettings {
    static let groupModeKey = "shelf.groupDisplayMode"
    static let selectedTabKey = "shelf.selectedGroupTab"
    static let showCoverKey = "shelf.showCover"
    static let showUnreadKey = "shelf.showUnread"
    static let showLatestChapterKey = "shelf.showLatestChapter"
    static let showProgressKey = "shelf.showProgress"
    static let autoRefreshKey = ShelfAutoUpdatePolicy.enabledKey
    /// `ShelfLayout` raw value: 列表 / 网格 3–6 列.
    static let layoutKey = "shelf.layout"
}

/// Legado's bookshelf config dialog, reduced to what this shelf actually renders: how groups are
/// shown, and which per-row details appear. Changes apply live (plain `@AppStorage`).
struct ShelfDisplaySettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ShelfDisplaySettings.groupModeKey) private var groupMode: ShelfGroupDisplayMode = .sections
    @AppStorage(ShelfDisplaySettings.showCoverKey) private var showCover = true
    @AppStorage(ShelfDisplaySettings.showUnreadKey) private var showUnread = true
    @AppStorage(ShelfDisplaySettings.showLatestChapterKey) private var showLatestChapter = true
    @AppStorage(ShelfDisplaySettings.showProgressKey) private var showProgress = true
    @AppStorage(ShelfDisplaySettings.autoRefreshKey) private var autoRefreshOnLaunch = true
    @AppStorage(ShelfDisplaySettings.layoutKey) private var layoutRaw = ShelfLayout.list.rawValue

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("书架布局", selection: $layoutRaw) {
                        ForEach(ShelfLayout.allCases) { layout in
                            Text(layout.displayName).tag(layout.rawValue)
                        }
                    }
                } header: {
                    Text("布局")
                } footer: {
                    Text("网格模式一直显示封面；长按封面可以打开操作菜单。")
                }
                Section {
                    Picker("分组显示", selection: $groupMode) {
                        ForEach(ShelfGroupDisplayMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("分组显示")
                } footer: {
                    Text("书架上还没有任何分组时，三种方式看起来一样。")
                }
                Section("每本书显示") {
                    Toggle("封面", isOn: $showCover)
                    Toggle("未读章节数", isOn: $showUnread)
                    Toggle("最新章节", isOn: $showLatestChapter)
                    Toggle("阅读进度", isOn: $showProgress)
                }
                Section {
                    Toggle("打开 App 时自动检查更新", isOn: $autoRefreshOnLaunch)
                } header: {
                    Text("更新")
                } footer: {
                    Text("每次打开 App 检查一次书架上的书有没有新章节，有更新时顶部会提示。下拉书架也会检查。设成「停止更新」的书不检查。")
                }
            }
            .navigationTitle("书架显示设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
