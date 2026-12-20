import SwiftUI
import Persistence
import BookSourceModel
import WebBookOrchestrator

/// Left-sliding drawer for in-reader navigation -- matches the reference reading app's real 目录
/// entry point (confirmed via screenshot: tapping "目录" slides a panel in from the left edge over
/// a dimmed scrim, not a full bottom sheet), with 4 internal tabs bundling everything that's really
/// "find something in this book": chapter list, bookmarks, full-text search, and which purification
/// rules are currently active. Generic over the caller's chapter/bookmark/search plumbing so both
/// `ReaderView` (network books) and `LocalReaderView` (local .txt books) share one drawer instead of
/// each maintaining its own near-identical chapter-list-only sheet.
///
/// The search tab is a lightweight reimplementation of `ChapterContentSearchView`'s logic rather
/// than embedding that view directly -- that view wraps its content in its own `NavigationStack`
/// with a "关闭" button that calls `@Environment(\.dismiss)`. Nested here (inside an `.overlay`, not
/// a real modal presentation), that `dismiss()` would resolve to the *reader's own* dismiss action
/// (since the reader itself was pushed via `NavigationLink`), popping the whole reader off screen
/// instead of just closing the drawer -- a real correctness trap, not a hypothetical one.
struct ReaderTocDrawerView: View {
    struct ChapterItem: Identifiable {
        let id: Int  // chapter index
        let title: String
        /// Defaults to `false` -- a local `.txt` book's chapters never carry this (`TxtChapterSplitter`
        /// treats every heading as a flat, equal-weight chapter with no volume concept), so
        /// `LocalReaderView` never needs to pass it explicitly.
        var isVolume: Bool = false
        /// Same default-`false`-for-local-books reasoning as `isVolume` -- see `TocView.tocRow`'s
        /// matching doc comment for why this shows a lock icon.
        var isVip: Bool = false
        var isPay: Bool = false
        /// "3256字"-style count: from the source's TOC info for network books, computed from the
        /// chapter text for local books.
        var wordCount: String? = nil
    }

    @Binding var isPresented: Bool
    let chapters: [ChapterItem]
    let currentIndex: Int
    let bookIdentifier: String
    let bookmarkStore: BookmarkStore
    let matchedReplaceRules: [ReplaceRule]
    /// Shown above the search tab's results -- for a network book this explains why only *cached*
    /// chapters are searchable; a local book (already fully in memory) passes nil.
    var searchScopeNotice: String? = nil
    let loadChaptersForSearch: () async -> [(index: Int, title: String, text: String)]
    /// Which chapter indices already have their content saved to disk (so opening them needs no
    /// network) -- real usage feedback, with a reference screenshot, wanted the chapter list to show
    /// this directly (a small cloud glyph on chapters that would need a network fetch) rather than
    /// making you tap in and find out. `nil` (the default) means "not applicable" -- a local `.txt`
    /// book is already entirely on disk, so `LocalReaderView` doesn't pass this at all and no chapter
    /// ever shows the glyph. `ReaderView` passes `env.chapterCacheStore.downloadedIndices(bookUrl:)`.
    var loadDownloadedIndices: (() async -> Set<Int>)? = nil
    /// `(chapterIndex, characterOffset)` -- the offset is `nil` for a plain 目录/全文搜索 jump (go to
    /// the chapter's own start), but carries `bookmark.characterOffset` through for a 书签 tap, so
    /// jumping to a bookmark saved mid-chapter (see `Bookmark.characterOffset`'s doc comment) lands
    /// on the actual spot instead of the chapter's first page.
    let onSelectChapter: (Int, Int?) -> Void
    /// Runs the caller's title-scoped purification rules over every chapter title at once (see
    /// `ReplaceRuleApplier.applyToTitles`); nil hides the "标题使用净化规则" toggle.
    var purifyTitles: (([String]) async -> [String])? = nil
    /// The 标注 tab's book; nil hides the tab.
    var annotationSource: AnnotationTabSource? = nil

