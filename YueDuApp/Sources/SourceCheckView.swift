import SwiftUI
import BookSourceModel
import WebBookOrchestrator

/// Batch-tests every given source against a fixed keyword, showing live pass/fail as results
/// stream in. How far each source is tested is configurable (search only, all the way through to
/// actually fetching a chapter's text) -- real-world testing this session found sources that pass
/// search but fail at detail/toc/content, so a search-only check alone can miss real problems; but
/// always testing all four stages makes a big batch run noticeably slower, so the depth is a
/// user choice rather than fixed.
struct SourceCheckView: View {
    let sources: [BookSource]

    @EnvironmentObject private var env: AppEnvironment
    @State private var keyword = "我"
    @State private var depth: SourceValidationStage = .search
    @State private var outcomes: [SourceValidationOutcome] = []
    @State private var isChecking = false
    @State private var completedCount = 0
    @State private var checkTask: Task<Void, Never>?
    @State private var recheckingUrls: Set<String> = []
    @State private var resultFilter: ResultFilter = .all
    @State private var isConfirmingTrashFailed = false
    @State private var actionMessage: String?

    enum ResultFilter: String, CaseIterable, Identifiable {
        case all = "全部", failed = "失败", verify = "需验证", passed = "通过"
        var id: String { rawValue }
    }

    private var summary: SourceCheckSummary { SourceCheckSummary(outcomes) }

    private var filteredOutcomes: [SourceValidationOutcome] {
        let summary = summary
        switch resultFilter {
        case .all: return outcomes
        case .failed: return outcomes.filter { summary.failed.contains($0.source.bookSourceUrl) }
        case .verify: return outcomes.filter { summary.needsVerification.contains($0.source.bookSourceUrl) }
        case .passed: return outcomes.filter(\.isFullyPassing)
        }
    }

    private func count(_ filter: ResultFilter) -> Int {
        switch filter {
        case .all: return outcomes.count
        case .failed: return summary.failed.count
        case .verify: return summary.needsVerification.count
        case .passed: return summary.passed.count
        }
    }

