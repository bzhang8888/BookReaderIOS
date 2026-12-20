import SwiftUI
import BookSourceModel
import WebBookOrchestrator
import NetworkClient
import Persistence
import RuleEngine

/// Searches every *enabled* book source concurrently (not one picked ahead of time), streaming
/// results in per-source as they arrive, with a visible way to stop early -- matches how these
/// apps are actually used: you search your whole library at once, not one source you have to
/// remember has the book, and some sources are slow/dead so waiting for all of them isn't
/// reasonable.
struct GlobalSearchView: View {
    /// Real gap found comparing against Legado: `tvName`/`tvAuthor`/the kind chip on the real detail
    /// page all jump straight into a search for that value (`BookInfoActivity.kt`'s click handlers) --
    /// `BookDetailView`'s equivalents were inert. Same prefill-param pattern as `DictLookupView
    /// .initialWord`/`ChapterContentSearchView.initialKeyword`: seeds `keyword` and fires a search
    /// once sources are loaded, rather than landing on an empty search field the user has to retype.
    var initialKeyword: String = ""

    @EnvironmentObject private var env: AppEnvironment
    @State private var keyword: String = ""
    /// Every enabled source; `searchSources` narrows it to the chosen scope.
    @State private var sources: [BookSource] = []
    @State private var groups: [GroupedSearchResult] = []
    @State private var completedCount = 0
    @State private var failedCount = 0
    // Real usage feedback: "3 个书源搜索失败" told you *a* number failed but nothing about which
    // ones or why, so a source that's actually broken (unsupported rule syntax, dead domain, ...)
    // was indistinguishable from one that just hit a transient network hiccup.
    @State private var failedOutcomes: [MultiSourceSearchService.SourceOutcome] = []
    @State private var isShowingFailedSources = false
    @State private var isSearching = false
    @State private var hasSearchedOnce = false
    @State private var searchTask: Task<Void, Never>?
    /// The keyword and sources of the search on screen -- what 继续 resumes with after 暂停.
    @State private var activeKeyword = ""
    @State private var searchTotal = 0
    @State private var pendingSourceUrls: [String] = []
    // Real bug found comparing against Legado: `.sourceCount` used to be the default, ranking purely
    // by how many sources found a title and ignoring relevance entirely -- Legado's real search
    // (`SearchModel.mergeItems`) always ranks by title-match closeness first.
    @State private var sortMode: SearchSortMode = .relevance
    @State private var searchHistory: [String] = []
    @State private var shelfKeys: Set<String> = []
    @State private var allShelfBooks: [ShelfBook] = []
    @State private var localBooks: [LocalBook] = []
    @State private var relevanceFilter: SearchRelevanceFilter = .all
    // Precomputed once per settled search (see `recomputeRelevanceBuckets`), not a computed
    // property re-run on every body evaluation.
    @State private var relevanceBuckets: [SearchRelevanceFilter: [GroupedSearchResult]] = [:]

    // The reference reading app's search screen, above the results: 「搜索小说: 全部书源 / 指定书源
    // ⚙」, 「搜索网页: 百度 神马 360 搜狗 微软 谷歌」, then 「本地书籍 全部 ◯ 仅书架 编辑」.
    @AppStorage("search.scope") private var scopeStorage = ""
    @AppStorage("search.precision") private var precisionSearch = false
    @AppStorage("search.localShelfOnly") private var localShelfOnly = false
    @State private var engines: [WebSearchEngine] = WebSearchEngine.defaults
    @State private var webTarget: WebSearchTarget?
    @State private var isShowingScopePicker = false
    @State private var isVerifyingChallenged = false
    @State private var isEditingLocalBooks = false
    @State private var pendingRemoval: LocalMatch?
    @FocusState private var isFieldFocused: Bool

    init(initialKeyword: String = "") {
        self.initialKeyword = initialKeyword
        _keyword = State(initialValue: initialKeyword)
    }

    private var scope: SearchScope { SearchScope(storageString: scopeStorage) }
    private var searchSources: [BookSource] { scope.resolve(sources) }

    private var displayedGroups: [GroupedSearchResult] {
        relevanceBuckets[relevanceFilter] ?? groups
    }