    @State private var selectedTab: Tab = .toc
    @State private var bookmarks: [Bookmark] = []
    @State private var searchKeyword = ""
    // Real bug found comparing against Legado: this drawer's own "全文搜索" tab is a lightweight
    // reimplementation of `ChapterContentSearchView` (see this type's own doc comment for why it's
    // not embedded directly), but it never got that view's regex-mode toggle -- the same feature
    // behaved differently depending on which of the two search entry points the user happened to
    // open.
    @State private var isRegexSearch = false
    @State private var searchableChapters: [(index: Int, title: String, text: String)] = []
    @State private var searchResults: [ChapterSearchMatch] = []
    @State private var isLoadingSearchChapters = true
    @State private var downloadedIndices: Set<Int>?
    @State private var collapsedVolumes: Set<Int> = []
    @State private var bookmarkKeyword = ""
    @State private var bookmarkExportURL: URL?
    @State private var annotations: [TextAnnotation] = []
    @State private var annotationKeyword = ""
    @State private var annotationExportURL: URL?
    @State private var editingAnnotation: TextAnnotation?
    @State private var purifiedTitles: [String]?
    @AppStorage(TocDisplaySettings.showWordCountKey) private var showWordCount = true
    @AppStorage(TocDisplaySettings.useReplaceForTitleKey) private var useReplaceForTitle = false

    private enum Tab: String, CaseIterable, Identifiable {
        case toc, bookmark, annotation, search, purify

        var id: String { rawValue }

        var title: String {
            switch self {
            case .toc: return "目录"
            case .bookmark: return "书签"
            case .annotation: return "标注"
            case .search: return "全文搜索"
            case .purify: return "净化规则"
            }
        }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if isPresented {
                // Real usage feedback: the scrim behind the drawer wasn't noticeable enough to tell
                // the drawer is actually "on top" (reference screenshot shows a clearly darkened
                // reading area behind it). 0.35 read as too subtle on a light-themed background;
                // bumped to 0.55 to match.
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    .onTapGesture { isPresented = false }
                    .transition(.opacity)

                VStack(spacing: 0) {
                    tabBar
                    Divider()
                    content
                }
                .frame(width: min(320, UIScreen.main.bounds.width * 0.82))
                .frame(maxHeight: .infinity)
                .background(.regularMaterial)
                .ignoresSafeArea(edges: .vertical)
                .transition(.move(edge: .leading))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: isPresented)
        .task(id: isPresented) {
            guard isPresented else { return }
            async let loadedBookmarks = bookmarkStore.bookmarks(bookIdentifier: bookIdentifier)
            async let loadedChapters = loadChaptersForSearch()
            bookmarks = (try? await loadedBookmarks) ?? []
            if let annotationSource {
                annotations = (try? await annotationSource.store.annotations(bookKey: annotationSource.bookKey)) ?? []
            }
            searchableChapters = await loadedChapters
            isLoadingSearchChapters = false
            searchResults = ChapterContentSearch.search(chapters: searchableChapters, keyword: searchKeyword, isRegex: isRegexSearch)
            if let loadDownloadedIndices {
                downloadedIndices = await loadDownloadedIndices()
            }
            await refreshPurifiedTitles()
        }
        .onChange(of: useReplaceForTitle) { _, _ in Task { await refreshPurifiedTitles() } }
    }

    private func refreshPurifiedTitles() async {
        // Re-run on every open: the chapter list can change underneath (换源 inside the reader).
        guard useReplaceForTitle, let purifyTitles else { return }
        purifiedTitles = await purifyTitles(chapters.map(\.title))
    }

    private func displayTitle(at position: Int) -> String {
        if useReplaceForTitle, let purifiedTitles, purifiedTitles.indices.contains(position) { return purifiedTitles[position] }
        return chapters[position].title
    }

    @State private var tocKeyword = ""
    @State private var isTocReversed = false

    private var volumeFlags: [Bool] { chapters.map(\.isVolume) }

    private var currentVolumePosition: Int? {
        guard let position = chapters.firstIndex(where: { $0.id == currentIndex }) else { return nil }
        return TocVolumeGrouping.owningVolumes(isVolume: volumeFlags)[position]
    }