    var body: some View {
        List {
            controlsSection
            if !outcomes.isEmpty && !isChecking && !summary.failed.isEmpty {
                failureActionsSection
            }
            if !outcomes.isEmpty {
                resultsSection
            }
        }
        .navigationTitle("书源检测")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "把检测失败的 \(summary.failed.count) 个书源移到回收站？", isPresented: $isConfirmingTrashFailed, titleVisibility: .visible
        ) {
            Button("移到回收站", role: .destructive) { Task { await trashFailed() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("可以在书源库「…」→「回收站」里恢复。需要人机验证的不会被移走。")
        }
        .alert("书源检测", isPresented: Binding(get: { actionMessage != nil }, set: { if !$0 { actionMessage = nil } })) {
            Button("好") { actionMessage = nil }
        } message: {
            Text(actionMessage ?? "")
        }
    }

    // Broken out of `body` (rather than inlined) because the combined expression -- controls +
    // results list with per-source, per-stage nested `ForEach`s -- was too much for the type
    // checker to infer in one pass ("unable to type-check this expression in reasonable time"),
    // a real build break this session's CI actually hit. Splitting into separate `@ViewBuilder`
    // properties gives each piece its own, much smaller expression to infer.
    @ViewBuilder
    private var controlsSection: some View {
        Section {
            HStack {
                TextField("测试关键词", text: $keyword)
                    .disabled(isChecking)
                if isChecking {
                    Button("停止", role: .destructive) { stopChecking() }
                } else {
                    Button("开始检测") { startChecking() }
                        .disabled(keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sources.isEmpty)
                }
            }
            Picker("检测深度", selection: $depth) {
                ForEach(SourceValidationStage.depthOptions, id: \.self) { stage in
                    Text("测到\(stage.displayName)").tag(stage)
                }
            }
            .disabled(isChecking)
            if isChecking {
                ProgressView(value: Double(completedCount), total: Double(max(sources.count, 1)))
                Text("\(completedCount)/\(sources.count) 已完成")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 一键处理检测失败的书源 -- the batch clean-up Legado offers after a check. Sources stopped
    /// by 人机验证 are left out (they usually work once verified).
    @ViewBuilder
    private var failureActionsSection: some View {
        let failed = Set(summary.failed)
        Section {
            Button("禁用全部失败的（\(failed.count) 个）", systemImage: "nosign") {
                Task {
                    try? await env.bookSourceStore.setEnabled(failed, enabled: false)
                    actionMessage = "已禁用 \(failed.count) 个检测失败的书源，它们不会再参与搜索。"
                }
            }
            Button("加入「\(SourceCheckSummary.failedGroup)」分组", systemImage: "folder.badge.plus") {
                Task {
                    try? await env.bookSourceStore.addGroup(SourceCheckSummary.failedGroup, to: failed)
                    try? await env.bookSourceGroupStore.add(SourceCheckSummary.failedGroup)
                    actionMessage = "已把 \(failed.count) 个书源放进「\(SourceCheckSummary.failedGroup)」分组，在书源库里可以按这个分组筛选。"
                }
            }
            Button("移到回收站", systemImage: "trash", role: .destructive) {
                isConfirmingTrashFailed = true
            }
        } header: {
            Text("处理检测失败的书源")
        } footer: {
            if !summary.needsVerification.isEmpty {
                Text("另有 \(summary.needsVerification.count) 个需要人机验证，不算在内——点它们的「去验证」后会重测。")
            }
        }
    }

    @ViewBuilder
    private var resultsSection: some View {
        Section {
            Picker("筛选", selection: $resultFilter) {
                ForEach(ResultFilter.allCases) { filter in
                    Text("\(filter.rawValue) \(count(filter))").tag(filter)
                }
            }
            .pickerStyle(.segmented)
            ForEach(filteredOutcomes, id: \.source.bookSourceUrl) { outcome in
                resultRow(outcome)
            }
        } header: {
            Text("结果（\(passCount) 完全通过 / \(outcomes.count) 已测）")
        }
    }

    private func trashFailed() async {
        let failed = Set(summary.failed)
        let doomed = outcomes.map(\.source).filter { failed.contains($0.bookSourceUrl) }
        for source in doomed {
            try? await env.bookSourceTrashStore.add(source)
        }
        try? await env.bookSourceStore.remove(failed)
        outcomes.removeAll { failed.contains($0.source.bookSourceUrl) }
        actionMessage = "已把 \(doomed.count) 个书源移到回收站。"
    }

    @ViewBuilder
    private func resultRow(_ outcome: SourceValidationOutcome) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Image(systemName: outcome.isFullyPassing ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(outcome.isFullyPassing ? .green : .red)
                Text(outcome.source.bookSourceName)
                Spacer()
                // A source stopped by 人机验证: pass it in the in-app browser, then check it again.
                if let url = outcome.stageResults.first(where: { $0.verificationURL != nil })?.verificationURL {
                    if recheckingUrls.contains(outcome.source.bookSourceUrl) {
                        ProgressView()
                    } else {
                        Button("去验证") { Task { await verifyAndRecheck(outcome, challengeURL: url) } }
                            .buttonStyle(.bordered)
                            .font(.caption)
                    }
                }
            }
            ForEach(outcome.stageResults, id: \.stage) { stageResult in
                Text("\(stageResult.stage.displayName): \(stageResult.detail)")
                    .font(.caption2)
                    .foregroundStyle(stageResult.success ? Color.secondary : Color.red)
                    .lineLimit(2)
            }
        }
    }

    private var passCount: Int { outcomes.filter(\.isFullyPassing).count }

    private func verifyAndRecheck(_ outcome: SourceValidationOutcome, challengeURL: String) async {
        let request = HumanVerificationRequest(url: challengeURL, userAgent: outcome.source.parsedHeaders()["User-Agent"])
        guard await WebVerificationCenter.shared.verify(request) else { return }
        let url = outcome.source.bookSourceUrl
        recheckingUrls.insert(url)
        defer { recheckingUrls.remove(url) }
        let trimmedKeyword = self.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        for await fresh in SourceValidationService.validate(sources: [outcome.source], keyword: trimmedKeyword, depth: depth, httpClient: env.httpClient) {
            if let index = outcomes.firstIndex(where: { $0.source.bookSourceUrl == url }) {
                outcomes[index] = fresh
            }
            await writeBack(fresh)
        }
    }

    private func startChecking() {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !sources.isEmpty else { return }

        checkTask?.cancel()
        outcomes = []
        completedCount = 0
        isChecking = true

        checkTask = Task {
            let stream = SourceValidationService.validate(
                sources: sources, keyword: trimmed, depth: depth, httpClient: env.httpClient, maxConcurrent: 4
            )
            for await outcome in stream {
                if Task.isCancelled { break }
                outcomes.append(outcome)
                completedCount += 1
                await writeBack(outcome)
            }
            isChecking = false
        }
    }

    /// Matches Legado's own `CheckSourceService`: a check result doesn't just live for as long as
    /// this screen is open -- it gets written back onto the source itself (`respondTime` for
    /// speed-sorting the source list, `bookSourceComment` so a failing source stays visibly
    /// annotated in `SourceLibraryView` without having to re-run a check to remember why). A passing
    /// check clears any earlier failure annotation this same mechanism wrote, but never touches a
    /// comment the user (or the source file itself) wrote by hand -- see the `hadOwnComment` guard.
    private func writeBack(_ outcome: SourceValidationOutcome) async {
        var updated = outcome.source
        let failureAnnotationPrefix = SourceCheckSummary.failureCommentPrefix
        let hadOwnComment = !(updated.bookSourceComment?.hasPrefix(failureAnnotationPrefix) ?? true)
        if outcome.isFullyPassing {
            updated.respondTime = outcome.elapsedMilliseconds
            if !hadOwnComment { updated.bookSourceComment = nil }
        } else if let firstFailure = outcome.stageResults.first(where: { !$0.success }) {
            if !hadOwnComment {
                updated.bookSourceComment = "\(failureAnnotationPrefix)\(firstFailure.stage.displayName) - \(firstFailure.detail)"
            }
        }
        try? await env.bookSourceStore.importSources([updated])
    }

    private func stopChecking() {
        checkTask?.cancel()
        isChecking = false
    }
}