    private var trimmedKeyword: String { keyword.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if !hasSearchedOnce {
                    searchOptionsSection
                    if !trimmedKeyword.isEmpty {
                        localBooksSection
                    } else {
                        historySection
                    }
                }
                if isSearching || hasSearchedOnce {
                    statusRow.id(ScrollAnchor.top)
                }
                if hasSearchedOnce && !isSearching && !groups.isEmpty {
                    relevanceFilterRow
                }
                ForEach(displayedGroups) { group in
                    NavigationLink {
                        destination(for: group)
                    } label: {
                        SearchResultRow(group: group, isInShelf: shelfKeys.contains(
                            GroupedSearchResult.groupKey(name: group.name, author: group.author)
                        ))
                    }
                }
                if hasSearchedOnce && !displayedGroups.isEmpty {
                    Color.clear.frame(height: 56).listRowSeparator(.hidden).id(ScrollAnchor.bottom)
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.immediately)
            .overlay(alignment: .bottomTrailing) {
                if hasSearchedOnce && !groups.isEmpty {
                    resultControls(proxy: proxy)
                }
            }
        }
        .overlay {
            if sources.isEmpty {
                ContentUnavailableView(
                    "没有已启用的书源", systemImage: "tray",
                    description: Text("去书源库导入并启用至少一个书源")
                )
            } else if hasSearchedOnce && !isSearching && groups.isEmpty && pendingSourceUrls.isEmpty {
                ContentUnavailableView.search(text: activeKeyword)
            }
        }
        // Real usage feedback: with `.searchable` the field kept tucking itself away and had to be
        // pulled back down from the top of the screen. The reference app's box is simply part of
        // the page; this one is pinned above the list and never hides.
        .safeAreaInset(edge: .top, spacing: 0) { searchBar }
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: keyword) { _, newValue in
            // Retyping goes back to the pre-search screen (scope, web engines, local matches),
            // same as Legado re-showing its "书架中同名书籍" while the field is being edited.
            if hasSearchedOnce, newValue.trimmingCharacters(in: .whitespacesAndNewlines) != activeKeyword {
                if isSearching { stopSearching() }
                hasSearchedOnce = false
            }
        }
        .toolbar {
            if hasSearchedOnce && !groups.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        ForEach(SearchSortMode.allCases) { mode in
                            Button {
                                sortMode = mode
                            } label: {
                                if sortMode == mode {
                                    Label(mode.displayName, systemImage: "checkmark")
                                } else {
                                    Text(mode.displayName)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                }
            }
        }
        .onChange(of: sortMode) { _, _ in applyRanking() }
        .navigationDestination(item: $webTarget) { target in
            WebBookBrowserView(initialURL: target.url, initialQuery: target.query, initialEngineID: target.engineID)
        }
        .sheet(isPresented: $isShowingScopePicker) {
            SearchScopePickerView(sources: sources, scope: scope) { newScope in
                scopeStorage = newScope.storageString
            }
        }
        .confirmationDialog(
            "移除《\(pendingRemoval?.name ?? "")》？", isPresented: Binding(
                get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
            ), titleVisibility: .visible
        ) {
            Button(pendingRemoval?.isLocal == true ? "删除本地书籍" : "移出书架", role: .destructive) {
                if let match = pendingRemoval { remove(match) }
            }
        }
        .task {
            sources = (try? await env.bookSourceStore.enabled()) ?? []
            let custom = (try? await env.webSearchEngineStore.all()) ?? []
            engines = WebSearchEngine.defaults + custom
            await reloadHistory()
            await reloadShelfBooks()
            if !trimmedKeyword.isEmpty && !initialKeyword.isEmpty && !hasSearchedOnce {
                startSearching()
            } else if keyword.isEmpty {
                isFieldFocused = true
            }
        }
    }

    // MARK: - Search bar

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("书名或作者", text: $keyword)
                    .focused($isFieldFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { startSearching() }
                if !keyword.isEmpty {
                    Button {
                        keyword = ""
                        isFieldFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.secondary.opacity(0.12), in: Capsule())

            Button("搜索") { startSearching() }
                .disabled(trimmedKeyword.isEmpty || sources.isEmpty)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Scope + web engines

    private var searchOptionsSection: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("搜索小说").font(.subheadline).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                FlowLayout(spacing: 8) {
                    OptionChip(title: "全部书源(\(sources.count))", isSelected: scope.isAll) {
                        scopeStorage = SearchScope.all.storageString
                    }
                    OptionChip(
                        title: scope.isAll ? "指定书源" : "\(scope.displayName(in: sources))(\(searchSources.count))",
                        isSelected: !scope.isAll
                    ) {
                        isShowingScopePicker = true
                    }
                }
                Spacer(minLength: 0)
                Menu {
                    Toggle("精准搜索", isOn: $precisionSearch)
                    Button("选择指定书源…") { isShowingScopePicker = true }
                } label: {
                    Image(systemName: "gearshape").padding(6)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("搜索网页").font(.subheadline).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                FlowLayout(spacing: 8) {
                    ForEach(engines) { engine in
                        OptionChip(title: engine.name, isSelected: false) { openWeb(engine) }
                    }
                }
                Spacer(minLength: 0)
                NavigationLink {
                    WebSearchEngineListView()
                } label: {
                    Image(systemName: "text.magnifyingglass").padding(6)
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
            if precisionSearch {
                Text("已开启精准搜索：只显示书名、作者或分类包含关键词的结果")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .listRowSeparator(.hidden)
    }

    private func openWeb(_ engine: WebSearchEngine) {
        isFieldFocused = false
        let query = trimmedKeyword
        if !query.isEmpty {
            Task {
                try? await env.searchHistoryStore.record(query)
                await reloadHistory()
            }
        }
        webTarget = WebSearchTarget(engineID: engine.id, query: query, url: engine.url(forQuery: query))
    }

    // MARK: - Local books

    /// The books you already have that match what's typed -- the reference app's 「本地书籍」
    /// grid, live as you type. "全部" includes imported local files; "仅书架" only online books on
    /// the shelf. 编辑 shows a remove badge on each.
    private var localMatches: [LocalMatch] {
        let key = trimmedKeyword
        guard !key.isEmpty else { return [] }
        var matches = allShelfBooks
            .filter { $0.name.localizedCaseInsensitiveContains(key) || ($0.author?.localizedCaseInsensitiveContains(key) ?? false) }
            .map { book -> LocalMatch in
                let unread = book.totalChapterCount.map { max($0 - (book.lastReadChapterIndex ?? -1) - 1, 0) }
                let sourceName = sources.first { $0.bookSourceUrl == book.bookSourceUrl }?.bookSourceName
                return LocalMatch(
                    id: "shelf:" + book.bookUrl, name: book.name, coverUrl: book.coverUrl,
                    subtitle: sourceName ?? book.author ?? "", unread: unread, shelfBook: book, localBook: nil
                )
            }
        if !localShelfOnly {
            matches += localBooks
                .filter { $0.title.localizedCaseInsensitiveContains(key) }
                .map { book in
                    let unread = max(book.chapters.count - (book.lastReadChapterIndex ?? -1) - 1, 0)
                    return LocalMatch(
                        id: "local:" + book.id, name: book.title, coverUrl: nil,
                        subtitle: "本地", unread: unread, shelfBook: nil, localBook: book
                    )
                }
        }
        return matches
    }

    @ViewBuilder
    private var localBooksSection: some View {
        let matches = localMatches
        Section {
            if matches.isEmpty {
                Text(localShelfOnly ? "书架里没有相关的书" : "书架和本地书籍里没有相关的书")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 3), spacing: 14) {
                    ForEach(matches) { match in
                        localBookCard(match)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            HStack(spacing: 6) {
                Text("本地书籍")
                Spacer()
                Text("全部").font(.caption).foregroundStyle(localShelfOnly ? .secondary : .primary)
                Toggle("", isOn: $localShelfOnly).labelsHidden().scaleEffect(0.75).frame(width: 44)
                Text("仅书架").font(.caption).foregroundStyle(localShelfOnly ? .primary : .secondary)
                Button(isEditingLocalBooks ? "完成" : "编辑") { isEditingLocalBooks.toggle() }
                    .font(.caption)
                    .padding(.leading, 8)
                    .disabled(matches.isEmpty && !isEditingLocalBooks)
            }
            .textCase(nil)
        }
        .listRowSeparator(.hidden)
    }

    private func localBookCard(_ match: LocalMatch) -> some View {
        NavigationLink {
            if let book = match.shelfBook {
                ShelfBookResumeView(book: book)
            } else if let book = match.localBook {
                LocalReaderView(book: book)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                AsyncImage(url: match.coverUrl.flatMap(URL.init(string:))) { phase in
                    if let image = phase.image {
                        image.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.secondary.opacity(0.15))
                            .overlay {
                                Text(match.name)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .padding(6)
                            }
                    }
                }
                .aspectRatio(3 / 4, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .topTrailing) {
                    if isEditingLocalBooks {
                        Button {
                            pendingRemoval = match
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.title3)
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .red)
                        }
                        .buttonStyle(.plain)
                        .offset(x: 6, y: -6)
                    }
                }
                Text(match.name).font(.footnote).lineLimit(1)
                if !match.subtitle.isEmpty {
                    Text(match.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                if let unread = match.unread {
                    HStack(spacing: 3) {
                        Text("\(unread)章未读").font(.caption2).foregroundStyle(.secondary)
                        if unread > 0 { Circle().fill(.red).frame(width: 5, height: 5) }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(isEditingLocalBooks)
    }

    private func remove(_ match: LocalMatch) {
        pendingRemoval = nil
        Task {
            if let book = match.shelfBook {
                _ = try? await env.shelfStore.remove(bookUrl: book.bookUrl)
            } else if let book = match.localBook {
                try? await env.localBookStore.remove(id: book.id)
                await env.syncLocalShelf()
            }
            await reloadShelfBooks()
        }
    }

    @ViewBuilder
    private var historySection: some View {
        if !searchHistory.isEmpty {
            Section {
                FlowChips(items: searchHistory) { term in
                    keyword = term
                    startSearching()
                }
            } header: {
                HStack {
                    Text("最近搜索")
                    Spacer()
                    Button("清空记录") {
                        Task {
                            try? await env.searchHistoryStore.clear()
                            await reloadHistory()
                        }
                    }
                    .font(.caption)
                }
                .textCase(nil)
            }
            .listRowSeparator(.hidden)
        }
    }

    /// A book found by only one source goes straight to its detail page; a book multiple sources
    /// agree on (same name + author) goes to a picker first, mirroring Legado's "共 N 个源" search
    /// entries -- since which of those sources is actually still working/fastest isn't known until
    /// you try one.
    @ViewBuilder
    private func destination(for group: GroupedSearchResult) -> some View {
        if group.sourceCount > 1 {
            BookSourcePickerView(group: group, resolveSource: resolveSource)
        } else {
            BookDetailView(source: resolveSource(group.entries[0]), searchResult: group.entries[0])
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if isSearching {
                    ProgressView()
                    Text("搜索中… \(completedCount)/\(searchTotal) 个书源已完成")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                } else if !pendingSourceUrls.isEmpty {
                    Text("已暂停 · \(completedCount)/\(searchTotal) 个书源已完成 · 找到 \(groups.count) 本")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("继续") { resumeSearching() }.font(.caption)
                } else if failedCount > 0 {
                    Button {
                        isShowingFailedSources = true
                    } label: {
                        Text("\(summaryText) · 查看详情")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(summaryText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if searchTotal > 0 && (isSearching || !pendingSourceUrls.isEmpty) {
                ProgressView(value: Double(completedCount), total: Double(max(searchTotal, 1)))
                    .progressViewStyle(.linear)
            }
            // Sources stopped by a 人机验证 used to just count as "failed"; pass them in the in-app
            // browser one after another and each is searched again straight away.
            if !challengedOutcomes.isEmpty {
                Button {
                    Task { await verifyChallengedSources() }
                } label: {
                    HStack(spacing: 6) {
                        if isVerifyingChallenged {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "checkmark.shield")
                        }
                        Text("\(challengedOutcomes.count) 个书源需要人机验证（\(challengedOutcomes.map(\.source.bookSourceName).prefix(3).joined(separator: "、"))\(challengedOutcomes.count > 3 ? "…" : "")），点这里逐个验证")
                            .multilineTextAlignment(.leading)
                    }
                    .font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(isVerifyingChallenged)
            }
            if !scope.isAll || precisionSearch {
                Text([scope.isAll ? nil : "范围：\(scope.displayName(in: sources))", precisionSearch ? "精准搜索" : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $isShowingFailedSources) {
            FailedSourcesListView(outcomes: failedOutcomes)
        }
    }

    private var challengedOutcomes: [MultiSourceSearchService.SourceOutcome] {
        failedOutcomes.filter { $0.verificationURL != nil }
    }

    private func verifyChallengedSources() async {
        isVerifyingChallenged = true
        defer { isVerifyingChallenged = false }
        for outcome in challengedOutcomes {
            guard let url = outcome.verificationURL else { continue }
            let request = HumanVerificationRequest(url: url, userAgent: outcome.source.parsedHeaders()["User-Agent"])
            // Closing the browser without passing stops the round.
            guard await WebVerificationCenter.shared.verify(request) else { break }
            await searchAgain(outcome.source)
        }
    }

    /// Re-runs the current search on one source and folds its results into the list.
    private func searchAgain(_ source: BookSource) async {
        let keyword = activeKeyword
        let precise = precisionSearch
        for await outcome in MultiSourceSearchService.search(sources: [source], keyword: keyword, httpClient: env.httpClient) {
            failedOutcomes.removeAll { $0.source.bookSourceUrl == source.bookSourceUrl }
            if outcome.errorDescription != nil {
                failedOutcomes.append(outcome)
            }
            failedCount = failedOutcomes.count
            let results = precise
                ? outcome.results.filter { PrecisionSearchFilter.keeps(name: $0.name, author: $0.author, kind: $0.kind, keyword: keyword) }
                : outcome.results
            groups = SearchResultGrouper.merge(results, into: groups)
        }
        applyRanking()
    }

    private var summaryText: String {
        failedCount > 0
            ? "共找到 \(groups.count) 本书（\(failedCount) 个书源搜索失败）"
            : "共找到 \(groups.count) 本书"
    }

    /// The reference app's floating 回到顶部 / 暂停·继续 / 到底部 buttons on its results screen.
    private func resultControls(proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 10) {
            floatingButton("arrow.up.to.line") {
                withAnimation { proxy.scrollTo(ScrollAnchor.top, anchor: .top) }
            }
            if isSearching {
                floatingButton("pause.fill") { stopSearching() }
            } else if !pendingSourceUrls.isEmpty {
                floatingButton("play.fill") { resumeSearching() }
            }
            floatingButton("arrow.down.to.line") {
                withAnimation { proxy.scrollTo(ScrollAnchor.bottom, anchor: .bottom) }
            }
        }
        .padding()
    }

    private func floatingButton(_ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
    }

    /// 精确/≥70%/<70%/全部 filter tabs, each showing a live count -- matches the reference reading
    /// app's own real search-results screen.
    @ViewBuilder
    private var relevanceFilterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchRelevanceFilter.allCases) { filter in
                    let count = relevanceBuckets[filter]?.count ?? 0
                    OptionChip(title: "\(filter.displayName)(\(count))", isSelected: relevanceFilter == filter) {
                        relevanceFilter = filter
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
    }

    private func resolveSource(_ result: SearchResult) -> BookSource {
        sources.first { $0.bookSourceUrl == result.bookSourceUrl }
            ?? BookSource(bookSourceUrl: result.bookSourceUrl, bookSourceName: result.bookSourceName)
    }

    private func reloadHistory() async {
        searchHistory = (try? await env.searchHistoryStore.recent()) ?? []
    }

    private func reloadShelfBooks() async {
        // 本地 entries are listed from the local books themselves (see `localMatches`).
        let shelfBooks = ((try? await env.shelfStore.all()) ?? []).filter { !$0.isLocal }
        allShelfBooks = shelfBooks
        shelfKeys = Set(shelfBooks.map { GroupedSearchResult.groupKey(name: $0.name, author: $0.author) })
        localBooks = (try? await env.localBookStore.all()) ?? []
    }

    /// Re-applies the current sort mode to whatever's already been collected.
    private func applyRanking() {
        switch sortMode {
        case .sourceCount:
            groups = groups.rankedBySourceCount()
        case .relevance:
            groups = groups.rankedByRelevance(query: activeKeyword)
        }
        recomputeRelevanceBuckets()
    }

    /// Buckets `groups` by title similarity to the search keyword -- matches the reference reading
    /// app's real 精确/≥70%/<70%/全部 tabs.
    private func recomputeRelevanceBuckets() {
        let trimmed = activeKeyword
        var exact: [GroupedSearchResult] = []
        var high: [GroupedSearchResult] = []
        var low: [GroupedSearchResult] = []
        for group in groups {
            let ratio = TextSimilarity.ratio(group.name, trimmed)
            if ratio >= 0.999 {
                exact.append(group)
            } else if ratio >= 0.7 {
                high.append(group)
            } else {
                low.append(group)
            }
        }
        relevanceBuckets = [.exact: exact, .highSimilarity: high, .lowSimilarity: low, .all: groups]
    }

    private func startSearching() {
        let trimmed = trimmedKeyword
        guard !trimmed.isEmpty, !sources.isEmpty else { return }
        isFieldFocused = false
        isEditingLocalBooks = false

        searchTask?.cancel()
        groups = []
        relevanceFilter = .all
        relevanceBuckets = [:]
        completedCount = 0
        failedCount = 0
        failedOutcomes = []
        activeKeyword = trimmed
        let targets = searchSources
        searchTotal = targets.count
        pendingSourceUrls = targets.map(\.bookSourceUrl)
        hasSearchedOnce = true

        Task {
            try? await env.searchHistoryStore.record(trimmed)
            await reloadHistory()
        }
        run(targets, keyword: trimmed)
    }

    /// 继续 after 暂停: searches only the sources that hadn't answered yet, adding to the results
    /// already on screen.
    private func resumeSearching() {
        let pending = Set(pendingSourceUrls)
        let targets = sources.filter { pending.contains($0.bookSourceUrl) }
        guard !targets.isEmpty else {
            pendingSourceUrls = []
            return
        }
        run(targets, keyword: activeKeyword)
    }

    private func run(_ targets: [BookSource], keyword: String) {
        searchTask?.cancel()
        isSearching = true
        let precise = precisionSearch
        searchTask = Task {
            let stream = MultiSourceSearchService.search(sources: targets, keyword: keyword, httpClient: env.httpClient)
            for await outcome in stream {
                if Task.isCancelled { break }
                let results = precise
                    ? outcome.results.filter { PrecisionSearchFilter.keeps(name: $0.name, author: $0.author, kind: $0.kind, keyword: keyword) }
                    : outcome.results
                groups = SearchResultGrouper.merge(results, into: groups)
                completedCount += 1
                pendingSourceUrls.removeAll { $0 == outcome.source.bookSourceUrl }
                if outcome.errorDescription != nil {
                    failedCount += 1
                    failedOutcomes.append(outcome)
                }
            }
            // Real bug found comparing against Legado: this tail used to run even when the loop
            // above exited via cancellation, stomping `isSearching` for a newer search.
            guard !Task.isCancelled else { return }
            // Ranking only happens once results settle -- re-sorting on every incremental arrival
            // would make rows jump around mid-search, which reads as broken rather than "ranked."
            applyRanking()
            pendingSourceUrls = []
            isSearching = false
        }
    }

    /// 暂停: stops asking the remaining sources; 继续 picks them up again.
    private func stopSearching() {
        searchTask?.cancel()
        applyRanking()
        isSearching = false
    }
}

private enum ScrollAnchor: Hashable {
    case top, bottom
}

/// Opening the in-app browser on one of the 搜索网页 engines.
private struct WebSearchTarget: Hashable, Identifiable {
    let id = UUID()
    let engineID: String
    let query: String
    let url: URL?
}

/// One book in the 本地书籍 grid -- a shelf book or an imported local file.
private struct LocalMatch: Identifiable {
    let id: String
    let name: String
    let coverUrl: String?
    let subtitle: String
    let unread: Int?
    let shelfBook: ShelfBook?
    let localBook: LocalBook?
    var isLocal: Bool { localBook != nil }
}

/// Rounded chip used for the scope, web-engine and relevance rows.
private struct OptionChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 10)
                )
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

/// 指定书源: pick groups, or individual sources, for the search -- Legado's `SearchScopeDialog`.
struct SearchScopePickerView: View {
    let sources: [BookSource]
    let onDone: (SearchScope) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode
    @State private var selectedGroups: Set<String>
    @State private var selectedSources: Set<String>
    @State private var filter = ""

    enum Mode: String, CaseIterable, Identifiable {
        case groups = "分组", sources = "书源"
        var id: String { rawValue }
    }

    init(sources: [BookSource], scope: SearchScope, onDone: @escaping (SearchScope) -> Void) {
        self.sources = sources
        self.onDone = onDone
        switch scope {
        case .all:
            _mode = State(initialValue: .groups)
            _selectedGroups = State(initialValue: [])
            _selectedSources = State(initialValue: [])
        case .groups(let names):
            _mode = State(initialValue: .groups)
            _selectedGroups = State(initialValue: Set(names))
            _selectedSources = State(initialValue: [])
        case .sources(let urls):
            _mode = State(initialValue: .sources)
            _selectedGroups = State(initialValue: [])
            _selectedSources = State(initialValue: Set(urls))
        }
    }

    private var groupNames: [String] { SearchScope.allGroupNames(in: sources) }

    private var filteredSources: [BookSource] {
        let key = filter.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return sources }
        return sources.filter {
            $0.bookSourceName.localizedCaseInsensitiveContains(key)
                || ($0.bookSourceGroup?.localizedCaseInsensitiveContains(key) ?? false)
                || $0.bookSourceUrl.localizedCaseInsensitiveContains(key)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("方式", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)

                switch mode {
                case .groups:
                    if groupNames.isEmpty {
                        Text("书源都还没有分组，可以改用「书源」逐个选择").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(groupNames, id: \.self) { name in
                        let count = sources.filter { SearchScope.groupNames(of: $0).contains(name) }.count
                        checkRow(title: name, detail: "\(count) 个书源", isOn: selectedGroups.contains(name)) {
                            toggle(name, in: &selectedGroups)
                        }
                    }
                case .sources:
                    ForEach(filteredSources, id: \.bookSourceUrl) { source in
                        checkRow(
                            title: source.bookSourceName, detail: source.bookSourceGroup ?? "",
                            isOn: selectedSources.contains(source.bookSourceUrl)
                        ) {
                            toggle(source.bookSourceUrl, in: &selectedSources)
                        }
                    }
                }
            }
            .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: "筛选书源")
            .navigationTitle("指定书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("全部书源") {
                        onDone(.all)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        onDone(resultScope)
                        dismiss()
                    }
                }
            }
        }
    }

    private var resultScope: SearchScope {
        switch mode {
        case .groups:
            let names = groupNames.filter(selectedGroups.contains)
            return names.isEmpty ? .all : .groups(names)
        case .sources:
            let urls = sources.map(\.bookSourceUrl).filter(selectedSources.contains)
            return urls.isEmpty ? .all : .sources(urls)
        }
    }

    private func toggle(_ value: String, in set: inout Set<String>) {
        if set.contains(value) { set.remove(value) } else { set.insert(value) }
    }

    private func checkRow(title: String, detail: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if !detail.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Which order search results are displayed in -- by-source-count surfaces titles multiple sites
/// agree on (more likely a correctly-matched real book), but that alone buries a book that only
/// exists on one source, however well it matches the query; relevance mode fixes that by ranking
/// on title-match closeness first, source count only as a tiebreaker.
enum SearchSortMode: String, CaseIterable, Identifiable {
    case sourceCount, relevance

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .sourceCount: return "源数量"
        case .relevance: return "相关度"
        }
    }
}

/// Which title-similarity bucket a search result falls into, relative to the search keyword --
/// matches the reference reading app's own real 精确/≥70%/<70%/全部 tabs (see `TextSimilarity`).
/// `.exact` and `.highSimilarity`/`.lowSimilarity` are mutually exclusive partitions of `.all`, not
/// overlapping ranges -- a title counted in "精确" never also shows up in "≥70%".
enum SearchRelevanceFilter: String, CaseIterable, Identifiable {
    case exact, highSimilarity, lowSimilarity, all

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .exact: return "精确"
        case .highSimilarity: return "≥70%"
        case .lowSimilarity: return "<70%"
        case .all: return "全部"
        }
    }
}

/// Wrapping row of tappable keyword chips (matches the reference reading app's own "最近搜索"
/// layout, confirmed via real screenshots: chips hug their own text width and wrap left-to-right,
/// top-to-bottom -- not a fixed-width grid). Real `Layout` conformance, not a `LazyVGrid`
/// approximation: an adaptive grid gives every chip the same cell width, which doesn't match how a
/// short 2-character term and a long 8-character one actually sit next to each other in the
/// reference.
private struct FlowChips: View {
    let items: [String]
    let onTap: (String) -> Void

    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(items, id: \.self) { item in
                Button {
                    onTap(item)
                } label: {
                    Text(item)
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Left-to-right, top-to-bottom wrapping container for variable-width chips -- SwiftUI has no
/// built-in flow/wrap layout, so this is the standard `Layout`-protocol implementation (each
/// subview keeps its own natural size; a subview that would overflow the available width starts a
/// new row instead).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var totalHeight: CGFloat = 0
        var rowHeight: CGFloat = 0
        var isFirstInRow = true

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if !isFirstInRow, rowWidth + spacing + size.width > maxWidth {
                totalHeight += rowHeight + spacing
                rowWidth = 0
                rowHeight = 0
                isFirstInRow = true
            }
            rowWidth += (isFirstInRow ? 0 : spacing) + size.width
            rowHeight = max(rowHeight, size.height)
            isFirstInRow = false
        }
        totalHeight += rowHeight
        return CGSize(width: maxWidth.isFinite ? maxWidth : rowWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        var isFirstInRow = true

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if !isFirstInRow, x + size.width > bounds.minX + bounds.width {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
                isFirstInRow = true
            }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            isFirstInRow = false
        }
    }
}

/// One search result card: cover, name, author, word count, latest chapter, a short intro, and
/// which/how-many sources found it -- the fields real book-source readers typically show on a
/// search results screen (word count instead of a chapter count, which would need fetching each
/// result's full table of contents -- far too expensive to do for every search hit).
private struct SearchResultRow: View {
    let group: GroupedSearchResult
    var isInShelf: Bool = false

    var body: some View {
        BookResultCard(
            name: group.name, author: group.author, coverUrl: group.coverUrl, wordCount: group.wordCount,
            lastChapter: group.lastChapter, intro: group.intro,
            trailingLabel: group.sourceCount > 1 ? "共 \(group.sourceCount) 个源" : group.entries[0].bookSourceName,
            isInShelf: isInShelf
        )
    }
}

/// Shared card layout for a book result -- used both by the main search list (one card per grouped
/// title) and the per-source picker (one card per source's own copy of a title), so the two don't
/// duplicate the same cover/author/wordcount/intro layout.
struct BookResultCard: View {
    let name: String
    let author: String?
    let coverUrl: String?
    let wordCount: String?
    let lastChapter: String?
    let intro: String?
    let trailingLabel: String
    var isInShelf: Bool = false
    /// Non-zero when `CapabilityScanner` found this row's source using rule syntax this app can't
    /// run (most commonly JS) -- shown as the same orange "N 项不支持" badge `SourceLibraryView`
    /// already uses, so a source likely to fail is visible *before* tapping in, not just after.
    var compatibilityIssueCount: Int = 0
    /// The real, freshly-fetched chapter count -- only ever set by `ChangeSourceView`'s picker
    /// sheet (see its own doc comment for why: a real network fetch per candidate isn't something
    /// every card everywhere should pay for). `nil` elsewhere, matching this parameter's default.
    var chapterCount: Int? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: coverUrl.flatMap(URL.init(string:))) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    Rectangle()
                        .fill(.quaternary)
                        .overlay { Image(systemName: "book.closed").foregroundStyle(.secondary) }
                }
            }
            .frame(width: 60, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(name).font(.headline).lineLimit(1)
                    if isInShelf {
                        Text("已在书架")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.15), in: Capsule())
                            .foregroundStyle(.green)
                    }
                    if compatibilityIssueCount > 0 {
                        Text("\(compatibilityIssueCount) 项不支持")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.orange.opacity(0.2), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }

                HStack(spacing: 6) {
                    if let author, !author.isEmpty {
                        Text(author)
                    }
                    if let wordCount, !wordCount.isEmpty {
                        Text(wordCount)
                    }
                    if let chapterCount {
                        Text("共 \(chapterCount) 章")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if let lastChapter, !lastChapter.isEmpty {
                    Text("最新: \(lastChapter)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let intro, !intro.isEmpty {
                    Text(intro)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Text(trailingLabel)
                    .font(.caption2)
                    .foregroundStyle(.blue)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Lets the user pick which of several sources to open a book from, when search found the same
/// book (by name + author) on more than one -- each row shows that source's own cover/author/intro
/// rather than just its name, since different sources sometimes have better covers or more
/// complete descriptions for the same book.
struct BookSourcePickerView: View {
    let group: GroupedSearchResult
    let resolveSource: (SearchResult) -> BookSource

    @EnvironmentObject private var env: AppEnvironment
    /// Sources turned off from this list (the reference app's ⊗ on each source chip) -- hidden
    /// right away and disabled in the source library, so they stop showing up in searches.
    @State private var disabledSourceUrls: Set<String> = []

    private var visibleEntries: [SearchResult] {
        group.entries.filter { !disabledSourceUrls.contains($0.bookSourceUrl) }
    }

    var body: some View {
        List(visibleEntries) { entry in
            NavigationLink {
                BookDetailView(source: resolveSource(entry), searchResult: entry)
            } label: {
                // Real usage feedback: picking a source here only to hit a raw error after tapping
                // in (see `BookDetailView.load`'s `FriendlyError` fix) left no way to tell *before*
                // tapping which source was likely to fail. `CapabilityScanner.scan` is a pure,
                // network-free static parse of the source's own rule strings (already used the same
                // way for `SourceLibraryView`'s own badge) -- cheap enough to run inline per row here
                // rather than needing `SourceLibraryView`'s precomputed dictionary, since this list is
                // just "however many sources found this one book," never hundreds.
                BookResultCard(
                    name: entry.name, author: entry.author, coverUrl: entry.coverUrl, wordCount: entry.wordCount,
                    lastChapter: entry.lastChapter, intro: entry.intro, trailingLabel: entry.bookSourceName,
                    compatibilityIssueCount: CapabilityScanner.scan(resolveSource(entry)).issues.count
                )
            }
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    disable(entry)
                } label: {
                    Label("禁用书源", systemImage: "xmark.circle")
                }
            }
            .contextMenu {
                Button(role: .destructive) {
                    disable(entry)
                } label: {
                    Label("禁用「\(entry.bookSourceName)」", systemImage: "xmark.circle")
                }
            }
        }
        .navigationTitle("\(group.name)(\(visibleEntries.count))")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func disable(_ entry: SearchResult) {
        disabledSourceUrls.insert(entry.bookSourceUrl)
        Task { try? await env.bookSourceStore.setEnabled(bookSourceUrl: entry.bookSourceUrl, enabled: false) }
    }
}

/// Which sources a search failed against, and why -- reachable by tapping "查看详情" on the results
/// screen's failure summary. `MultiSourceSearchService`'s `SourceOutcome.errorDescription` is
/// already run through `FriendlyError.message(for:)` at the point the failure is caught, so this
/// just displays it -- no error-formatting logic duplicated here.
private struct FailedSourcesListView: View {
    let outcomes: [MultiSourceSearchService.SourceOutcome]

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(outcomes, id: \.source.bookSourceUrl) { outcome in
                VStack(alignment: .leading, spacing: 2) {
                    Text(outcome.source.bookSourceName).font(.headline)
                    Text(outcome.errorDescription ?? "未知错误")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            .navigationTitle("搜索失败的书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
