import SwiftUI
import BookSourceModel
import WebBookOrchestrator

/// A parsed-but-not-yet-saved local import. `rawText` is kept for TXT only, so the preview can
/// re-split it with a different rule without re-reading the file.
/// Remembered import options shared by the preview and batch imports.
enum LocalImportSettings {
    static let splitLongChaptersKey = "localImport.splitLongChapters"
}

struct PendingLocalImport: Identifiable {
    let id = UUID()
    var title: String
    var chapters: [TxtChapterSplitter.Chapter]
    let formatLabel: String
    let rawText: String?
}

/// Shown after picking a single file to import (batch imports skip it): what the import will
/// actually produce -- title, chapter count, the chapter list -- with a warning when the split
/// looks wrong and, for TXT, a split-rule picker that re-splits live. Without this, the only way
/// to discover that a TXT came out as one 300k-character "chapter" was to open it in the reader.
struct LocalImportPreviewView: View {
    let pending: PendingLocalImport
    let splitRules: [TxtSplitRule]
    let existingTitles: Set<String>
    let onConfirm: (String, [TxtChapterSplitter.Chapter]) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    /// What the current split rule produced, before the optional long-chapter split.
    @State private var baseChapters: [TxtChapterSplitter.Chapter]
    /// What will actually be imported: `baseChapters`, long-chapter-split when that's on. Stored,
    /// not computed -- several places read it per render, and splitting a whole novel each time
    /// would make the form sluggish.
    @State private var chapters: [TxtChapterSplitter.Chapter]
    /// Counting characters walks every chapter, so it's recomputed only when `chapters` changes.
    @State private var summary: ChapterSplitSummary
    @AppStorage(LocalImportSettings.splitLongChaptersKey) private var splitLongChapters = false
    @State private var ruleSelection = Self.autoRuleID
    @State private var isResplitting = false
    @State private var isSaving = false

    private static let autoRuleID = "auto"
    private static let defaultRuleID = "default"

    init(
        pending: PendingLocalImport, splitRules: [TxtSplitRule], existingTitles: Set<String>,
        onConfirm: @escaping (String, [TxtChapterSplitter.Chapter]) async -> Void
    ) {
        self.pending = pending
        self.splitRules = splitRules
        self.existingTitles = existingTitles
        self.onConfirm = onConfirm
        _title = State(initialValue: pending.title)
        _baseChapters = State(initialValue: pending.chapters)
        let split = UserDefaults.standard.bool(forKey: LocalImportSettings.splitLongChaptersKey)
        let initial = split ? LongChapterSplitter.split(pending.chapters) : pending.chapters
        _chapters = State(initialValue: initial)
        _summary = State(initialValue: ChapterSplitSummary(chapters: initial))
    }

    /// The only place `chapters` changes after init, so `summary` can't go stale.
    private func applyLongChapterSplit() {
        let result = splitLongChapters ? LongChapterSplitter.split(baseChapters) : baseChapters
        chapters = result
        summary = ChapterSplitSummary(chapters: result)
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                infoSection
                if pending.rawText != nil {
                    ruleSection
                }
                summarySection
                chapterListSection
            }
            .navigationTitle("导入预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("导入") {
                            isSaving = true
                            Task {
                                await onConfirm(trimmedTitle, chapters)
                                dismiss()
                            }
                        }
                        .disabled(trimmedTitle.isEmpty || chapters.isEmpty || isResplitting)
                    }
                }
            }
        }
    }

    private var infoSection: some View {
        Section {
            TextField("书名", text: $title)
            LabeledContent("格式", value: pending.formatLabel)
            if existingTitles.contains(trimmedTitle) {
                Label("书架上已有同名的书，导入后会替换它的内容（书签保留，阅读进度从头开始）", systemImage: "arrow.triangle.2.circlepath")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var ruleSection: some View {
        Section {
            Picker("分章规则", selection: $ruleSelection) {
                Text("自动（依次尝试已启用的规则）").tag(Self.autoRuleID)
                Text("默认（第X章/节/回…）").tag(Self.defaultRuleID)
                ForEach(splitRules) { rule in
                    Text(rule.name).tag(rule.id)
                }
            }
            .onChange(of: ruleSelection) { _, _ in resplit() }
            if isResplitting {
                HStack {
                    ProgressView()
                    Text("正在重新分章…").foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("只对 TXT 有效。规则可以在「设置 → TXT 分章规则」里管理。")
        }
    }

    private var summarySection: some View {
        Section {
            Toggle("拆分超长章节", isOn: $splitLongChapters)
                .onChange(of: splitLongChapters) { _, _ in applyLongChapterSplit() }
            LabeledContent("章节数", value: "\(summary.chapterCount)")
            LabeledContent("总字数", value: summary.totalCharacters.formatted())
            if let longest = summary.longestChapterTitle, summary.chapterCount > 1 {
                LabeledContent("最长一章", value: "\(longest)（\(summary.longestChapterCharacters.formatted()) 字）")
            }
            if let warning = summary.warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        } footer: {
            Text("拆分超长章节：超过 \(LongChapterSplitter.defaultMaxLength.formatted()) 字的章节会在换行处切成每段约 \(LongChapterSplitter.defaultPieceLength.formatted()) 字，标题加上 (1)、(2)…。这个选择会被记住，批量导入也会用它。")
        }
    }

    private var chapterListSection: some View {
        Section("目录") {
            ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                HStack {
                    Text("\(index + 1). \(chapter.title)").lineLimit(1)
                    Spacer()
                    Text("\(chapter.text.count) 字")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func resplit() {
        guard let raw = pending.rawText else { return }
        let fallback = trimmedTitle.isEmpty ? pending.title : trimmedTitle
        let selection = ruleSelection
        let enabledPatterns = splitRules.map(\.pattern)
        let chosenPattern = splitRules.first { $0.id == selection }?.pattern
        isResplitting = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> [TxtChapterSplitter.Chapter] in
                if selection == Self.autoRuleID {
                    return TxtChapterSplitter.splitTryingRules(raw, rules: enabledPatterns, fallbackTitle: fallback)
                }
                return TxtChapterSplitter.split(raw, pattern: chosenPattern ?? TxtChapterSplitter.defaultPattern, fallbackTitle: fallback)
            }.value
            // A newer selection may have started while this one ran; only the latest wins.
            if selection == ruleSelection {
                baseChapters = result
                applyLongChapterSplit()
                isResplitting = false
            }
        }
    }
}
