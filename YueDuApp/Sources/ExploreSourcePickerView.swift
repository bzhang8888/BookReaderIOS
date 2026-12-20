import SwiftUI
import BookSourceModel

/// 发现页的书源选择: hundreds of sources don't fit a menu -- search by name / address, filter by
/// group, and the last few used at the top.
struct ExploreSourcePickerView: View {
    let sources: [BookSource]
    let selectedUrl: String?
    let recentUrls: [String]
    let onSelect: (BookSource) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var keyword = ""
    @State private var group: String?

    private var groupNames: [String] { SearchScope.allGroupNames(in: sources) }
    private var filtered: [BookSource] { SourcePicking.filter(sources, keyword: keyword, group: group) }
    private var recents: [BookSource] { SourcePicking.recents(recentUrls, in: sources) }
    private var isFiltering: Bool { !keyword.trimmingCharacters(in: .whitespaces).isEmpty || group != nil }

    var body: some View {
        NavigationStack {
            List {
                if !groupNames.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            groupChip(title: "全部", value: nil)
                            ForEach(groupNames, id: \.self) { name in
                                groupChip(title: name, value: name)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 6)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                }
                if !isFiltering && !recents.isEmpty {
                    Section("最近用过") {
                        ForEach(recents, id: \.bookSourceUrl) { row($0) }
                    }
                }
                Section(isFiltering ? "找到 \(filtered.count) 个" : "全部书源（\(sources.count)）") {
                    ForEach(filtered, id: \.bookSourceUrl) { row($0) }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $keyword, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索书源名称或网址")
            .overlay {
                if filtered.isEmpty && isFiltering {
                    ContentUnavailableView.search(text: keyword)
                }
            }
            .navigationTitle("选择书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func groupChip(title: String, value: String?) -> some View {
        let isSelected = group == value
        return Button {
            group = value
        } label: {
            Text(title)
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
                .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func row(_ source: BookSource) -> some View {
        Button {
            onSelect(source)
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.bookSourceName).foregroundStyle(.primary)
                    if let group = source.bookSourceGroup, !group.isEmpty {
                        Text(group).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if source.bookSourceUrl == selectedUrl {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
