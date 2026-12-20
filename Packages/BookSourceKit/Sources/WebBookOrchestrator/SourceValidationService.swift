import Foundation
import BookSourceModel
import NetworkClient

/// How far into the search -> detail -> toc -> content pipeline a batch source check goes --
/// ordered so `depth >= stage` reads naturally as "this run was configured to reach at least this
/// far". Matches `SourceDebugView`'s existing single-source, four-step pipeline, just run across
/// many sources at once and stoppable early instead of always running all four steps.
///
/// `.domain`/`.explore` are independent side-checks, not more of that depth chain -- mirroring
/// Legado's own `CheckSourceService` (`CheckSource.checkDomain`/`checkDiscovery` are separate
/// boolean toggles, not additional depth levels): `.domain` always runs first regardless of `depth`
/// (a source whose base URL isn't even reachable makes the rest of the check moot), and `.explore`
/// always runs whenever the source has a non-blank `exploreUrl`, independent of how deep `depth`
/// goes into the search chain. `depthOptions` is what `SourceCheckView`'s depth picker actually
/// offers, keeping these two out of that picker.
public enum SourceValidationStage: Int, CaseIterable, Comparable, Sendable {
    case domain, search, detail, toc, content, explore

    public static func < (lhs: SourceValidationStage, rhs: SourceValidationStage) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayName: String {
        switch self {
        case .domain: return "域名可达性"
        case .search: return "搜索"
        case .detail: return "详情"
        case .toc: return "目录"
        case .content: return "正文"
        case .explore: return "发现页"
        }
    }

    public static var depthOptions: [SourceValidationStage] { [.search, .detail, .toc, .content] }
}

public struct SourceValidationStageResult: Equatable, Sendable {
    public var stage: SourceValidationStage
    public var success: Bool
    public var detail: String
    /// Set when this stage failed on a 人机验证 (Cloudflare-style) challenge: the page to open in
    /// the in-app browser so the user can pass it and the check can be re-run.
    public var verificationURL: String?

    public init(stage: SourceValidationStage, success: Bool, detail: String, verificationURL: String? = nil) {
        self.stage = stage
        self.success = success
        self.detail = detail
        self.verificationURL = verificationURL
    }

    /// A failed stage, remembering the challenge page when the failure was a 人机验证.
    static func failure(_ stage: SourceValidationStage, _ error: Error) -> SourceValidationStageResult {
        if case let HTTPClientError.humanVerificationRequired(url, _)? = error as? HTTPClientError {
            return SourceValidationStageResult(stage: stage, success: false, detail: "需要人机验证", verificationURL: url)
        }
        return SourceValidationStageResult(stage: stage, success: false, detail: "\(error)")
    }
}

public struct SourceValidationOutcome: Equatable, Sendable {
    public var source: BookSource
    public var stageResults: [SourceValidationStageResult]
    /// How long this source's whole check took, wall-clock -- measured by `validate(sources:...)`
    /// around the call to `validateOne` (not threaded through its several early-return points),
    /// since that's simpler than touching every one of them. Feeds `SourceCheckView`'s write-back
    /// into `BookSource.respondTime`, matching Legado's own `CheckSourceService` timing its checks
    /// the same way and using the result to sort the source list by real-world speed.
    public var elapsedMilliseconds: Int

    public init(source: BookSource, stageResults: [SourceValidationStageResult], elapsedMilliseconds: Int = 0) {
        self.source = source
        self.stageResults = stageResults
        self.elapsedMilliseconds = elapsedMilliseconds
    }

    public var isFullyPassing: Bool { !stageResults.isEmpty && stageResults.allSatisfy(\.success) }
}

