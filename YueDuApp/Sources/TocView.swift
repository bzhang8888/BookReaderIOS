import SwiftUI
import BookSourceModel
import WebBookOrchestrator
import NetworkClient
import Persistence

/// The standalone, full-screen chapter list reached from `BookDetailView` (distinct from
/// `ReaderTocDrawerView`, the in-reader slide-in drawer, which already has its own search/bookmark
/// tabs). Real usage feedback (a Legado-comparison pass): this used to be a completely bare list --
/// no search, no way to reverse the order, no indication of which chapter you're already on, no
/// sign of which chapters are already cached offline. For a book with hundreds/thousands of
/// chapters, finding one by name or telling at a glance "where am I" was materially harder than in
/// Legado's own two-tab TOC screen.
struct TocView: View {
    let source: BookSource
    let tocURL: String
    let bookUrl: String
    let bookTitle: String
    /// Threaded through to `ReaderView` (via `BookOpenerView`) so its 换源 sheets can filter on a
    /// real author instead of always matching by title alone -- see `ReaderView.bookAuthor`'s doc
    /// comment.
    var bookAuthor: String? = nil
    /// When set (from the shelf's "resume reading" entry point, or `BookDetailView`'s "阅读" button)
    /// and valid once chapters load, auto-navigates straight into the reader at this chapter instead
    /// of leaving the user to re-browse the whole table of contents.
    var resumeChapterIndex: Int? = nil
    /// Which chapter to highlight and auto-scroll to when the list first appears -- "where you
    /// already are," shown for orientation regardless of whether this entry point *also*
    /// auto-navigates. Usually the same underlying value as `resumeChapterIndex` when both apply
    /// (`BookDetailView`'s "阅读"), but also set on its own from "查看" (no auto-navigate, just show
    /// me the list with my place in it marked).
    var currentChapterIndex: Int? = nil

    @EnvironmentObject private var env: AppEnvironment
    @State private var chapters: [BookChapter] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var shouldPresentResume = false
    // Real-usage bug: `.task` can re-run when this view becomes the top of the `NavigationStack`
    // again after popping back from the pushed reader (a documented SwiftUI quirk with
    // `NavigationLink`-provided destinations containing a `List`). Without this guard, `load()`
    // re-running would set `shouldPresentResume = true` again every time -- the user taps back from
    // the reader, sees this TOC list for a flash, and gets auto-navigated straight back into the
    // *same* chapter, effectively unable to ever land on the TOC to pick a different one. `@State`
    // (not a local variable in `load()`) is what makes this survive across those re-runs: it's tied
    // to this view's identity, not to any one call of `load()`.
    @State private var hasAutoNavigatedOnce = false
    @State private var searchKeyword = ""
    // Real bug found comparing against Legado: this used to be plain unpersisted `@State`, resetting
    // to normal order every time this view was recreated (e.g. leaving and reopening TOC). Legado's
    // own `reverseToc` persists by physically rewriting every `BookChapter.index` in its database --
    // deliberately not replicated here, since bookmarks/reading-progress in this app key off
    // `chapterIndex` values that assume the source's original ordering, and reindexing everything
    // that references a chapter by index is a much larger, riskier change than what this bug
    // actually needs. Persisting just the display preference (keyed per book) fixes the "resets on
    // reopen" bug without touching how chapters are identified anywhere else.
    @State private var isReversed = false
    @State private var downloadedIndices: Set<Int> = []
    @State private var collapsedVolumes: Set<Int> = []
    /// Purified titles, index-aligned with `chapters` -- computed once per load/toggle (see
    /// `ReplaceRuleApplier.applyToTitles`), never per render.
    @State private var purifiedTitles: [String]?
    @AppStorage(TocDisplaySettings.showWordCountKey) private var showWordCount = true
    @AppStorage(TocDisplaySettings.useReplaceForTitleKey) private var useReplaceForTitle = false
    /// Legado's TOC screen has two tabs, 目录 and 书签, sharing one search box.
    @State private var tab: TocTab = .chapters
    @State private var bookmarks: [Bookmark] = []
    @State private var bookmarkExportURL: URL?

    private enum TocTab: String, CaseIterable, Identifiable {
        case chapters, bookmarks
        var id: String { rawValue }
        var title: String { self == .chapters ? "目录" : "书签" }
    }

