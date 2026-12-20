import SwiftUI
import UIKit
import BookSourceModel
import WebBookOrchestrator
import NetworkClient

/// 检测候选书源 -- the official list only takes sources that pass the full search → detail → toc →
/// content check, and that check runs on a US CI machine with no browser. Sites that block it
/// (人机验证, anti-bot pages) or simply don't answer from abroad never make it in. This screen runs
/// the very same check (`SourceHealthCheck`) on the phone -- its own network, and the in-app browser
/// for challenges -- over the candidate list published next to the official one. Passing sources
/// go into a short report the user sends back to be merged into the official list (and can be
/// added to their own library right away).
///
/// Progress is saved after every source, so a long run can be stopped and continued later.
struct CandidateSourceCheckView: View {
    static let candidatesURL = "https://github.com/bzhang8888/BookReaderIOS/releases/download/latest/CandidateBookSources.json"

    @EnvironmentObject private var env: AppEnvironment
    @AppStorage("candidateCheck.concurrency") private var concurrency = 4
    @AppStorage("candidateCheck.timeout") private var timeoutSeconds = 45

    @State private var candidates: [BookSource] = []
    @State private var results: [String: CandidateCheckRecord] = [:]
    @State private var liveResults: [String: SourceHealthResult] = [:]
    @State private var loadError: String?
    @State private var isLoading = true
    @State private var isRunning = false
    @State private var runTask: Task<Void, Never>?
    @State private var running: Set<String> = []
    @State private var isVerifyingAll = false
    @State private var message: String?
    @State private var isShowingShare = false
    @State private var isConfirmingReset = false

    private var passed: [BookSource] { candidates.filter { results[$0.bookSourceUrl]?.ok == true } }
    private var needVerification: [BookSource] {
        candidates.filter { results[$0.bookSourceUrl]?.verificationURL != nil && results[$0.bookSourceUrl]?.ok != true }
    }
    private var failed: [BookSource] {
        candidates.filter { results[$0.bookSourceUrl].map { !$0.ok && $0.verificationURL == nil } ?? false }
    }
    private var remaining: [BookSource] { candidates.filter { results[$0.bookSourceUrl] == nil } }

