import SwiftUI
import BookSourceModel
import WebBookOrchestrator
import RuleEngine
import Persistence

/// Searches other enabled sources by book title and groups the results (reusing the same
/// `SearchResultGrouper`/`GroupedSearchResult` machinery `GlobalSearchView` uses), splitting them
/// into "同一本书" (exact name+author match -- genuine alternate sources for switching) and "其他相关结果"
/// (everything else the title search turned up). Earlier version only ever showed exact matches,
/// which meant a book that only existed on one source was simply unfindable here; real-device
/// feedback specifically asked for the broader "what else is out there" discovery this section
/// provides, matching Legado's own change-source screen (which shows near-matches too, not just
/// exact ones).
struct ChangeSourceView: View {
    let currentBookSourceUrl: String
    let bookName: String
    let bookAuthor: String?
    let onSourceSelected: (BookSource, SearchResult) async -> Void

    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var sources: [BookSource] = []
    @State private var groups: [GroupedSearchResult] = []
    @State private var isSearching = false
    @State private var hasSearchedOnce = false
    @State private var isSwitching = false
    @State private var pickerGroup: GroupedSearchResult?
    // Real usage feedback (a Legado-comparison pass): with several exact-match sources to pick
    // from, there was no way to tell which one actually has the most chapters -- Legado's own
    // change-source screen fetches each candidate's TOC to compare completeness (word/chapter
    // count), the standard way to pick "which mirror has the fullest translation" instead of
    // guessing from the source name alone. `SearchResult.wordCount` (already shown on each card)
    // is the *source's own self-reported* figure -- inconsistent formatting across sources, and
    // sometimes just stale -- so this fetches the real, current chapter count instead. Keyed by
    // `bookUrl` (unique per candidate within one picker sheet), not `bookSourceUrl` (`bookUrl`
    // is what `SearchResult` actually varies by; a source could theoretically be re-used, though
    // that doesn't happen in practice here).
    @State private var chapterCounts: [String: Int] = [:]
    @State private var isLoadingChapterCounts = false
    // Legado's change-source extras: a stop button, progress that names the source that just
    // finished, results reused from a recent search, and per-source thumbs up/down that drive the
    // candidate order.
    @State private var searchTask: Task<Void, Never>?
    @State private var searchProgress: (done: Int, total: Int)?
    @State private var lastFinishedSourceName: String?
    @State private var cachedAt: Date?
    @State private var bookScores: [String: Int] = [:]
    @State private var sourceScores: [String: Int] = [:]

    /// What's listed: every result except the source the book is on right now (it's searched
    /// too, so that after switching away it shows up here like any other).
    private var visibleGroups: [GroupedSearchResult] {
        ChangeSourceSearchState.hiding(sourceUrl: currentBookSourceUrl, in: groups)
    }
    private var exactGroups: [GroupedSearchResult] {
        visibleGroups.filter(isExactMatch)
    }
    private var otherGroups: [GroupedSearchResult] {
        visibleGroups.filter { !isExactMatch($0) }
    }