    private var tocSettingsMenu: some View {
        Menu {
            Toggle("显示章节字数", isOn: $showWordCount)
            if purifyTitles != nil {
                Toggle("标题使用净化规则", isOn: $useReplaceForTitle)
            }
            if TocVolumeGrouping.hasVolumes(volumeFlags) {
                Button(collapsedVolumes.isEmpty ? "折叠全部卷" : "展开全部卷") {
                    collapsedVolumes = collapsedVolumes.isEmpty
                        ? Set(chapters.indices.filter { chapters[$0].isVolume }) : []
                }
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(Tab.allCases.filter { $0 != .annotation || annotationSource != nil }) { tab in
                Button {
                    selectedTab = tab
                } label: {
                    Text(tab.title)
                        .font(.caption)
                        .fontWeight(selectedTab == tab ? .semibold : .regular)
                        .foregroundStyle(selectedTab == tab ? Color.accentColor : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.plain)
            }
            if selectedTab == .toc {
                tocSettingsMenu
            }
        }
        .padding(.top, 44)
    }

    @ViewBuilder
    private var content: some View {
        switch selectedTab {
        case .toc: tocList
        case .bookmark: bookmarkList
        case .annotation: annotationList
        case .search: searchTab
        case .purify: purifyTab
        }
    }

    /// Positions shown in the 目录 tab: volume folding as before, narrowed by the keyword box and
    /// flipped by 倒序 -- the reference drawer's 「共N章 倒序」 header and 「请输入关键字」 field.
    private var tocPositions: [Int] {
        let key = tocKeyword.trimmingCharacters(in: .whitespaces)
        var positions: [Int]
        if key.isEmpty {
            positions = TocVolumeGrouping.visiblePositions(isVolume: volumeFlags, collapsed: collapsedVolumes)
        } else {
            positions = chapters.indices.filter { !chapters[$0].isVolume && displayTitle(at: $0).localizedCaseInsensitiveContains(key) }
        }
        if isTocReversed { positions.reverse() }
        return positions
    }

    private var tocList: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    HStack {
                        Text("共\(chapters.filter { !$0.isVolume }.count)章")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(isTocReversed ? "正序" : "倒序") { isTocReversed.toggle() }
                            .font(.caption)
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
                        TextField("请输入关键字", text: $tocKeyword)
                            .font(.subheadline)
                            .autocorrectionDisabled()
                        if !tocKeyword.isEmpty {
                            Button {
                                tocKeyword = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                .padding(.horizontal)
                .padding(.bottom, 6)

            List(tocPositions, id: \.self) { position in
                let item = chapters[position]
                // A volume header never opens as a chapter (Legado doesn't allow it either); tapping
                // it folds/unfolds the chapters under it, and the volume holding the current chapter
                // is highlighted.
                if item.isVolume {
                    Button {
                        if collapsedVolumes.contains(position) {
                            collapsedVolumes.remove(position)
                        } else {
                            collapsedVolumes.insert(position)
                        }
                    } label: {
                        HStack {
                            Image(systemName: collapsedVolumes.contains(position) ? "chevron.right" : "chevron.down")
                                .font(.caption)
                            Text(displayTitle(at: position))
                                .font(.subheadline.bold())
                            Spacer()
                        }
                        .foregroundStyle(position == currentVolumePosition ? Color.accentColor : Color.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .id(item.id)
                } else {
                    Button {
                        onSelectChapter(item.id, nil)
                        isPresented = false
                    } label: {
                        // No `.lineLimit` -- real usage feedback, with a reference screenshot, pointed
                        // out a long chapter title just vanished (clipped to one line with no ellipsis
                        // given the plain `HStack` layout) instead of wrapping to a second line the
                        // way the reference app shows it.
                        HStack(alignment: .top) {
                            Text(displayTitle(at: position))
                                .foregroundStyle(chapterTextColor(for: item.id))
                                .fontWeight(item.id == currentIndex ? .semibold : .regular)
                            Spacer(minLength: 8)
                            if showWordCount, let wordCount = item.wordCount, !wordCount.isEmpty {
                                Text(wordCount)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            // Real gap found comparing against Legado: same VIP-lock gap as
                            // `TocView.tocRow` -- see its matching doc comment.
                            if item.isVip && !item.isPay {
                                Image(systemName: "lock.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                            // Real usage feedback, same screenshot: chapters already saved to disk
                            // (read, or simply prefetched ahead of where you are) show nothing extra;
                            // chapters that would still need a network fetch get a small cloud glyph,
                            // so you can tell at a glance how far ahead you can keep reading offline.
                            if let downloadedIndices, !downloadedIndices.contains(item.id) {
                                Image(systemName: "icloud")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .id(item.id)
                }
            }
            .listStyle(.plain)
            .onAppear { proxy.scrollTo(currentIndex, anchor: .center) }

                // 回到顶部 / 定位到当前章节 / 到底部, as in the reference drawer's bottom row.
                HStack {
                    tocJumpButton("arrow.up.to.line", label: "顶部") {
                        if let first = tocPositions.first { proxy.scrollTo(chapters[first].id, anchor: .top) }
                    }
                    tocJumpButton("scope", label: "当前章节") {
                        proxy.scrollTo(currentIndex, anchor: .center)
                    }
                    tocJumpButton("arrow.down.to.line", label: "底部") {
                        if let last = tocPositions.last { proxy.scrollTo(chapters[last].id, anchor: .bottom) }
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    private func tocJumpButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation { action() }
        } label: {
            Image(systemName: icon)
                .font(.body)
                .frame(maxWidth: .infinity, minHeight: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Matches the reference screenshot's three-way distinction: chapters before wherever you
    /// currently are read as already-read (dimmed), the current chapter itself stands out (accent
    /// color, bold), and everything after it reads as plain not-yet-read text. Purely index-relative
    /// to `currentIndex` -- no separate "read" bit is persisted anywhere, matching how a linear novel
    /// reader is actually used (you don't jump around and mark chapters read out of order).
    private func chapterTextColor(for index: Int) -> Color {
        if index == currentIndex { return .accentColor }
        if index < currentIndex { return .secondary }
        return .primary
    }

    private var filteredBookmarks: [Bookmark] {
        bookmarks.filter { $0.matches(keyword: bookmarkKeyword) }
    }

    /// Legado's TOC 书签 tab: searchable, exportable. Export writes this book's bookmarks only, in the
    /// same Markdown format as the all-bookmarks screen (`BookmarkExporter`).
    private var bookmarkList: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索书签", text: $bookmarkKeyword)
                    .textFieldStyle(.plain)
                Button {
                    exportBookmarks()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(bookmarks.isEmpty)
            }
            .padding(8)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            .padding([.horizontal, .top], 8)

            if bookmarks.isEmpty {
                ContentUnavailableView("还没有书签", systemImage: "bookmark")
            } else if filteredBookmarks.isEmpty {
                ContentUnavailableView.search(text: bookmarkKeyword)
            } else {
                List(filteredBookmarks) { bookmark in
                    Button {
                        onSelectChapter(bookmark.chapterIndex, bookmark.characterOffset)
                        isPresented = false
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(bookmark.chapterTitle).lineLimit(1)
                            if let excerpt = bookmark.excerpt, !excerpt.isEmpty {
                                Text(excerpt).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            if let note = bookmark.note, !note.isEmpty {
                                Text(note).font(.caption).foregroundStyle(.blue).lineLimit(2)
                            }
                            Text(bookmark.createdAt, style: .date)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
        }
        .sheet(isPresented: Binding(get: { bookmarkExportURL != nil }, set: { if !$0 { bookmarkExportURL = nil } })) {
            if let bookmarkExportURL {
                ShareSheet(items: [bookmarkExportURL])
            }
        }
    }

    private var filteredAnnotations: [TextAnnotation] {
        annotations.filter { $0.matches(keyword: annotationKeyword) }
    }

    /// 标注 tab (Legado / Readest): this book's 划线 and 笔记 in reading order -- tap one to jump
    /// there, swipe to edit or delete, export them all as Markdown.
    private var annotationList: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索划线和笔记", text: $annotationKeyword)
                    .textFieldStyle(.plain)
                Button {
                    exportAnnotations()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(annotations.isEmpty)
                .accessibilityLabel("导出划线和笔记")
            }
            .padding(8)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            .padding([.horizontal, .top], 8)

            if annotations.isEmpty {
                ContentUnavailableView(
                    "还没有划线", systemImage: "highlighter",
                    description: Text("长按段落选「选择文字」，选中后点「划线」或「写笔记」")
                )
            } else if filteredAnnotations.isEmpty {
                ContentUnavailableView.search(text: annotationKeyword)
            } else {
                List(filteredAnnotations) { annotation in
                    Button {
                        onSelectChapter(annotation.chapterIndex, annotation.startOffset)
                        isPresented = false
                    } label: {
                        AnnotationRow(annotation: annotation)
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button(role: .destructive) {
                            deleteAnnotation(annotation)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        Button {
                            editingAnnotation = annotation
                        } label: {
                            Label("编辑", systemImage: "square.and.pencil")
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .sheet(item: $editingAnnotation) { annotation in
            AnnotationEditView(annotation: annotation, onSave: { saveAnnotation($0) }, onDelete: { deleteAnnotation($0) })
        }
        .sheet(isPresented: Binding(get: { annotationExportURL != nil }, set: { if !$0 { annotationExportURL = nil } })) {
            if let annotationExportURL {
                ShareSheet(items: [annotationExportURL])
            }
        }
    }

    private func saveAnnotation(_ annotation: TextAnnotation) {
        guard let annotationSource else { return }
        if let index = annotations.firstIndex(where: { $0.id == annotation.id }) {
            annotations[index] = annotation
        }
        Task {
            try? await annotationSource.store.save(annotation)
            annotationSource.onChange()
        }
    }

    private func deleteAnnotation(_ annotation: TextAnnotation) {
        guard let annotationSource else { return }
        annotations.removeAll { $0.id == annotation.id }
        Task {
            try? await annotationSource.store.remove(id: annotation.id)
            annotationSource.onChange()
        }
    }

    private func exportAnnotations() {
        guard let annotationSource else { return }
        let name = annotationSource.bookTitle.isEmpty ? "划线" : annotationSource.bookTitle
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(TxtExporter.sanitizedFileName(name) + "-划线笔记.md")
        let markdown = AnnotationExporter.markdown(
            bookTitle: annotationSource.bookTitle, author: annotationSource.bookAuthor, annotations
        )
        guard (try? markdown.write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        annotationExportURL = url
    }

    private func exportBookmarks() {
        let fileName = TxtExporter.sanitizedFileName(bookmarks.first?.bookTitle ?? "书签") + "-书签.md"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        guard (try? BookmarkExporter.markdown(bookmarks).write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        bookmarkExportURL = url
    }

    private var isSearchPatternInvalid: Bool {
        let trimmed = searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        return isRegexSearch && !trimmed.isEmpty && !ChapterContentSearch.isValidPattern(trimmed)
    }

    private func refreshDrawerSearchResults() {
        guard !isSearchPatternInvalid else {
            searchResults = []
            return
        }
        searchResults = ChapterContentSearch.search(chapters: searchableChapters, keyword: searchKeyword, isRegex: isRegexSearch)
    }

    private var searchTab: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索本书内容", text: $searchKeyword)
                    .textFieldStyle(.plain)
                    .onChange(of: searchKeyword) { _, _ in refreshDrawerSearchResults() }
                Toggle("正则", isOn: $isRegexSearch)
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .onChange(of: isRegexSearch) { _, _ in refreshDrawerSearchResults() }
            }
            .padding(8)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            .padding([.horizontal, .top], 8)

            if let searchScopeNotice {
                Text(searchScopeNotice)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.top, 4)
            }

            List {
                if isLoadingSearchChapters {
                    ProgressView("正在准备搜索…")
                } else if isSearchPatternInvalid {
                    ContentUnavailableView("正则表达式无效", systemImage: "exclamationmark.triangle")
                } else if searchResults.isEmpty && !searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("没有找到", systemImage: "magnifyingglass")
                }
                ForEach(searchResults) { match in
                    Button {
                        onSelectChapter(match.chapterIndex, nil)
                        isPresented = false
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(match.chapterTitle).font(.subheadline)
                            Text(match.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.plain)
        }
    }

    private var purifyTab: some View {
        List {
            Section("本章命中的净化规则") {
                if matchedReplaceRules.isEmpty {
                    Text("本章没有命中任何净化规则").foregroundStyle(.secondary)
                } else {
                    ForEach(matchedReplaceRules) { rule in
                        Text(rule.name)
                    }
                }
            }
            Section {
                NavigationLink("管理全部净化规则") {
                    ReplaceRuleListView()
                }
            }
        }
        .listStyle(.plain)
    }
}