/// Batch version of `SourceDebugView`'s single-source pipeline walk -- every source runs the same
/// steps concurrently (matching `MultiSourceSearchService`'s existing unbounded-per-source
/// concurrency model), streaming each source's outcome back as it finishes.
public enum SourceValidationService {
    /// `maxConcurrent` caps how many sources are checked at once (unlimited by default; the app's
    /// batch check uses a handful so a phone isn't opening hundreds of connections together).
    public static func validate(
        sources: [BookSource], keyword: String, depth: SourceValidationStage, httpClient: HTTPClient,
        maxConcurrent: Int = .max
    ) -> AsyncStream<SourceValidationOutcome> {
        AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: SourceValidationOutcome.self) { group in
                    var iterator = sources.makeIterator()
                    func addNext() -> Bool {
                        guard let source = iterator.next() else { return false }
                        group.addTask {
                            let start = Date()
                            var outcome = await validateOne(source: source, keyword: keyword, depth: depth, httpClient: httpClient)
                            outcome.elapsedMilliseconds = Int(Date().timeIntervalSince(start) * 1000)
                            return outcome
                        }
                        return true
                    }
                    var started = 0
                    while started < max(maxConcurrent, 1), addNext() { started += 1 }
                    while let outcome = await group.next() {
                        continuation.yield(outcome)
                        if Task.isCancelled { break }
                        _ = addNext()
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Domain check runs first and aborts everything else on failure (matching Legado's own
    /// `doCheckSource`, which throws immediately if `isDomainReachable` fails) -- there's no point
    /// running the rest of the pipeline against a source whose base URL doesn't even respond. The
    /// search->detail->toc->content chain and the explore check both then run independently of each
    /// other: a failure partway through the depth chain doesn't skip the explore check, matching how
    /// Legado's `checkDiscovery` is its own independent step, not gated on the search chain
    /// succeeding.
    private static func validateOne(
        source: BookSource, keyword: String, depth: SourceValidationStage, httpClient: HTTPClient
    ) async -> SourceValidationOutcome {
        var results: [SourceValidationStageResult] = []

        let domainResult = await checkDomainReachable(source: source, httpClient: httpClient)
        results.append(domainResult)
        guard domainResult.success else {
            return SourceValidationOutcome(source: source, stageResults: results)
        }

        await runSearchChain(source: source, keyword: keyword, depth: depth, httpClient: httpClient, into: &results)

        if let exploreResult = await checkExplore(source: source, httpClient: httpClient) {
            results.append(exploreResult)
        }

        return SourceValidationOutcome(source: source, stageResults: results)
    }

    /// Any non-throwing response (regardless of status code) counts as "reachable" -- even a
    /// 404/403 on the bare base URL still proves DNS resolution, TCP connect, and TLS handshake all
    /// succeeded, which is what "domain reachable" actually means here, distinct from "this exact
    /// page returned valid content."
    private static func checkDomainReachable(source: BookSource, httpClient: HTTPClient) async -> SourceValidationStageResult {
        do {
            _ = try await httpClient.fetch(HTTPRequest(url: source.bookSourceUrl))
            return SourceValidationStageResult(stage: .domain, success: true, detail: "可访问")
        } catch HTTPClientError.humanVerificationRequired {
            // The site answered -- with a challenge page, which the later stages will report.
            return SourceValidationStageResult(stage: .domain, success: true, detail: "可访问（需要人机验证）")
        } catch {
            return SourceValidationStageResult(stage: .domain, success: false, detail: "\(error)")
        }
    }

    /// `nil` (not a failing result) when the source has no `exploreUrl` at all -- that's "doesn't
    /// offer 发现," not "发现 is broken," the same distinction `ExploreView.reloadSources` already
    /// draws when deciding which sources even show up there.
    private static func checkExplore(source: BookSource, httpClient: HTTPClient) async -> SourceValidationStageResult? {
        let exploreUrl = source.exploreUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !exploreUrl.isEmpty else { return nil }
        guard let kind = SourceFetcher.exploreKinds(for: source).first(where: {
            !$0.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else {
            return SourceValidationStageResult(stage: .explore, success: false, detail: "没有可用的发现分类")
        }
        do {
            let exploreResults = try await ExploreService.fetchExploreList(source: source, exploreURL: kind.url, httpClient: httpClient)
            return SourceValidationStageResult(
                stage: .explore, success: !exploreResults.isEmpty, detail: "\(kind.name): \(exploreResults.count) 个结果"
            )
        } catch {
            return SourceValidationStageResult(stage: .explore, success: false, detail: "\(kind.name): \(error)")
        }
    }

    private static func runSearchChain(
        source: BookSource, keyword: String, depth: SourceValidationStage, httpClient: HTTPClient,
        into results: inout [SourceValidationStageResult]
    ) async {
        let searchResults: [SearchResult]
        do {
            searchResults = try await SearchService.search(source: source, keyword: keyword, httpClient: httpClient)
            results.append(SourceValidationStageResult(stage: .search, success: !searchResults.isEmpty, detail: "\(searchResults.count) 个结果"))
        } catch {
            results.append(.failure(.search, error))
            return
        }
        guard depth >= .detail, let firstResult = searchResults.first else { return }

        let bookInfo: BookInfo
        do {
            bookInfo = try await BookInfoService.fetchBookInfo(
                source: source, bookURL: firstResult.bookUrl, httpClient: httpClient,
                book: ["name": firstResult.name, "author": firstResult.author ?? "", "bookUrl": firstResult.bookUrl]
            )
            results.append(SourceValidationStageResult(stage: .detail, success: true, detail: bookInfo.name ?? "?"))
        } catch {
            results.append(.failure(.detail, error))
            return
        }
        guard depth >= .toc else { return }

        let chapters: [BookChapter]
        do {
            chapters = try await TocService.fetchChapterList(
                source: source, tocURL: bookInfo.tocUrl, httpClient: httpClient,
                book: ["name": bookInfo.name ?? firstResult.name, "author": bookInfo.author ?? "", "bookUrl": firstResult.bookUrl]
            )
            results.append(SourceValidationStageResult(stage: .toc, success: !chapters.isEmpty, detail: "\(chapters.count) 章"))
        } catch {
            results.append(.failure(.toc, error))
            return
        }
        guard depth >= .content, let firstChapter = chapters.first(where: { !$0.isVolume }) ?? chapters.first else { return }

        do {
            let content = try await ContentService.fetchContent(
                source: source, chapter: firstChapter, httpClient: httpClient,
                book: ["name": bookInfo.name ?? firstResult.name, "bookUrl": firstResult.bookUrl, "tocUrl": bookInfo.tocUrl]
            )
            results.append(SourceValidationStageResult(stage: .content, success: !content.text.isEmpty, detail: "\(content.text.count) 字"))
        } catch {
            results.append(.failure(.content, error))
        }
    }
}

/// The whole-source health check the 官方书源 survey uses, shared with the app's on-phone check so
/// both judge a source the same way: search -> detail -> toc -> content must all pass (发现 doesn't
/// count), searching "我的" first and "斗罗大陆" when that finds nothing, with a per-source time
/// limit.
public struct SourceHealthResult: Sendable {
    public var source: BookSource
    public var stageResults: [SourceValidationStageResult]
    public var keyword: String
    public var elapsedMilliseconds: Int
    public var timedOut: Bool

    public init(
        source: BookSource, stageResults: [SourceValidationStageResult], keyword: String,
        elapsedMilliseconds: Int, timedOut: Bool = false
    ) {
        self.source = source
        self.stageResults = stageResults
        self.keyword = keyword
        self.elapsedMilliseconds = elapsedMilliseconds
        self.timedOut = timedOut
    }

    public var isHealthy: Bool { SourceHealthCheck.isHealthy(stageResults) }

    /// The challenge page to pass before re-checking, when a core stage hit 人机验证.
    public var verificationURL: String? {
        stageResults.first { $0.stage != .explore && $0.verificationURL != nil }?.verificationURL
    }

    /// The first core stage that failed (or is missing), for a one-line reason.
    public var firstFailure: SourceValidationStageResult? {
        if timedOut { return SourceValidationStageResult(stage: .domain, success: false, detail: "超时") }
        for stage in SourceHealthCheck.coreStages {
            guard let result = stageResults.first(where: { $0.stage == stage }) else {
                return SourceValidationStageResult(stage: stage, success: false, detail: "没有执行到")
            }
            if !result.success { return result }
        }
        return nil
    }
}

public enum SourceHealthCheck {
    public static let coreStages: [SourceValidationStage] = [.domain, .search, .detail, .toc, .content]
    public static let keywords = ["我的", "斗罗大陆"]

    public static func isHealthy(_ stages: [SourceValidationStageResult]) -> Bool {
        coreStages.allSatisfy { stage in stages.contains { $0.stage == stage && $0.success } }
    }

    /// One source, with the keyword fallback and a time limit.
    public static func check(_ source: BookSource, httpClient: HTTPClient, timeout: TimeInterval = 90) async -> SourceHealthResult {
        let start = Date()
        let finished: SourceHealthResult? = await withTaskGroup(of: SourceHealthResult?.self) { group in
            group.addTask {
                var keyword = keywords[0]
                var stages = await runOnce(source, keyword: keyword, httpClient: httpClient)
                for fallback in keywords.dropFirst() {
                    guard let search = stages.first(where: { $0.stage == .search }),
                          !search.success, search.detail.hasPrefix("0 ") else { break }
                    keyword = fallback
                    stages = await runOnce(source, keyword: keyword, httpClient: httpClient)
                }
                return SourceHealthResult(
                    source: source, stageResults: stages, keyword: keyword,
                    elapsedMilliseconds: Int(Date().timeIntervalSince(start) * 1000)
                )
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(timeout, 1) * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        return finished ?? SourceHealthResult(
            source: source, stageResults: [], keyword: keywords[0],
            elapsedMilliseconds: Int(Date().timeIntervalSince(start) * 1000), timedOut: true
        )
    }

    /// Many sources, at most `concurrency` at a time (a phone shouldn't open hundreds of
    /// connections -- or hidden browser pages -- at once), in the given order.
    public static func checkAll(
        _ sources: [BookSource], httpClient: HTTPClient, concurrency: Int = 3, timeout: TimeInterval = 90
    ) -> AsyncStream<SourceHealthResult> {
        AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: SourceHealthResult.self) { group in
                    var iterator = sources.makeIterator()
                    for _ in 0..<max(concurrency, 1) {
                        guard let source = iterator.next() else { break }
                        group.addTask { await check(source, httpClient: httpClient, timeout: timeout) }
                    }
                    while let result = await group.next() {
                        if Task.isCancelled { break }
                        continuation.yield(result)
                        if let source = iterator.next() {
                            group.addTask { await check(source, httpClient: httpClient, timeout: timeout) }
                        }
                    }
                    group.cancelAll()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func runOnce(_ source: BookSource, keyword: String, httpClient: HTTPClient) async -> [SourceValidationStageResult] {
        for await outcome in SourceValidationService.validate(sources: [source], keyword: keyword, depth: .content, httpClient: httpClient) {
            return outcome.stageResults
        }
        return []
    }
}

/// The text the on-phone candidate check hands back for merging into the 官方书源 list: a header,
/// then one `PASS<TAB>ms<TAB>bookSourceUrl` line per passing source and `VERIFY<TAB>url` for the
/// ones still waiting on a 人机验证 -- short enough to paste into a chat message.
public enum CandidateCheckReport {
    public static let header = "拾光候选书源检测报告 v1"

    public static func render(_ results: [SourceHealthResult], total: Int) -> String {
        let passing = results.filter(\.isHealthy).sorted { $0.elapsedMilliseconds < $1.elapsedMilliseconds }
        let verify = results.filter { !$0.isHealthy && $0.verificationURL != nil }
        var lines = [header, "已检测 \(results.count)/\(total)，通过 \(passing.count)，待验证 \(verify.count)"]
        lines += passing.map { "PASS\t\($0.elapsedMilliseconds)\t\($0.source.bookSourceUrl)" }
        lines += verify.map { "VERIFY\t\($0.source.bookSourceUrl)" }
        return lines.joined(separator: "\n")
    }

    /// (bookSourceUrl, ms) for every PASS line -- the inverse of `render`.
    public static func passing(in report: String) -> [(url: String, milliseconds: Int)] {
        report.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0] == "PASS", let ms = Int(parts[1]) else { return nil }
            return (String(parts[2]), ms)
        }
    }
}

/// How a finished 书源检测 sorts the sources, for the "only show failures" filter and the
/// 一键处理失败书源 actions. Sources stopped by a 人机验证 are kept apart from real failures --
/// they usually work once verified, so they shouldn't be disabled or deleted with the broken ones.
public struct SourceCheckSummary: Equatable, Sendable {
    public var passed: [String] = []
    public var failed: [String] = []
    public var needsVerification: [String] = []

    public init(_ outcomes: [SourceValidationOutcome]) {
        for outcome in outcomes {
            let url = outcome.source.bookSourceUrl
            if outcome.isFullyPassing {
                passed.append(url)
            } else if outcome.stageResults.contains(where: { !$0.success && $0.verificationURL != nil }) {
                needsVerification.append(url)
            } else {
                failed.append(url)
            }
        }
    }

    /// The comment `SourceCheckView` writes on a source that failed its check; the source list's
    /// 只看检测失败 filter looks for it.
    public static let failureCommentPrefix = "// 校验失败: "

    public static func isMarkedFailed(_ source: BookSource) -> Bool {
        source.bookSourceComment?.hasPrefix(failureCommentPrefix) ?? false
    }

    /// The group failed sources can be filed into (Legado's 失效).
    public static let failedGroup = "失效"
}
