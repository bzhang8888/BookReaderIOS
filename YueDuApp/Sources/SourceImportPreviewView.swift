import SwiftUI
import BookSourceModel
import Persistence

/// A decoded book-source batch waiting for the user to pick what to import.
struct PendingSourceImport: Identifiable {
    let id = UUID()
    let plan: SourceImportPlan
}

/// Legado's `ImportBookSourceDialog`: every incoming source with a 新增 / 更新 / 已有 badge and a
/// checkbox (new and newer ones pre-checked), bulk-select shortcuts, and keep-my-local-value options
/// for sources that replace installed ones. Before this, importing a 400-source file silently
/// overwrote every installed source it overlapped, including local renames and enable/disable state.
struct SourceImportPreviewView: View {
    let plan: SourceImportPlan
    let onImport: ([BookSource]) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String>
    @State private var extraGroup = ""
    @State private var isImporting = false
    @AppStorage("sourceImport.keepName") private var keepName = false
    @AppStorage("sourceImport.keepGroup") private var keepGroup = false
    @AppStorage("sourceImport.keepEnabled") private var keepEnabled = false

    init(plan: SourceImportPlan, onImport: @escaping ([BookSource]) async -> Void) {
        self.plan = plan
        self.onImport = onImport
        _selected = State(initialValue: plan.defaultSelection)
    }

    var body: some View {
        NavigationStack {
            List {
                summarySection
                optionsSection
                Section("书源（\(plan.items.count)）") {
                    ForEach(plan.items) { item in
                        itemRow(item)
                    }
                }
            }
            .navigationTitle("导入书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isImporting {
                        ProgressView()
                    } else {
                        Button("导入 \(selected.count) 个") {
                            isImporting = true
                            let options = SourceImportPlan.Options(
                                keepName: keepName, keepGroup: keepGroup, keepEnabled: keepEnabled, extraGroup: extraGroup
                            )
                            let sources = plan.sourcesToImport(selected: selected, options: options)
                            Task {
                                await onImport(sources)
                                dismiss()
                            }
                        }
                        .disabled(selected.isEmpty)
                    }
                }
            }
        }
    }

    private var summarySection: some View {
        Section {
            HStack {
                statusCount("新增", plan.count(.new), .green)
                statusCount("更新", plan.count(.update), .blue)
                statusCount("已有", plan.count(.existing), .secondary)
            }
            HStack {
                Button("全选") { selected = Set(plan.items.map(\.id)) }
                Spacer()
                Button("全不选") { selected = [] }
                Spacer()
                Button("只选新增和更新") { selected = plan.defaultSelection }
            }
            .buttonStyle(.borderless)
            .font(.subheadline)
        } footer: {
            Text("「已有」表示书源库里已经有同网址、而且不比这份旧的书源，默认不勾选。")
        }
    }

    private var optionsSection: some View {
        Section {
            Toggle("保留原名", isOn: $keepName)
            Toggle("保留分组", isOn: $keepGroup)
            Toggle("保留启用状态", isOn: $keepEnabled)
            TextField("追加分组（可选）", text: $extraGroup)
        } header: {
            Text("覆盖已有书源时")
        } footer: {
            Text("前三项只影响替换已有书源的那些；追加分组会加到所有导入的书源上。")
        }
    }

    private func statusCount(_ label: String, _ count: Int, _ color: Color) -> some View {
        VStack {
            Text("\(count)").font(.title3.bold()).foregroundStyle(color)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func itemRow(_ item: SourceImportPlan.Item) -> some View {
        Button {
            if selected.contains(item.id) {
                selected.remove(item.id)
            } else {
                selected.insert(item.id)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected.contains(item.id) ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.incoming.bookSourceName.isEmpty ? item.incoming.bookSourceUrl : item.incoming.bookSourceName)
                        .lineLimit(1)
                    Text(item.incoming.bookSourceUrl)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                statusBadge(item.status)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func statusStyle(_ status: SourceImportPlan.Status) -> (text: String, color: Color) {
        switch status {
        case .new: return ("新增", .green)
        case .update: return ("更新", .blue)
        case .existing: return ("已有", .secondary)
        }
    }

    private func statusBadge(_ status: SourceImportPlan.Status) -> some View {
        let style = statusStyle(status)
        let text = style.text
        let color = style.color
        return Text(text)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}