    var body: some View {
        List {
            if !exactGroups.isEmpty {
                Section("同一本书") {
                    ForEach(exactGroups) { group in
                        resultRow(group)
                    }
                }
            }
            if !otherGroups.isEmpty {
                Section("其他相关结果") {
                    ForEach(otherGroups) { group in
                        resultRow(group)
                    }
                }
            }
        }
        .overlay {
            if isSearching && visibleGroups.isEmpty {
                ProgressView("正在其他书源里查找…")
            } else if isSwitching {
                ProgressView("正在切换…")
            } else if hasSearchedOnce && !isSearching && visibleGroups.isEmpty {
                ContentUnavailableView(
                    "没有找到其他源", systemImage: "arrow.triangle.2.circlepath",
                    description: Text("已启用的其他书源里没搜到相关结果")
                )
            }
        }
        .navigationTitle("换源")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if isSearching {
                    Button("停止") { searchTask?.cancel() }
                } else {
                    Button("重新搜索") { startSearch(useCache: false) }
                        .disabled(isSwitching)
                }
            }
        }
        .safeAreaInset(edge: .bottom) { statusBar }
        .sheet(item: $pickerGroup) { group in
            NavigationStack {
                List(rankedEntries(for: group)) { entry in
                    candidateRow(entry)
                }
                .overlay {
                    if isLoadingChapterCounts {
                        VStack {
                            Spacer()
                            HStack {
                                Spacer()
                                ProgressView("正在比较章节数…").font(.caption)
                                Spacer()
                            }
                            .padding(.bottom, 8)
                        }
                        .allowsHitTesting(false)
                    }
                }
                .navigationTitle(group.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { pickerGroup = nil }
                    }
                }
            }
            .task(id: group.id) { await loadChapterCounts(for: group) }
        }
        .onAppear { if searchTask == nil { startSearch(useCache: true) } }
        .onDisappear { searchTask?.cancel() }
    }

    @ViewBuilder
    private var statusBar: some View {
        if isSearching, let searchProgress {
            VStack(spacing: 4) {
                ProgressView(value: Double(searchProgress.done), total: Double(max(searchProgress.total, 1)))
                Text("已搜索 \(searchProgress.done)/\(searchProgress.total) 个书源" + (lastFinishedSourceName.map { " · \($0)" } ?? ""))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        } else if let cachedAt, !isSwitching {
            HStack {
                Text("显示的是 \(cachedAt.formatted(.relative(presentation: .named))) 的搜索结果")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重新搜索") { startSearch(useCache: false) }
                    .font(.caption)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    private func candidateRow(_ entry: SearchResult) -> some View {
        let score = bookScores[entry.bookSourceUrl] ?? 0
        let marker = score > 0 ? " 👍" : (score < 0 ? " 👎" : "")
        return Button {
            pickerGroup = nil
            switchTo(entry)
        } label: {
            BookResultCard(
                name: entry.name, author: entry.author, coverUrl: entry.coverUrl,
                wordCount: entry.wordCount, lastChapter: entry.lastChapter, intro: entry.intro,
                trailingLabel: entry.bookSourceName + marker,
                compatibilityIssueCount: compatibilityIssueCount(for: entry),
                chapterCount: chapterCounts[entry.bookUrl]
            )
        }
        .disabled(isSwitching)
        .contextMenu {
            Button { Task { await setScore(1, for: entry) } } label: { Label("好评（排到前面）", systemImage: "hand.thumbsup") }
            Button { Task { await setScore(-1, for: entry) } } label: { Label("差评（排到后面）", systemImage: "hand.thumbsdown") }
            if score != 0 {
                Button { Task { await setScore(0, for: entry) } } label: { Label("清除评分", systemImage: "xmark.circle") }
            }
        }
        .swipeActions(edge: .leading) {
            Button { Task { await setScore(score > 0 ? 0 : 1, for: entry) } } label: {
                Label(score > 0 ? "取消好评" : "好评", systemImage: "hand.thumbsup")
            }
            .tint(.green)
        }
        .swipeActions(edge: .trailing) {
            Button { Task { await setScore(score < 0 ? 0 : -1, for: entry) } } label: {
                Label(score < 0 ? "取消差评" : "差评", systemImage: "hand.thumbsdown")
            }
            .tint(.orange)
        }
    }

    private func setScore(_ score: Int, for entry: SearchResult) async {
        try? await env.sourceScoreStore.setBookScore(origin: entry.bookSourceUrl, name: bookName, author: bookAuthor, score: score)
        await loadScores()
    }

    private func loadScores() async {
        let snapshot = await env.sourceScoreStore.snapshot(origins: sources.map(\.bookSourceUrl), name: bookName, author: bookAuthor)
        bookScores = snapshot.book
        sourceScores = snapshot.source
    }

    private func startSearch(useCache: Bool) {
        searchTask?.cancel()
        searchTask = Task { await search(useCache: useCache) }
    }

    /// The user's own votes first, then each source's accumulated score, then the most chapters
    /// (once fetched), then relevance order -- see `ChangeSourceRanking`.
    private func rankedEntries(for group: GroupedSearchResult) -> [SearchResult] {
        let byKey = Dictionary(group.entries.map { ($0.bookUrl, $0) }, uniquingKeysWith: { first, _ in first })
        let order = ChangeSourceRanking.order(group.entries.map { entry in
            ChangeSourceRanking.Candidate(
                key: entry.bookUrl,
                bookScore: bookScores[entry.bookSourceUrl] ?? 0,
                sourceScore: sourceScores[entry.bookSourceUrl] ?? 0,
                chapterCount: chapterCounts[entry.bookUrl]
            )
        })
        return order.compactMap { byKey[$0] }
    }

    /// Fetches every candidate's TOC concurrently (bounded to this one group's entries, typically a
    /// handful -- not a whole-library sweep) purely to compare `chapters.count`; the chapters
    /// themselves are discarded once counted; `switchTo`'s own real TOC fetch (via
    /// `onSourceSelected`) still happens fresh afterward. Two real requests per candidate, not one:
    /// `SearchResult.bookUrl` is the book's *detail* page, not its TOC -- same two-step
    /// info-then-toc fetch (and the same `bookInfo?.tocUrl ?? match.bookUrl` fallback for a source
    /// whose detail-fetch fails) `ShelfView.switchSource` already uses when actually committing a
    /// source switch, just discarding the info instead of building a `ShelfBook` from it.
    private func loadChapterCounts(for group: GroupedSearchResult) async {
        isLoadingChapterCounts = true
        // Extracted once, on the MainActor, before entering the task group -- `env` itself is
        // `@MainActor`-isolated (see `AppEnvironment`), so it can't be touched from inside a child
        // task the way `httpClient` (a plain `Sendable` value once extracted) can. Matches
        // `MultiSourceSearchService.search`'s own established idiom of reading `env.httpClient` once
        // at the call site rather than inside `withTaskGroup`.
        let httpClient = env.httpClient
        await withTaskGroup(of: (String, Int?).self) { taskGroup in
            for entry in group.entries {
                guard chapterCounts[entry.bookUrl] == nil,
                      let source = sources.first(where: { $0.bookSourceUrl == entry.bookSourceUrl }) else { continue }
                taskGroup.addTask {
                    let bookInfo = try? await BookInfoService.fetchBookInfo(source: source, bookURL: entry.bookUrl, httpClient: httpClient)
                    let tocUrl = bookInfo?.tocUrl ?? entry.bookUrl
                    let chapters = try? await TocService.fetchChapterList(source: source, tocURL: tocUrl, httpClient: httpClient)
                    return (entry.bookUrl, chapters?.count)
                }
            }
            for await (bookUrl, count) in taskGroup {
                if let count { chapterCounts[bookUrl] = count }
            }
        }
        isLoadingChapterCounts = false
    }

    @ViewBuilder
    private func resultRow(_ group: GroupedSearchResult) -> some View {
        Button {
            if group.sourceCount > 1 {
                pickerGroup = group
            } else {
                switchTo(group.entries[0])
            }
        } label: {
            BookResultCard(
                name: group.name, author: group.author, coverUrl: group.coverUrl, wordCount: group.wordCount,
                lastChapter: group.lastChapter, intro: group.intro,
                trailingLabel: group.sourceCount > 1 ? "共 \(group.sourceCount) 个源" : group.entries[0].bookSourceName,
                // Only meaningful for a single known candidate -- a multi-source group's badge would
                // have to represent several different sources at once, which the picker sheet (once
                // opened) already shows per-candidate instead.
                compatibilityIssueCount: group.sourceCount == 1 ? compatibilityIssueCount(for: group.entries[0]) : 0
            )
        }
        .disabled(isSwitching)
    }

    /// A pure, network-free static parse of the candidate's own rule strings -- same
    /// `CapabilityScanner` already used for `SourceLibraryView`'s badge and (inline, per-row, same
    /// reasoning as here) `GlobalSearchView.BookSourcePickerView`'s. Cheap enough to call directly
    /// from a row builder: this view's candidate lists are always "however many sources matched this
    /// one book," never hundreds.
    private func compatibilityIssueCount(for entry: SearchResult) -> Int {
        guard let source = sources.first(where: { $0.bookSourceUrl == entry.bookSourceUrl }) else { return 0 }
        return CapabilityScanner.scan(source).issues.count
    }

    private func search(useCache: Bool) async {
        let all = (try? await env.bookSourceStore.enabled()) ?? []
        sources = all
        await loadScores()
        // Real bug found comparing against Legado: candidates used to be filtered only by URL, so a
        // same-titled result on an audio (`bookSourceType == 1`) or manga (`== 2`) source could be
        // offered as a "换源" target for a book still open in the text reader -- switching would feed
        // that source's rule output straight into `ReaderView` as prose. `?? 0` (text) is the safe
        // fallback if `currentBookSourceUrl` somehow isn't found among enabled sources: every current
        // caller of this view (reader/detail/shelf) only ever opens it for a text book.
        let currentType = all.first(where: { $0.bookSourceUrl == currentBookSourceUrl })?.bookSourceType ?? 0
        // The source the book is on now is searched too (and hidden from the list), so the results
        // stay valid after switching -- see `ChangeSourceSearchState`.
        let candidates = all.filter { $0.bookSourceType == currentType }
        let cacheKey = ChangeSourceSearchState.key(name: bookName, author: bookAuthor, sourceType: currentType)
        var state = ChangeSourceSearchState()
        if useCache, let cached = env.changeSourceCache.value(for: cacheKey) {
            state = cached.value
            cachedAt = cached.storedAt
        } else {
            cachedAt = nil
        }
        groups = state.groups
        let remaining = state.remaining(candidates)
        guard !remaining.isEmpty else {
            hasSearchedOnce = true
            return
        }

        isSearching = true
        searchProgress = (done: candidates.count - remaining.count, total: candidates.count)
        let stream = MultiSourceSearchService.search(sources: remaining, keyword: bookName, httpClient: env.httpClient)
        // Cancelling `searchTask` ("停止", or leaving the screen) ends this loop early; the stream's
        // `onTermination` cancels the in-flight requests. Every answer is saved as it arrives, so
        // the next open carries on with the sources that hadn't answered yet.
        for await outcome in stream {
            state.record(outcome.results, from: outcome.source.bookSourceUrl)
            groups = state.groups
            env.changeSourceCache.store(state, for: cacheKey)
            searchProgress = (done: (searchProgress?.done ?? 0) + 1, total: candidates.count)
            lastFinishedSourceName = outcome.source.bookSourceName
        }
        groups = groups.rankedByRelevance(query: bookName)
        state.groups = groups
        env.changeSourceCache.store(state, for: cacheKey)
        isSearching = false
        searchProgress = nil
        lastFinishedSourceName = nil
        hasSearchedOnce = true
    }

    /// Real bug found comparing against Legado: this used to require raw string equality (`==`) on
    /// author after only whitespace trimming, so a source reporting "金庸 著" or "作者：金庸" failed
    /// the check and a genuinely valid alternate source got bucketed into "其他相关结果". Legado
    /// normalizes author via `AppPattern.authorRegex` (`^\s*作\s*者[:：\s]+|\s+著`) then matches with
    /// substring containment, not equality -- mirrored here on both sides (not just one), since
    /// either the known book's author or the search result's could carry the decoration depending on
    /// which source it originally came from.
    private static func normalizedAuthor(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = result.range(of: #"^\s*作\s*者[:：\s]+"#, options: .regularExpression) {
            result.removeSubrange(range)
        }
        if let range = result.range(of: #"\s+著$"#, options: .regularExpression) {
            result.removeSubrange(range)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isExactMatch(_ group: GroupedSearchResult) -> Bool {
        let nameMatches = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            == bookName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let bookAuthor, !bookAuthor.isEmpty else { return nameMatches }
        guard let groupAuthor = group.author, !groupAuthor.isEmpty else { return false }
        let cleanedGroup = Self.normalizedAuthor(groupAuthor)
        let cleanedTarget = Self.normalizedAuthor(bookAuthor)
        return nameMatches && (cleanedGroup.contains(cleanedTarget) || cleanedTarget.contains(cleanedGroup))
    }

    private func switchTo(_ match: SearchResult) {
        guard let newSource = sources.first(where: { $0.bookSourceUrl == match.bookSourceUrl }) else { return }
        isSwitching = true
        Task {
            await onSourceSelected(newSource, match)
            isSwitching = false
            dismiss()
        }
    }
}