    private var displayedBookmarks: [Bookmark] {
        bookmarks.filter { $0.matches(keyword: searchKeyword) }
    }

    private var reversedPreferenceKey: String { "toc.isReversed.\(bookUrl)" }

    /// A plain nominal type, not a `(index: Int, chapter: BookChapter)` tuple -- `List(_:id:)` needs
    /// a real `KeyPath`, and Swift key paths can't be formed to tuple labels the way they can to a
    /// stored property, so a tuple here would be a real compile error rather than a style choice.
    private struct DisplayedChapter: Identifiable {
        let index: Int
        let chapter: BookChapter
        var id: String { chapter.id }
    }

    private func displayTitle(_ index: Int) -> String {
        if useReplaceForTitle, let purifiedTitles, purifiedTitles.indices.contains(index) { return purifiedTitles[index] }
        return chapters[index].title
    }

    private var volumeFlags: [Bool] { chapters.map(\.isVolume) }

    /// The volume header the current chapter sits under -- drawn highlighted, like Legado's TOC.
    private var currentVolume: Int? {
        guard let currentChapterIndex, chapters.indices.contains(currentChapterIndex) else { return nil }
        return TocVolumeGrouping.owningVolumes(isVolume: volumeFlags)[currentChapterIndex]
    }

    private var displayedChapters: [DisplayedChapter] {
        let trimmed = searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        var items: [DisplayedChapter]
        if trimmed.isEmpty {
            // Collapsing only applies to the browsable list; a search shows every match.
            items = TocVolumeGrouping.visiblePositions(isVolume: volumeFlags, collapsed: collapsedVolumes)
                .map { DisplayedChapter(index: $0, chapter: chapters[$0]) }
        } else {
            items = chapters.indices
                .filter { displayTitle($0).localizedCaseInsensitiveContains(trimmed) }
                .map { DisplayedChapter(index: $0, chapter: chapters[$0]) }
        }
        if isReversed { items.reverse() }
        return items
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if tab == .chapters {
                    ForEach(displayedChapters) { item in
                        tocRow(item)
                    }
                } else {
                    ForEach(displayedBookmarks) { bookmark in
                        bookmarkRow(bookmark)
                    }
                }
            }
            .searchable(text: $searchKeyword, prompt: tab == .chapters ? "搜索章节" : "搜索书签")
            .overlay { listOverlay }
            .safeAreaInset(edge: .top, spacing: 0) {
                Picker("", selection: $tab) {
                    ForEach(TocTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(.bar)
            }
            .sheet(isPresented: Binding(get: { bookmarkExportURL != nil }, set: { if !$0 { bookmarkExportURL = nil } })) {
                if let bookmarkExportURL {
                    ShareSheet(items: [bookmarkExportURL])
                }
            }
            // Real gap found comparing against Legado: the real TOC screen always shows a bottom info
            // bar with the current position (e.g. "12/300"); this screen had no equivalent anywhere.
            .safeAreaInset(edge: .bottom) {
                if !chapters.isEmpty {
                    Text(positionReadoutText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(.bar)
                }
            }
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if tab == .bookmarks {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            exportBookmarks()
                        } label: {
                            Label("导出书签", systemImage: "square.and.arrow.up")
                        }
                        .disabled(bookmarks.isEmpty)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isReversed.toggle()
                        UserDefaults.standard.set(isReversed, forKey: reversedPreferenceKey)
                    } label: {
                        Label(isReversed ? "倒序" : "正序", systemImage: isReversed ? "arrow.up" : "arrow.down")
                    }
                }
                if currentChapterIndex != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("当前") { scrollToCurrent(proxy: proxy) }
                    }
                }
                // Real gap found comparing against Legado: no way to jump straight to the first/last
                // chapter -- notable for books with thousands of chapters where the newest chapter
                // (often what you actually want) is always last.
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            scrollToEdge(proxy: proxy, toTop: true)
                        } label: {
                            Label("跳到顶部", systemImage: "arrow.up.to.line")
                        }
                        Button {
                            scrollToEdge(proxy: proxy, toTop: false)
                        } label: {
                            Label("跳到底部", systemImage: "arrow.down.to.line")
                        }
                        Divider()
                        Toggle("显示章节字数", isOn: $showWordCount)
                        Toggle("标题使用净化规则", isOn: $useReplaceForTitle)
                        if TocVolumeGrouping.hasVolumes(volumeFlags) {
                            Button(collapsedVolumes.isEmpty ? "折叠全部卷" : "展开全部卷") {
                                collapsedVolumes = collapsedVolumes.isEmpty
                                    ? Set(chapters.indices.filter { chapters[$0].isVolume }) : []
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .navigationDestination(isPresented: $shouldPresentResume) {
                BookOpenerView(
                    source: source, bookUrl: bookUrl, tocUrl: tocURL, chapters: chapters,
                    currentIndex: resumeChapterIndex ?? 0, bookTitle: bookTitle, bookAuthor: bookAuthor
                )
            }
            .onChange(of: useReplaceForTitle) { _, _ in Task { await refreshPurifiedTitles() } }
            .onChange(of: tab) { _, _ in searchKeyword = "" }
            .task {
                isReversed = UserDefaults.standard.bool(forKey: reversedPreferenceKey)
                bookmarks = ((try? await env.bookmarkStore.bookmarks(bookIdentifier: bookUrl)) ?? [])
                    .sorted { ($0.chapterIndex, $0.characterOffset ?? 0) < ($1.chapterIndex, $1.characterOffset ?? 0) }
                await load()
                await refreshPurifiedTitles()
                // Same pattern `LocalReaderView` already uses for its own scroll-to-position:
                // `List`/`ScrollViewReader` needs its rows to have actually laid out before
                // `scrollTo` reliably lands, which `load()`'s `chapters` assignment alone doesn't
                // guarantee has happened by the very next line.
                DispatchQueue.main.async {
                    scrollToCurrent(proxy: proxy, animated: false)
                }
            }
        }
    }

    /// Real bug found comparing against Legado: a volume/section header row (`BookChapter.isVolume`)
    /// used to be a plain `NavigationLink` identical to a real chapter -- tapping it opened the
    /// reader on a synthetic "chapter" whose body is just the volume's own title/tag. Legado never
    /// lets a volume be "opened" as a chapter (it only toggles collapse/expand); rendering it as
    /// plain non-navigable text here is the minimal fix for that -- full collapse/expand grouping is
    /// a separate, larger feature, not this bug.
    @ViewBuilder
    private func tocRow(_ item: DisplayedChapter) -> some View {
        if item.chapter.isVolume {
            let isCurrent = item.index == currentVolume
            Button {
                if collapsedVolumes.contains(item.index) {
                    collapsedVolumes.remove(item.index)
                } else {
                    collapsedVolumes.insert(item.index)
                }
            } label: {
                HStack {
                    Image(systemName: collapsedVolumes.contains(item.index) ? "chevron.right" : "chevron.down")
                        .font(.caption)
                    Text(displayTitle(item.index))
                        .font(.subheadline.bold())
                    Spacer()
                }
                .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .id(item.index)
        } else {
            NavigationLink {
                BookOpenerView(
                    source: source, bookUrl: bookUrl, tocUrl: tocURL, chapters: chapters, currentIndex: item.index,
                    bookTitle: bookTitle, bookAuthor: bookAuthor
                )
            } label: {
                HStack {
                    Text(displayTitle(item.index))
                        .fontWeight(item.index == currentChapterIndex ? .semibold : .regular)
                        .foregroundStyle(item.index == currentChapterIndex ? Color.accentColor : .primary)
                    Spacer(minLength: 8)
                    if showWordCount, let wordCount = item.chapter.wordCount {
                        Text(wordCount)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    // Real gap found comparing against Legado: `isVip`/`isPay` were already extracted
                    // into `BookChapter` (`TocService`) but never read by either TOC screen --
                    // Legado's own `ChapterListAdapter` shows a lock icon for `isVip && !isPay`
                    // (a VIP-only chapter the user hasn't purchased), mirrored here.
                    if item.chapter.isVip && !item.chapter.isPay {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    // Real bug found comparing against Legado: this used to show the cloud glyph on
                    // *downloaded* chapters, backwards from `ReaderTocDrawerView.tocList`'s own
                    // (correct, Legado-matching) rendering of the exact same `downloadedIndices` data
                    // one screen over -- already-cached rows should read clean, only chapters that
                    // would still need a network fetch get the glyph.
                    if !downloadedIndices.contains(item.index) {
                        Image(systemName: "icloud")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .id(item.index)
        }
    }

    @ViewBuilder
    private var listOverlay: some View {
        if tab == .bookmarks {
            if bookmarks.isEmpty {
                ContentUnavailableView("还没有书签", systemImage: "bookmark", description: Text("在阅读器里点书签图标，把当前位置存下来"))
            } else if displayedBookmarks.isEmpty {
                ContentUnavailableView.search(text: searchKeyword)
            }
        } else if isLoading {
            ProgressView()
        } else if let errorMessage {
            ContentUnavailableView("加载失败", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
        } else if chapters.isEmpty {
            ContentUnavailableView("没有章节", systemImage: "list.bullet")
        } else if displayedChapters.isEmpty {
            ContentUnavailableView.search(text: searchKeyword)
        }
    }

    /// Opens the reader at the bookmark's exact spot (chapter + character offset), like tapping a
    /// bookmark in the reader's own drawer.
    @ViewBuilder
    private func bookmarkRow(_ bookmark: Bookmark) -> some View {
        if chapters.isEmpty {
            Text(bookmark.chapterTitle).foregroundStyle(.secondary)
        } else {
            NavigationLink {
                BookOpenerView(
                    source: source, bookUrl: bookUrl, tocUrl: tocURL, chapters: chapters,
                    currentIndex: min(bookmark.chapterIndex, chapters.count - 1),
                    bookTitle: bookTitle, bookAuthor: bookAuthor, resumeCharacterOffset: bookmark.characterOffset ?? 0
                )
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(bookmark.chapterTitle).lineLimit(1)
                    if let excerpt = bookmark.excerpt, !excerpt.isEmpty {
                        Text(excerpt).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if let note = bookmark.note, !note.isEmpty {
                        Text(note).font(.caption).foregroundStyle(.blue).lineLimit(2)
                    }
                }
            }
        }
    }

    private func exportBookmarks() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(TxtExporter.sanitizedFileName(bookTitle) + "-书签.md")
        guard (try? BookmarkExporter.markdown(bookmarks).write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        bookmarkExportURL = url
    }

    private func refreshPurifiedTitles() async {
        guard useReplaceForTitle, !chapters.isEmpty else { return }
        let rules = (try? await env.replaceRuleStore.enabled()) ?? []
        let titles = chapters.map(\.title)
        let bookName = bookTitle
        let sourceUrl = source.bookSourceUrl
        purifiedTitles = await Task.detached(priority: .userInitiated) {
            ReplaceRuleApplier.applyToTitles(rules, titles: titles, bookName: bookName, sourceUrl: sourceUrl)
        }.value
    }

    private func scrollToCurrent(proxy: ScrollViewProxy, animated: Bool = true) {
        guard let currentChapterIndex, chapters.indices.contains(currentChapterIndex) else { return }
        // The current chapter may sit inside a collapsed volume; unfold it so there's a row to land on.
        if let currentVolume { collapsedVolumes.remove(currentVolume) }
        if animated {
            withAnimation { proxy.scrollTo(currentChapterIndex, anchor: .center) }
        } else {
            proxy.scrollTo(currentChapterIndex, anchor: .center)
        }
    }

    /// Jumps to whichever end of the *currently displayed* list is "top"/"bottom" -- respects
    /// `isReversed`/an active search filter, not necessarily chapter index 0 vs. the last one.
    private func scrollToEdge(proxy: ScrollViewProxy, toTop: Bool) {
        guard let target = toTop ? displayedChapters.first : displayedChapters.last else { return }
        withAnimation { proxy.scrollTo(target.index, anchor: toTop ? .top : .bottom) }
    }

    private var positionReadoutText: String {
        if let currentChapterIndex, chapters.indices.contains(currentChapterIndex) {
            return "第 \(currentChapterIndex + 1) / \(chapters.count) 章"
        }
        return "共 \(chapters.count) 章"
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            chapters = try await TocService.fetchChapterList(source: source, tocURL: tocURL, httpClient: env.httpClient)
            if !hasAutoNavigatedOnce, let resumeChapterIndex, chapters.indices.contains(resumeChapterIndex) {
                hasAutoNavigatedOnce = true
                shouldPresentResume = true
            }
        } catch {
            errorMessage = FriendlyError.message(for: error)
        }
        downloadedIndices = (try? await env.chapterCacheStore.downloadedIndices(bookUrl: bookUrl)) ?? []
        isLoading = false
    }
}