    var body: some View {
        List {
            introSection
            if isLoading {
                Section { HStack { ProgressView(); Text("正在下载候选书源列表…").foregroundStyle(.secondary) } }
            } else if let loadError {
                Section {
                    Text(loadError).foregroundStyle(.red)
                    Button("重试") { Task { await loadCandidates(forceDownload: true) } }
                }
            } else {
                controlSection
                if !needVerification.isEmpty { verificationSection }
                if !passed.isEmpty { passedSection }
                if !failed.isEmpty { failedSection }
            }
        }
        .navigationTitle("检测候选书源")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("复制检测报告", systemImage: "doc.on.doc") { copyReport() }
                        .disabled(results.isEmpty)
                    Button("分享检测报告", systemImage: "square.and.arrow.up") { isShowingShare = true }
                        .disabled(results.isEmpty)
                    Button("把通过的加入我的书源", systemImage: "plus.circle") { Task { await importPassed() } }
                        .disabled(passed.isEmpty)
                    Divider()
                    Button("重新下载候选列表", systemImage: "arrow.down.circle") { Task { await loadCandidates(forceDownload: true) } }
                        .disabled(isRunning)
                    Button("清空检测结果", systemImage: "trash", role: .destructive) { isConfirmingReset = true }
                        .disabled(isRunning || results.isEmpty)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $isShowingShare) {
            ShareSheet(items: [reportText])
        }
        .alert("检测候选书源", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: {
            Text(message ?? "")
        }
        .confirmationDialog("清空全部检测结果？", isPresented: $isConfirmingReset, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                results = [:]
                liveResults = [:]
                CandidateCheckStore.save(results)
            }
        }
        .task { await loadCandidates(forceDownload: false) }
        .onDisappear { stop() }
    }

    // MARK: - Sections

    private var introSection: some View {
        Section {
            Text("官方书源只收录在电脑上完整测通的书源。这些书源在国外的测试服务器上连不上或被人机验证拦住了，用你的手机再测一遍：通过的就能补进官方书源。")
                .font(.footnote)
            Text("测完点右上角「…」→「复制检测报告」，把报告粘贴发给我；也可以直接把通过的加入你的书源。进度会自动保存，可以随时停下，下次继续。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var controlSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(value: Double(results.count), total: Double(max(candidates.count, 1)))
                Text("已检测 \(results.count)/\(candidates.count) · 通过 \(passed.count) · 待验证 \(needVerification.count) · 失败 \(failed.count)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if !running.isEmpty {
                    Text("正在检测：" + candidates.filter { running.contains($0.bookSourceUrl) }.map(\.bookSourceName).joined(separator: "、"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            if isRunning {
                Button("暂停检测", systemImage: "pause.fill", role: .destructive) { stop() }
            } else {
                Button(results.isEmpty ? "开始检测" : "继续检测（剩 \(remaining.count) 个）", systemImage: "play.fill") { start() }
                    .disabled(remaining.isEmpty)
            }
            Picker("同时检测", selection: $concurrency) {
                ForEach([2, 4, 6, 8], id: \.self) { Text("\($0) 个").tag($0) }
            }
            .disabled(isRunning)
            Picker("每个书源最多等", selection: $timeoutSeconds) {
                ForEach([30, 45, 60, 90], id: \.self) { Text("\($0) 秒").tag($0) }
            }
            .disabled(isRunning)
        } footer: {
            Text("检测时屏幕会保持常亮。切到后台会暂停，回来点「继续检测」即可。")
        }
    }

    private var verificationSection: some View {
        Section {
            Button(isVerifyingAll ? "正在逐个验证…" : "逐个验证（\(needVerification.count) 个）", systemImage: "checkmark.shield") {
                Task { await verifyAll() }
            }
            .disabled(isVerifyingAll || isRunning)
            ForEach(needVerification, id: \.bookSourceUrl) { source in
                HStack {
                    sourceLabel(source, detail: "需要人机验证")
                    Spacer()
                    if running.contains(source.bookSourceUrl) {
                        ProgressView()
                    } else {
                        Button("去验证") { Task { await verify(source) } }
                            .buttonStyle(.bordered)
                            .disabled(isVerifyingAll)
                    }
                }
            }
        } header: {
            Text("待验证")
        } footer: {
            Text("在弹出的网页里完成验证（点「我是人类」之类），回来会自动重新检测这个书源。")
        }
    }

    private var passedSection: some View {
        Section("通过（\(passed.count)）") {
            ForEach(passed, id: \.bookSourceUrl) { source in
                sourceLabel(source, detail: results[source.bookSourceUrl].map { "\($0.milliseconds / 1000) 秒" } ?? "")
            }
        }
    }

    private var failedSection: some View {
        Section {
            NavigationLink("查看失败的书源（\(failed.count)）") {
                List(failed, id: \.bookSourceUrl) { source in
                    HStack {
                        sourceLabel(source, detail: results[source.bookSourceUrl]?.reason ?? "")
                        Spacer()
                        Button("重测") { Task { await recheck(source) } }
                            .buttonStyle(.bordered)
                            .disabled(running.contains(source.bookSourceUrl))
                    }
                }
                .navigationTitle("失败的书源")
            }
        }
    }

    private func sourceLabel(_ source: BookSource, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(source.bookSourceName).lineLimit(1)
            Text(detail.isEmpty ? source.bookSourceUrl : "\(detail) · \(source.bookSourceUrl)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    // MARK: - Loading

    private func loadCandidates(forceDownload: Bool) async {
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        results = CandidateCheckStore.load()
        if !forceDownload, let cached = CandidateCheckStore.cachedCandidates(), !cached.isEmpty {
            candidates = cached
            return
        }
        do {
            let response = try await env.httpClient.fetch(HTTPRequest(url: Self.candidatesURL, timeout: 120))
            guard response.statusCode == 200 else { throw CandidateLoadError.http(response.statusCode) }
            let data = response.rawBody ?? Data(response.body.utf8)
            let decoded = try BookSourceImportDecoder.decode(from: data)
            guard !decoded.isEmpty else { throw CandidateLoadError.empty }
            candidates = decoded
            CandidateCheckStore.cacheCandidates(data)
        } catch {
            if let cached = CandidateCheckStore.cachedCandidates(), !cached.isEmpty {
                candidates = cached
            } else {
                loadError = "候选列表下载失败：\(FriendlyError.message(for: error))"
            }
        }
    }

    private enum CandidateLoadError: Error, CustomStringConvertible {
        case http(Int), empty
        var description: String {
            switch self {
            case .http(let code): return "服务器返回 \(code)"
            case .empty: return "列表是空的"
            }
        }
    }

    // MARK: - Running

    private func start() {
        guard !isRunning else { return }
        let queue = remaining
        guard !queue.isEmpty else { return }
        isRunning = true
        UIApplication.shared.isIdleTimerDisabled = true
        let httpClient = env.httpClient
        let limit = concurrency
        let timeout = TimeInterval(timeoutSeconds)
        runTask = Task {
            await withTaskGroup(of: SourceHealthResult.self) { group in
                var iterator = queue.makeIterator()
                func addNext() {
                    guard let source = iterator.next() else { return }
                    running.insert(source.bookSourceUrl)
                    group.addTask { await SourceHealthCheck.check(source, httpClient: httpClient, timeout: timeout) }
                }
                for _ in 0..<limit { addNext() }
                while let result = await group.next() {
                    record(result)
                    if Task.isCancelled { break }
                    addNext()
                }
                group.cancelAll()
            }
            finishRun()
        }
    }

    private func stop() {
        runTask?.cancel()
        runTask = nil
        finishRun()
    }

    private func finishRun() {
        isRunning = false
        running = []
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func record(_ result: SourceHealthResult) {
        let url = result.source.bookSourceUrl
        running.remove(url)
        // A check cut short by 暂停 isn't a real answer -- leave the source for next time.
        if Task.isCancelled && !result.isHealthy && result.verificationURL == nil { return }
        liveResults[url] = result
        results[url] = CandidateCheckRecord(result)
        CandidateCheckStore.save(results)
    }

    private func recheck(_ source: BookSource) async {
        running.insert(source.bookSourceUrl)
        let result = await SourceHealthCheck.check(source, httpClient: env.httpClient, timeout: TimeInterval(timeoutSeconds))
        record(result)
    }

    /// Opens the challenge page in the in-app browser; once it's passed, re-checks the source.
    @discardableResult
    private func verify(_ source: BookSource) async -> Bool {
        guard let url = results[source.bookSourceUrl]?.verificationURL else { return false }
        let request = HumanVerificationRequest(url: url, userAgent: source.parsedHeaders()["User-Agent"])
        let passedChallenge = await WebVerificationCenter.shared.verify(request)
        guard passedChallenge else { return false }
        await recheck(source)
        return true
    }

    private func verifyAll() async {
        isVerifyingAll = true
        defer { isVerifyingAll = false }
        for source in needVerification {
            // Closing a challenge without passing it stops the round.
            guard await verify(source) else { break }
        }
    }

    // MARK: - Report

    private var reportText: String {
        let summaries = candidates.compactMap { source -> SourceHealthResult? in
            guard let record = results[source.bookSourceUrl] else { return nil }
            return liveResults[source.bookSourceUrl] ?? record.asResult(source: source)
        }
        return CandidateCheckReport.render(summaries, total: candidates.count)
    }

    private func copyReport() {
        UIPasteboard.general.string = reportText
        message = "检测报告已复制（通过 \(passed.count) 个），直接粘贴发给我就行。"
    }

    private func importPassed() async {
        var sources = passed
        for index in sources.indices {
            sources[index].enabled = true
            if (sources[index].bookSourceGroup ?? "").isEmpty { sources[index].bookSourceGroup = "候选检测通过" }
            if let ms = results[sources[index].bookSourceUrl]?.milliseconds { sources[index].respondTime = ms }
        }
        let outcome = try? await env.bookSourceStore.importSources(sources)
        message = "已加入 \(outcome?.inserted ?? 0) 个，更新 \(outcome?.updated ?? 0) 个书源。"
    }
}

/// What's kept per checked candidate between visits.
struct CandidateCheckRecord: Codable, Equatable {
    var ok: Bool
    var milliseconds: Int
    var reason: String
    var verificationURL: String?

    init(_ result: SourceHealthResult) {
        ok = result.isHealthy
        milliseconds = result.elapsedMilliseconds
        if let failure = result.firstFailure {
            reason = "\(failure.stage.displayName)：\(failure.detail.prefix(80))"
        } else {
            reason = ""
        }
        verificationURL = result.isHealthy ? nil : result.verificationURL
    }

    /// Enough of a result to rebuild the report after the app was closed.
    func asResult(source: BookSource) -> SourceHealthResult {
        let stages: [SourceValidationStageResult]
        if ok {
            stages = SourceHealthCheck.coreStages.map { SourceValidationStageResult(stage: $0, success: true, detail: "") }
        } else {
            stages = [SourceValidationStageResult(stage: .search, success: false, detail: reason, verificationURL: verificationURL)]
        }
        return SourceHealthResult(source: source, stageResults: stages, keyword: "", elapsedMilliseconds: milliseconds)
    }
}

/// Files in Application Support: the downloaded candidate list and the per-source results.
enum CandidateCheckStore {
    private static var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CandidateCheck", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var resultsURL: URL { directory.appendingPathComponent("results.json") }
    private static var candidatesURL: URL { directory.appendingPathComponent("candidates.json") }

    static func load() -> [String: CandidateCheckRecord] {
        guard let data = try? Data(contentsOf: resultsURL) else { return [:] }
        return (try? JSONDecoder().decode([String: CandidateCheckRecord].self, from: data)) ?? [:]
    }

    static func save(_ results: [String: CandidateCheckRecord]) {
        guard let data = try? JSONEncoder().encode(results) else { return }
        try? data.write(to: resultsURL, options: .atomic)
    }

    static func cachedCandidates() -> [BookSource]? {
        guard let data = try? Data(contentsOf: candidatesURL) else { return nil }
        return try? BookSourceImportDecoder.decode(from: data)
    }

    static func cacheCandidates(_ data: Data) {
        try? data.write(to: candidatesURL, options: .atomic)
    }
}
