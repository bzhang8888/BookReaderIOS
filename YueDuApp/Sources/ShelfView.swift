import SwiftUI
import BookSourceModel
import WebBookOrchestrator
import Persistence

struct ShelfView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var books: [ShelfBook] = []
    /// `ShelfSort` raw value (same key and raw values as the old three-option sort).
    @AppStorage("shelf.sortOption") private var sortRaw = ShelfSort.recentlyRead.rawValue
    private var sortOption: ShelfSort { ShelfSort(stored: sortRaw) }
    /// 手动排序's drag mode (list only; shows drag handles).
    @State private var isReordering = false
    @AppStorage(ShelfDisplaySettings.groupModeKey) private var groupMode: ShelfGroupDisplayMode = .sections
    @AppStorage(ShelfDisplaySettings.selectedTabKey) private var selectedTabRaw = ShelfGroupTab.all.rawValue
    @AppStorage(ShelfDisplaySettings.showCoverKey) private var showCover = true
    @AppStorage(ShelfDisplaySettings.showUnreadKey) private var showUnread = true
    @AppStorage(ShelfDisplaySettings.showLatestChapterKey) private var showLatestChapter = true
    @AppStorage(ShelfDisplaySettings.showProgressKey) private var showProgress = true
    @State private var isShowingDisplaySettings = false
    /// Default-cover pool from the 封面图集 group marked default (see `CoverGalleryGroupStore`).
    @State private var defaultCoverPool: CoverGalleryPicker.Pool?
    @State private var changeSourceTarget: ShelfBook?
    @State private var detailTarget: ShelfBook?
    @State private var groupPickerTarget: ShelfBook?
    /// The book whose "…" action sheet is open, and the action picked in it -- run once the sheet
    /// has finished closing, so an action that opens another sheet doesn't collide with it.
    @State private var actionTarget: ShelfBook?
    @State private var pendingAction: (ShelfBookAction, ShelfBook)?
    @State private var listenTarget: ShelfBook?
    @State private var coverTarget: ShelfBook?
    @State private var cacheTarget: ShelfBook?
    @State private var renameTarget: ShelfBook?
    @State private var renameName = ""
    @State private var renameAuthor = ""
    @State private var deleteTarget: ShelfBook?
    @State private var actionMessage: String?
    /// Source name per source URL, for the source chip on each row (the reference shelf shows
    /// which source a book is read from).
    @State private var sourceNames: [String: String] = [:]
    @State private var isAutoGrouping = false
    @State private var isSelecting = false
    @State private var selectedBookUrls: Set<String> = []
    @State private var isShowingBatchGroupPicker = false
    @State private var isShowingBatchDeleteConfirm = false
    @State private var isShowingBatchExportSheet = false
    @State private var batchExportItems: [Any] = []
    @State private var isBatchExporting = false
    @State private var isBatchChangingSource = false
    // Real bug found comparing against Legado: batch 换源 used to search *every* enabled source
    // independently for each selected book and take whichever matched first -- two books in one
    // batch could legitimately land on two different new sources. Legado's own batch change-source
    // always has the user pick exactly one target source up front, then migrates every selected book
    // onto that same source. `batchSourcePickerOptions` is populated right before showing the sheet.
    @State private var isShowingBatchSourcePicker = false
    @State private var batchSourcePickerOptions: [BookSource] = []
    @State private var batchChangeSourceSummary: String?
    @State private var registeredGroupNames: [String] = []
    @State private var isCheckingUpdates = false
    @State private var updateCheckSummary: String?
    // Per-book progress for "检查更新", matching Legado's per-row loading spinner while a shelf
    // refresh runs: every target goes in up front, each leaves as its own TOC fetch finishes.
    @State private var isShowingAddByUrl = false
    @State private var updatingBookUrls: Set<String> = []
    @State private var updateCheckProgress: (done: Int, total: Int)?
    /// Short note after an automatic / pull-to-refresh check (the toolbar button keeps its alert).
    @State private var updateNote: String?
    @AppStorage(ShelfDisplaySettings.autoRefreshKey) private var autoRefreshOnLaunch = true
    @AppStorage(ShelfDisplaySettings.layoutKey) private var layoutRaw = ShelfLayout.list.rawValue
    private var layout: ShelfLayout { ShelfLayout(stored: layoutRaw) }
    private static var didAutoCheckThisLaunch = false
    /// WebDAV 同步阅读进度: shelf positions saved further on elsewhere are taken over once per launch.
    private static var didPullProgressThisLaunch = false
    private static var didSyncLocalThisLaunch = false
    /// CI's screenshot runs pass one of these launch arguments; a real launch never does.
    private static var isUITesting: Bool {
        UserDefaults.standard.object(forKey: "selectedTabIndex") != nil
            || UserDefaults.standard.string(forKey: "uiTestingScreen") != nil
    }

    /// How a check reports back: the toolbar button's alert, or a short note at the top.
    private enum UpdateCheckReport {
        case alert, note, noteIfUpdated
    }

    /// Sections books by `groups` -- a mix of names assigned by the "自动分组" tag-rule sweep and
    /// ones set manually via the row's "改分组" menu; both write the same field (see `ShelfBook
    /// .groups`'s doc comment), so there's no separate "manual group" data model to keep in sync.
    /// A book in more than one group appears once per section it belongs to (real multi-group
    /// membership, not just a single-group tag) -- un-grouped books land in a synthetic "未分组"
    /// section, sorted last.
    private var groupedSections: [(key: String, books: [ShelfBook])] {
        var grouped: [String: [ShelfBook]] = [:]
        for book in books {
            let trimmedGroups = book.groups.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if trimmedGroups.isEmpty {
                grouped["未分组", default: []].append(book)
            } else {
                for group in trimmedGroups {
                    grouped[group, default: []].append(book)
                }
            }
        }
        return grouped.sorted { lhs, rhs in
            if lhs.key == "未分组" { return false }
            if rhs.key == "未分组" { return true }
            return lhs.key.localizedStandardCompare(rhs.key) == .orderedAscending
        }.map { (key: $0.key, books: $0.value) }
    }

    private var hasAnyGroup: Bool {
        books.contains { !$0.groups.isEmpty }
    }

    /// Merges group names still in live use on the shelf with ones registered in `shelfGroupStore`
    /// but not currently assigned to any book -- otherwise a group created ahead of time via
    /// `ShelfGroupManagementView` would never show up here as a pickable option.
    private var existingGroupNames: [String] {
        var names = Set(groupedSections.map(\.key).filter { $0 != "未分组" })
        names.formUnion(registeredGroupNames)
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var groupTabs: [ShelfGroupTab] {
        ShelfGroupTabs.tabs(books: books, registeredGroups: registeredGroupNames)
    }

    /// Falls back to 全部 when the remembered tab's group no longer exists (renamed/deleted).
    private var selectedTab: ShelfGroupTab {
        let tab = ShelfGroupTab(rawValue: selectedTabRaw)
        return groupTabs.contains(tab) ? tab : .all
    }

    private var showsTabBar: Bool { groupMode == .tabs && hasAnyGroup }

    /// The books the flat (non-sectioned) list shows: every book, or just the selected tab's.
    private var visibleBooks: [ShelfBook] {
        showsTabBar ? ShelfGroupTabs.filter(books, by: selectedTab) : books
    }

    var body: some View {
        NavigationStack {
            shelfContainer
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsTabBar { groupTabBar }
            }
            .navigationTitle("书架")
            .toolbar { toolbarContent }
            .task {
                // Local books are shelf entries too (「本地」); bring them in once per launch (and
                // after imports, see `AppEnvironment.syncLocalShelf`).
                if !Self.didSyncLocalThisLaunch {
                    Self.didSyncLocalThisLaunch = true
                    await env.syncLocalShelf()
                }
                await reload()
                if !Self.didPullProgressThisLaunch, !Self.isUITesting {
                    Self.didPullProgressThisLaunch = true
                    Task {
                        let changed = (try? await ReadingProgressCloud.pullAll(shelfStore: env.shelfStore, httpClient: env.httpClient)) ?? 0
                        if changed > 0 { await reload() }
                    }
                }
                // Legado's 自动刷新: one check per app launch, quietly -- only a note when
                // something actually updated. Never during CI screenshot runs.
                guard autoRefreshOnLaunch, !Self.didAutoCheckThisLaunch, !Self.isUITesting else { return }
                Self.didAutoCheckThisLaunch = true
                await checkForUpdates(report: .noteIfUpdated)
            }
            .refreshable {
                await reload()
                // Pulling down also checks for new chapters (in the background -- the toolbar shows
                // progress, so the pull spinner doesn't sit there for the whole sweep).
                if !isCheckingUpdates {
                    Task { await checkForUpdates(report: .note) }
                }
            }
            .overlay(alignment: .top) {
                if let updateNote {
                    Text(updateNote)
                        .font(.caption)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
                        .padding(.top, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: updateNote)
            .navigationDestination(isPresented: Binding(
                get: { detailTarget != nil },
                set: { if !$0 { detailTarget = nil } }
            )) {
                if let detailTarget {
                    ShelfBookDetailView(book: detailTarget)
                }
            }
            .sheet(item: $changeSourceTarget) { book in
                NavigationStack {
                    ChangeSourceView(
                        currentBookSourceUrl: book.bookSourceUrl, bookName: book.name, bookAuthor: book.author
                    ) { newSource, match in
                        await switchSource(of: book, to: newSource, match: match)
                    }
                }
            }
            .sheet(item: $groupPickerTarget) { book in
                ShelfGroupPickerView(existingGroups: existingGroupNames, initialGroups: book.groups) { newGroups in
                    await setGroups(of: book, to: newGroups)
                }
            }
            .sheet(isPresented: $isShowingBatchGroupPicker) {
                ShelfGroupPickerView(existingGroups: existingGroupNames) { newGroups in
                    await batchSetGroups(to: newGroups)
                }
            }
            .sheet(isPresented: $isShowingBatchSourcePicker) {
                NavigationStack {
                    List(batchSourcePickerOptions, id: \.bookSourceUrl) { candidate in
                        Button {
                            isShowingBatchSourcePicker = false
                            Task { await batchChangeSource(to: candidate) }
                        } label: {
                            Text(candidate.bookSourceName)
                        }
                    }
                    .overlay {
                        if batchSourcePickerOptions.isEmpty {
                            ContentUnavailableView("没有可用的书源", systemImage: "tray")
                        }
                    }
                    .navigationTitle("选择目标书源")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { isShowingBatchSourcePicker = false }
                        }
                    }
                }
            }
            .sheet(isPresented: $isShowingBatchExportSheet) {
                ShareSheet(items: batchExportItems)
            }
            .sheet(isPresented: $isShowingAddByUrl) {
                AddBookByUrlView { await reload() }
            }
            .sheet(item: $actionTarget, onDismiss: runPendingAction) { book in
                ShelfBookActionSheet(book: book) { action in
                    pendingAction = (action, book)
                }
            }
            .sheet(item: $coverTarget) { book in
                CoverPickerView(bookName: book.name) { url in
                    try? await env.shelfStore.setCoverUrl(bookUrl: book.bookUrl, coverUrl: url)
                    await reload()
                }
            }
            .sheet(item: $cacheTarget, onDismiss: { Task { await reload() } }) { book in
                ShelfBookCacheSheet(book: book)
            }
            .navigationDestination(isPresented: Binding(
                get: { listenTarget != nil },
                set: { if !$0 { listenTarget = nil } }
            )) {
                if let listenTarget {
                    ShelfBookResumeView(book: listenTarget, startsReadAloud: true)
                }
            }
            .alert("重命名", isPresented: Binding(
                get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } }
            )) {
                TextField("书名", text: $renameName)
                TextField("作者", text: $renameAuthor)
                Button("保存") {
                    if let book = renameTarget {
                        Task {
                            try? await env.shelfStore.setCustomInfo(
                                bookUrl: book.bookUrl,
                                name: renameName == book.name ? nil : renameName,
                                author: renameAuthor == (book.author ?? "") ? nil : renameAuthor,
                                intro: book.customIntro
                            )
                            await reload()
                        }
                    }
                    renameTarget = nil
                }
                Button("取消", role: .cancel) { renameTarget = nil }
            } message: {
                Text("只改书架上显示的名字，不影响书源")
            }
            .confirmationDialog(
                "删除《\(deleteTarget?.name ?? "")》？", isPresented: Binding(
                    get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }
                ), titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let book = deleteTarget { delete([book]) }
                    deleteTarget = nil
                }
                Button("取消", role: .cancel) { deleteTarget = nil }
            } message: {
                Text(deleteTarget?.isLocal == true
                    ? "这是本地书，书的文件会一起删除，无法恢复。"
                    : "删除后无法恢复，阅读进度和分组也会一起丢失。")
            }
            .alert("提示", isPresented: Binding(
                get: { actionMessage != nil }, set: { if !$0 { actionMessage = nil } }
            )) {
                Button("好") { actionMessage = nil }
            } message: {
                Text(actionMessage ?? "")
            }
            .sheet(isPresented: $isShowingDisplaySettings) {
                ShelfDisplaySettingsView()
            }
            .confirmationDialog(
                "确定要删除选中的 \(selectedBookUrls.count) 本书吗？", isPresented: $isShowingBatchDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("删除 \(selectedBookUrls.count) 本书", role: .destructive) { batchDelete() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后无法恢复，阅读进度和分组也会一起丢失。")
            }
            .alert("批量换源", isPresented: Binding(
                get: { batchChangeSourceSummary != nil }, set: { if !$0 { batchChangeSourceSummary = nil } }
            )) {
                Button("好") { batchChangeSourceSummary = nil }
            } message: {
                Text(batchChangeSourceSummary ?? "")
            }
            .alert("检查更新", isPresented: Binding(
                get: { updateCheckSummary != nil }, set: { if !$0 { updateCheckSummary = nil } }
            )) {
                Button("好") { updateCheckSummary = nil }
            } message: {
                Text(updateCheckSummary ?? "")
            }
        }
    }

    @ViewBuilder
    private var shelfListContent: some View {
        if books.isEmpty {
            ContentUnavailableView(
                "书架是空的", systemImage: "books.vertical",
                description: Text("点右上角搜索图标找一本书，加入书架")
            )
        } else if groupMode == .sections && hasAnyGroup && !isReordering {
            ForEach(groupedSections, id: \.key) { section in
                Section(header: Text(section.key)) {
                    ForEach(section.books) { book in
                        bookRow(book)
                    }
                    .onDelete(perform: isSelecting ? nil : { offsets in delete(offsets.map { section.books[$0] }) })
                }
            }
        } else {
            let shown = isReordering && groupMode == .sections ? books : visibleBooks
            if isReordering {
                Text("按住右边的 ≡ 上下拖动，放到想要的位置。置顶的书始终排在最前面。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(shown) { book in
                bookRow(book)
            }
            .onDelete(perform: (isSelecting || isReordering) ? nil : { offsets in delete(offsets.map { shown[$0] }) })
            .onMove(perform: isReordering ? { source, destination in move(shown, from: source, to: destination) } : nil)
            if shown.isEmpty {
                Text("这个分组里还没有书").foregroundStyle(.secondary)
            }
        }
    }

    /// 列表 or 网格 (书架显示设置 → 布局).
    @ViewBuilder
    private var shelfContainer: some View {
        if layout.isGrid && !books.isEmpty && !isReordering {
            ScrollView {
                shelfGridContent
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        } else {
            List {
                shelfListContent
            }
            .environment(\.editMode, .constant(isReordering ? .active : .inactive))
        }
    }

    /// The cover grid: same grouping (分区 / 标签页 / 不分组), selection mode and actions as the
    /// list, one cover card per book.
    @ViewBuilder
    private var shelfGridContent: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: layout.columns)
        if groupMode == .sections && hasAnyGroup {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16, pinnedViews: [.sectionHeaders]) {
                ForEach(groupedSections, id: \.key) { section in
                    Section {
                        ForEach(section.books, id: \.bookUrl) { book in
                            gridCell(book)
                        }
                    } header: {
                        Text(section.key)
                            .font(.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                            .background(.background)
                    }
                }
            }
        } else {
            let shown = visibleBooks
            if shown.isEmpty {
                Text("这个分组里还没有书")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(shown) { book in
                        gridCell(book)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func gridCell(_ book: ShelfBook) -> some View {
        if isSelecting {
            Button {
                toggleSelection(book)
            } label: {
                gridCellContent(book)
                    .overlay(alignment: .topLeading) {
                        Image(systemName: selectedBookUrls.contains(book.bookUrl) ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, selectedBookUrls.contains(book.bookUrl) ? Color.accentColor : Color.black.opacity(0.35))
                            .padding(4)
                    }
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink {
                ShelfBookResumeView(book: book)
            } label: {
                gridCellContent(book)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button {
                    actionTarget = book
                } label: {
                    Label("更多操作", systemImage: "ellipsis.circle")
                }
                Button {
                    detailTarget = book
                } label: {
                    Label("详情", systemImage: "info.circle")
                }
                Button {
                    Task { await togglePinned(book) }
                } label: {
                    pinLabel(for: book)
                }
                if !book.isLocal {
                    Button {
                        changeSourceTarget = book
                    } label: {
                        Label("换源", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            }
        }
    }

    private func gridCellContent(_ book: ShelfBook) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Color.clear
                    .aspectRatio(3 / 4, contentMode: .fit)
                    .overlay { coverImage(book) }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(alignment: .bottomLeading) {
                        if book.pinnedAt != nil {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(.white)
                                .padding(4)
                                .background(Color.indigo, in: Circle())
                                .padding(4)
                        }
                    }
                    .overlay {
                        if updatingBookUrls.contains(book.bookUrl) {
                            ProgressView()
                                .padding(6)
                                .background(.thinMaterial, in: Circle())
                        }
                    }
                if showUnread, let unread = unreadCount(for: book), unread > 0 {
                    Text(unread > 99 ? "99+" : "\(unread)")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.red, in: Capsule())
                        .offset(x: 4, y: -4)
                }
            }
            Text(book.customName ?? book.name)
                .font(layout.columns >= 5 ? .caption : .footnote)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .foregroundStyle(.primary)
            if showProgress, let progress = book.readingProgress, let text = book.readingProgressText {
                progressBar(progress, text: layout.columns >= 5 ? nil : text)
            }
            if layout.columns <= 4, let author = book.customAuthor ?? book.author, !author.isEmpty {
                Text(author)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }

    /// Legado's bookshelf group `TabLayout`: horizontally scrolling chips above the list.
    private var groupTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(groupTabs, id: \.self) { tab in
                    let isSelected = tab == selectedTab
                    Button {
                        selectedTabRaw = tab.rawValue
                        selectedBookUrls.removeAll()
                    } label: {
                        Text(tab.displayName)
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    // Broken out of `body` into its own `@ToolbarContentBuilder` property (rather than inlined in
    // `.toolbar { }`) for the same reason `SourceCheckView` needed splitting into sub-views this
    // session: a real "compiler unable to type-check this expression in reasonable time" build
    // break that Windows-local `swift test` can never catch, only actually compiling the App
    // target (i.e. the macOS CI runners) can. Keeping each toolbar section as its own small
    // expression avoids relearning that lesson here too.
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if isReordering {
                Button("完成") { isReordering = false }
                    .fontWeight(.semibold)
            } else {
                Button(isSelecting ? "完成" : "选择") {
                    isSelecting.toggle()
                    if !isSelecting { selectedBookUrls.removeAll() }
                }
                .disabled(books.isEmpty)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            NavigationLink {
                GlobalSearchView()
            } label: {
                Label("搜索", systemImage: "magnifyingglass")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                Task { await autoGroup() }
            } label: {
                if isAutoGrouping {
                    ProgressView()
                } else {
                    Label("自动分组", systemImage: "tag")
                }
            }
            .disabled(isAutoGrouping || books.isEmpty)
        }
        ToolbarItem(placement: .primaryAction) {
            NavigationLink {
                LocalBookListView()
            } label: {
                Label("本地书籍", systemImage: "doc.text")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            NavigationLink {
                ShelfGroupManagementView()
            } label: {
                Label("分组管理", systemImage: "folder.badge.gearshape")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                Task { await checkForUpdates() }
            } label: {
                if isCheckingUpdates {
                    HStack(spacing: 4) {
                        ProgressView()
                        if let progress = updateCheckProgress {
                            Text("\(progress.done)/\(progress.total)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Label("检查更新", systemImage: "arrow.clockwise")
                }
            }
            .disabled(isCheckingUpdates || books.isEmpty)
        }
        ToolbarItem(placement: .primaryAction) {
            NavigationLink {
                ShelfListImportExportView()
            } label: {
                Label("书单导入/导出", systemImage: "square.and.arrow.up.on.square")
            }
        }
        // One group, not three separate `ToolbarItem`s: `ToolbarContentBuilder` takes at most 10
        // children, and this builder already sits at that limit (the 11th item broke the device
        // build -- "extra argument in call" -- which Windows-side `swift test` can't catch).
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                isShowingAddByUrl = true
            } label: {
                Label("添加网址", systemImage: "link.badge.plus")
            }
            Button {
                isShowingDisplaySettings = true
            } label: {
                Label("书架显示设置", systemImage: "slider.horizontal.3")
            }
            Menu {
                ForEach(ShelfSort.allCases) { option in
                    Button {
                        sortRaw = option.rawValue
                        books = sorted(books)
                    } label: {
                        if sortOption == option {
                            Label(option.displayName, systemImage: "checkmark")
                        } else {
                            Text(option.displayName)
                        }
                    }
                }
                if sortOption == .manual {
                    Divider()
                    Button {
                        isSelecting = false
                        selectedBookUrls.removeAll()
                        isReordering = true
                    } label: {
                        Label("拖动调整顺序", systemImage: "line.3.horizontal")
                    }
                    .disabled(books.count < 2)
                }
            } label: {
                Label("排序", systemImage: "arrow.up.arrow.down")
            }
        }
        if isSelecting {
            batchActionsToolbarContent
        }
    }

    @ToolbarContentBuilder
    private var batchActionsToolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .bottomBar) {
            // Real gap found comparing against Legado: selection mode had no 全选/反选 -- only
            // tapping rows one at a time. `books.isEmpty` guards against toggling on/off with
            // nothing to select.
            Button(selectedBookUrls.count == visibleBooks.count && !visibleBooks.isEmpty ? "取消全选" : "全选") {
                toggleSelectAll()
            }
            .disabled(visibleBooks.isEmpty)
            Text("已选 \(selectedBookUrls.count) 本")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if isBatchChangingSource {
                ProgressView()
            } else {
                Button("换源") { Task { await presentBatchSourcePicker() } }
                    .disabled(selectedBookUrls.isEmpty)
            }
            Spacer()
            Button("移动分组") { isShowingBatchGroupPicker = true }
                .disabled(selectedBookUrls.isEmpty)
            Spacer()
            if isBatchExporting {
                ProgressView()
            } else {
                Button("导出") { batchExport() }
                    .disabled(selectedBookUrls.isEmpty)
            }
            Spacer()
            // Real gap found comparing against Legado: no batch 启用/禁用自动更新 (per-book toggle
            // already existed via the row's own "…" menu) and no batch 清除缓存, even though 换源/
            // 移动分组/导出/删除 all had batch equivalents. Folded into one menu rather than two more
            // standalone buttons, since the bottom bar was already getting crowded.
            Menu {
                Button {
                    Task { await batchSetCanUpdate(true) }
                } label: {
                    Label("恢复自动更新", systemImage: "play.circle")
                }
                Button {
                    Task { await batchSetCanUpdate(false) }
                } label: {
                    Label("停止自动更新", systemImage: "pause.circle")
                }
                Button {
                    Task { await batchClearCache() }
                } label: {
                    Label("清除缓存", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .disabled(selectedBookUrls.isEmpty)
            Spacer()
            Button("删除", role: .destructive) { isShowingBatchDeleteConfirm = true }
                .disabled(selectedBookUrls.isEmpty)
        }
    }

    @ViewBuilder
    private func bookRow(_ book: ShelfBook) -> some View {
        if isSelecting {
            Button {
                toggleSelection(book)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selectedBookUrls.contains(book.bookUrl) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selectedBookUrls.contains(book.bookUrl) ? Color.accentColor : Color.secondary)
                    bookRowContent(book)
                }
            }
            .buttonStyle(.plain)
        } else {
            // A visible "…" button per row, not a long-press context menu -- real usage feedback:
            // the reference reading app the user pointed at shows this menu from a tappable button
            // on each row, not a long-press gesture, which is both more discoverable and doesn't
            // fight with `NavigationLink`'s own tap target. `.buttonStyle(.plain)` on the Menu is
            // required here -- without it, a `List` row containing both a `NavigationLink` and
            // another tappable control lets the row's own navigation swallow taps meant for the
            // second control.
            HStack(spacing: 0) {
                NavigationLink {
                    ShelfBookResumeView(book: book)
                } label: {
                    bookRowContent(book)
                }
                Button {
                    actionTarget = book
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .swipeActions(edge: .leading) {
                if !book.isLocal {
                    Button {
                        changeSourceTarget = book
                    } label: {
                        Label("换源", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .tint(.orange)
                }
                Button {
                    Task { await togglePinned(book) }
                } label: {
                    pinLabel(for: book)
                }
                .tint(.indigo)
            }
        }
    }

    private func pinLabel(for book: ShelfBook) -> Label<Text, Image> {
        book.pinnedAt == nil
            ? Label("置顶", systemImage: "pin")
            : Label("取消置顶", systemImage: "pin.slash")
    }

    // Matches Legado_Max's real list-item layout (item_bookshelf_list.xml): cover thumbnail on the
    // left with an unread-count badge pinned to its top-right corner, title + icon-prefixed info
    // rows (author / last-read progress / latest update, shown as separate rows, not either/or) on
    // the right. This app never actually showed a cover thumbnail in the shelf row before this --
    // a real gap surfaced while matching Legado's layout, not just a restyle.
    @ViewBuilder
    private func bookRowContent(_ book: ShelfBook) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if showCover {
                coverThumbnail(book)
            }
            bookRowText(book)
        }
        .padding(.vertical, 2)
    }

    /// The book's cover, else a default-gallery picture, else a placeholder -- shared by the list
    /// row thumbnail and the grid card.
    private func coverImage(_ book: ShelfBook) -> some View {
        AsyncImage(url: book.coverUrl.flatMap(URL.init(string:))) { phase in
            if let image = phase.image {
                image.resizable().aspectRatio(contentMode: .fill)
            } else if let fallback = defaultCoverPool?.cover(for: book.bookUrl),
                      (book.coverUrl ?? "").isEmpty || phase.error != nil {
                // No cover of its own (or it failed to load): Legado's default-cover gallery.
                LocalImageThumbnail(url: fallback)
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .overlay { Image(systemName: "book.closed").foregroundStyle(.secondary) }
            }
        }
    }

    private func coverThumbnail(_ book: ShelfBook) -> some View {
        ZStack(alignment: .topTrailing) {
            coverImage(book)
            .frame(width: 56, height: 78)
            .clipShape(RoundedRectangle(cornerRadius: 4))

            if showUnread, let unread = unreadCount(for: book), unread > 0 {
                Text(unread > 99 ? "99+" : "\(unread)")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.red, in: Capsule())
                    .offset(x: 6, y: -6)
            }
        }
    }

    private func bookRowText(_ book: ShelfBook) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if book.pinnedAt != nil {
                    Image(systemName: "pin.fill")
                        .font(.caption)
                        .foregroundStyle(Color.indigo)
                        .accessibilityLabel("已置顶")
                }
                // 重命名 sets a display-only name/author; the shelf shows those first.
                Text(book.customName ?? book.name).font(.headline).lineLimit(2)
                if updatingBookUrls.contains(book.bookUrl) {
                    ProgressView().controlSize(.mini)
                }
                if !book.groups.isEmpty {
                    // Every group this book belongs to, not just whichever section it's
                    // currently being rendered under -- a book filed under both "玄幻" and
                    // "在读" shows both here regardless of which of those two sections drew it.
                    Text(book.groups.joined(separator: "、"))
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let sourceName = book.isLocal ? "本地" : sourceNames[book.bookSourceUrl], !sourceName.isEmpty {
                    Text(sourceName)
                        .font(.caption2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if let author = book.customAuthor ?? book.author, !author.isEmpty {
                shelfInfoRow(icon: "person.fill", text: author)
            }
            if let title = book.lastReadChapterTitle {
                shelfInfoRow(icon: "clock", text: "上次读到: \(title)" + (book.lastReadAt.map { " · \(Self.relativeTime($0))" } ?? ""))
            }
            if showLatestChapter, let last = book.lastChapterTitle, !last.isEmpty {
                shelfInfoRow(icon: "text.book.closed", text: "最新: \(last)")
            }
            if showProgress, let progress = book.readingProgress, let text = book.readingProgressText {
                progressBar(progress, text: text)
            }
            // With the cover hidden the unread badge has nowhere to sit, so it moves inline.
            if !showCover, showUnread, let unread = unreadCount(for: book), unread > 0 {
                shelfInfoRow(icon: "circle.fill", text: "\(unread) 章未读")
            }
        }
    }

    /// "3小时前" style, like the reference shelf.
    static func relativeTime(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    /// 阅读进度: a thin bar (chapters read of the total) and, where there's room, the percentage.
    private func progressBar(_ progress: Double, text: String?) -> some View {
        HStack(spacing: 6) {
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(.accentColor)
            if let text {
                Text(text)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("阅读进度 " + (text ?? "\(Int(progress * 100))%"))
    }

    private func shelfInfoRow(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.caption2).foregroundStyle(.secondary)
            Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    /// `nil` (no badge shown at all) until the TOC has been fetched at least once since this field
    /// was added -- see `ShelfBook.totalChapterCount`'s doc comment. Never negative: a stored index
    /// that's since drifted past the (possibly stale) total just floors at zero rather than showing
    /// a nonsensical negative unread count.
    private func unreadCount(for book: ShelfBook) -> Int? {
        guard let total = book.totalChapterCount else { return nil }
        let readCount = (book.lastReadChapterIndex ?? -1) + 1
        return max(0, total - readCount)
    }

    private func toggleSelection(_ book: ShelfBook) {
        if selectedBookUrls.contains(book.bookUrl) {
            selectedBookUrls.remove(book.bookUrl)
        } else {
            selectedBookUrls.insert(book.bookUrl)
        }
    }

    /// Scoped to the selected group tab in tab mode -- "全选" while looking at one group selecting
    /// books hidden in other tabs would make a following batch delete/move hit books the user
    /// can't see.
    private func toggleSelectAll() {
        let visible = visibleBooks
        if selectedBookUrls.count == visible.count {
            selectedBookUrls.removeAll()
        } else {
            selectedBookUrls = Set(visible.map(\.bookUrl))
        }
    }

    /// Batch enable/disable auto-update -- the per-row "…" menu already had this via
    /// `toggleCanUpdate`, but selecting multiple books had no equivalent, even though 换源/移动分组/
    /// 导出/删除 all did.
    private func batchSetCanUpdate(_ canUpdate: Bool) async {
        let targets = selectedBookUrls
        for bookUrl in targets {
            try? await env.shelfStore.setCanUpdate(bookUrl: bookUrl, canUpdate: canUpdate)
        }
        exitSelection()
        await reload()
    }

    /// Batch 清除缓存 -- `BookDetailView`'s single-book "清除缓存" action already exists
    /// (`env.chapterCacheStore.removeBook`); this is the same call applied to every selected book.
    private func batchClearCache() async {
        let targets = selectedBookUrls
        for bookUrl in targets {
            try? await env.chapterCacheStore.removeBook(bookUrl: bookUrl)
        }
        exitSelection()
    }

    private func reload() async {
        let all = (try? await env.shelfStore.all()) ?? []
        books = sorted(all)
        let sources = (try? await env.bookSourceStore.all()) ?? []
        sourceNames = Dictionary(sources.map { ($0.bookSourceUrl, $0.bookSourceName) }, uniquingKeysWith: { first, _ in first })
        registeredGroupNames = (try? await env.shelfGroupStore.all()) ?? []
        defaultCoverPool = await env.coverGalleryGroupStore.defaultPool()
    }

    /// Pinned books always come first (most-recently-pinned on top), whatever the sort option --
    /// `groupedSections` buckets from this already-sorted list in order, so pinned books also lead
    /// within each group section, not just in the flat list.
    private func sorted(_ list: [ShelfBook]) -> [ShelfBook] {
        sortOption.sorted(list)
    }

    /// 手动排序 drag: the visible books take their new order (other groups' books keep their
    /// places), saved as each book's `order`.
    private func move(_ visible: [ShelfBook], from source: IndexSet, to destination: Int) {
        let newOrder = ShelfSort.reorder(
            all: books.map(\.bookUrl), visible: visible.map(\.bookUrl), from: source, to: destination
        )
        var byUrl = Dictionary(books.map { ($0.bookUrl, $0) }, uniquingKeysWith: { first, _ in first })
        for (index, url) in newOrder.enumerated() { byUrl[url]?.order = index }
        books = newOrder.compactMap { byUrl[$0] }
        Task { try? await env.shelfStore.setManualOrder(newOrder) }
    }

    private func runPendingAction() {
        guard let pending = pendingAction else { return }
        let (action, book) = pending
        pendingAction = nil
        switch action {
        case .detail: detailTarget = book
        case .pin: Task { await togglePinned(book) }
        case .listen: listenTarget = book
        case .update: Task { await updateOne(book) }
        case .markRead: Task { await markRead(book) }
        case .rename:
            renameName = book.customName ?? book.name
            renameAuthor = book.customAuthor ?? book.author ?? ""
            renameTarget = book
        case .cover: coverTarget = book
        case .group: groupPickerTarget = book
        case .cache: cacheTarget = book
        case .export: exportOne(book)
        case .shareList: shareList(book)
        case .delete: deleteTarget = book
        case .changeSource: changeSourceTarget = book
        case .autoUpdate: Task { await toggleCanUpdate(book) }
        }
    }

    /// 更新: re-fetch just this book's table of contents.
    private func updateOne(_ book: ShelfBook) async {
        let sources = (try? await env.bookSourceStore.all()) ?? []
        guard let source = sources.first(where: { $0.bookSourceUrl == book.bookSourceUrl }) else {
            actionMessage = "找不到这本书对应的书源，可能已被删除"
            return
        }
        updatingBookUrls.insert(book.bookUrl)
        defer { updatingBookUrls.remove(book.bookUrl) }
        guard let chapters = try? await TocService.fetchChapterList(source: source, tocURL: book.tocUrl, httpClient: env.httpClient),
              !chapters.isEmpty else {
            actionMessage = "《\(book.name)》更新失败，书源可能暂时打不开"
            return
        }
        let added = chapters.count - (book.totalChapterCount ?? chapters.count)
        try? await env.shelfStore.updateTotalChapterCount(bookUrl: book.bookUrl, count: chapters.count, lastChapterTitle: chapters.last?.title)
        await reload()
        actionMessage = added > 0 ? "《\(book.name)》更新了 \(added) 章" : "《\(book.name)》没有新章节"
    }

    /// 标记已读: moves the reading position to the last chapter, clearing the unread count.
    private func markRead(_ book: ShelfBook) async {
        var total = book.totalChapterCount
        var lastTitle = book.lastChapterTitle
        if total == nil {
            let sources = (try? await env.bookSourceStore.all()) ?? []
            if let source = sources.first(where: { $0.bookSourceUrl == book.bookSourceUrl }),
               let chapters = try? await TocService.fetchChapterList(source: source, tocURL: book.tocUrl, httpClient: env.httpClient),
               !chapters.isEmpty {
                total = chapters.count
                lastTitle = chapters.last?.title
                try? await env.shelfStore.updateTotalChapterCount(bookUrl: book.bookUrl, count: chapters.count, lastChapterTitle: lastTitle)
            }
        }
        guard let total, total > 0 else {
            actionMessage = "还不知道这本书有多少章，打开读一次或先更新一下"
            return
        }
        try? await env.shelfStore.updateProgress(bookUrl: book.bookUrl, chapterIndex: total - 1, chapterTitle: lastTitle, characterOffset: 0)
        if let id = book.localBookId {
            try? await env.localBookStore.updateProgress(id: id, chapterIndex: total - 1, characterOffset: 0)
        }
        await reload()
    }

    /// 导出: the cached chapters as one TXT file, through the share sheet.
    private func exportOne(_ book: ShelfBook) {
        isBatchExporting = true
        Task {
            defer { isBatchExporting = false }
            guard let url = await exportedFileURL(for: book) else {
                actionMessage = "这本书还没有缓存的章节，先「缓存」再导出"
                return
            }
            batchExportItems = [url]
            isShowingBatchExportSheet = true
        }
    }

    /// 分享书单: this book as a one-entry book list (the same JSON 书单导入 reads), plus a line of
    /// text for apps that only take text.
    private func shareList(_ book: ShelfBook) {
        let entry = ShelfListEntry(name: book.name, author: book.author, intro: book.intro)
        let json = ShelfListFormat.encode([entry])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("书单-\(TxtExporter.sanitizedFileName(book.name)).json")
        var items: [Any] = ["《\(book.name)》" + (book.author.map { " \($0)" } ?? "")]
        if (try? json.write(to: url, atomically: true, encoding: .utf8)) != nil {
            items.append(url)
        }
        batchExportItems = items
        isShowingBatchExportSheet = true
    }

    private func togglePinned(_ book: ShelfBook) async {
        try? await env.shelfStore.setPinned(bookUrl: book.bookUrl, pinned: book.pinnedAt == nil)
        await reload()
    }

    /// Sets one book's complete group membership directly -- confirming the multi-select picker
    /// applies its whole checked set at once, not one group at a time. Also registers every newly
    /// picked name in `shelfGroupStore` (a no-op if already registered) so each stays pickable even
    /// if this book later leaves that group.
    private func setGroups(of book: ShelfBook, to newGroups: [String]) async {
        try? await env.shelfStore.setGroups(bookUrl: book.bookUrl, to: newGroups)
        for group in newGroups {
            try? await env.shelfGroupStore.add(group)
        }
        await reload()
    }

    /// Matches every shelf book against the user's enabled tag-group rules and saves the results in
    /// one batch. Manual/on-demand rather than automatic-on-reload -- running regexes over every
    /// shelf book on every launch would be wasted work for a shelf that rarely changes. Adds the
    /// matched group to each book's existing groups (a union, not a replace) -- a book manually
    /// filed under "在读" keeps that after the sweep also matches it into "玄幻".
    private func autoGroup() async {
        isAutoGrouping = true
        defer { isAutoGrouping = false }
        let rules = (try? await env.tagGroupRuleStore.enabled()) ?? []
        guard !rules.isEmpty else { return }
        var additions: [String: String] = [:]
        for book in books {
            if let matched = TagGroupRuleApplier.matchGroup(rules, name: book.name, author: book.author, intro: book.intro) {
                additions[book.bookUrl] = matched
            }
        }
        try? await env.shelfStore.addGroupToBooks(additions)
        await reload()
    }

    /// Flips `ShelfBook.canUpdate` for one book -- see that field's own doc comment for the
    /// `nil`-means-`true` convention this reads through.
    private func toggleCanUpdate(_ book: ShelfBook) async {
        try? await env.shelfStore.setCanUpdate(bookUrl: book.bookUrl, canUpdate: !(book.canUpdate ?? true))
        await reload()
    }

    /// Re-fetches shelf books' TOCs (`ShelfUpdateChecker`: skips 停止更新 books and books whose
    /// source is gone, at most 8 at a time) and writes back each one's chapter count and latest
    /// chapter as it comes in, so rows update while the sweep is still running.
    private func checkForUpdates(report: UpdateCheckReport = .alert) async {
        guard !isCheckingUpdates else { return }
        isCheckingUpdates = true
        defer {
            isCheckingUpdates = false
            updatingBookUrls.removeAll()
            updateCheckProgress = nil
        }
        let sources = (try? await env.bookSourceStore.all()) ?? []
        let targets = ShelfUpdateChecker.checkable(books, sources: sources)
        guard !targets.isEmpty else {
            if report == .alert { updateCheckSummary = "书架是空的，或者所有书都已停止自动更新" }
            return
        }
        updatingBookUrls = Set(targets.map(\.book.bookUrl))
        updateCheckProgress = (done: 0, total: targets.count)
        var checked = 0
        var updatedBooks = 0
        var newChapters = 0
        var failed = 0
        for await outcome in ShelfUpdateChecker.check(books, sources: sources, httpClient: env.httpClient) {
            checked += 1
            updatingBookUrls.remove(outcome.bookUrl)
            updateCheckProgress = (done: checked, total: targets.count)
            guard let count = outcome.chapterCount else {
                failed += 1
                continue
            }
            if outcome.newChapters > 0 {
                updatedBooks += 1
                newChapters += outcome.newChapters
            }
            try? await env.shelfStore.updateTotalChapterCount(
                bookUrl: outcome.bookUrl, count: count, lastChapterTitle: outcome.lastChapterTitle
            )
            if let index = books.firstIndex(where: { $0.bookUrl == outcome.bookUrl }) {
                books[index].totalChapterCount = count
                if let title = outcome.lastChapterTitle { books[index].lastChapterTitle = title }
            }
        }
        await reload()
        let summary = ShelfAutoUpdatePolicy.summary(checked: checked, updatedBooks: updatedBooks, newChapters: newChapters, failed: failed)
        switch report {
        case .alert:
            updateCheckSummary = summary
        case .note:
            showUpdateNote(summary)
        case .noteIfUpdated:
            if updatedBooks > 0 { showUpdateNote(summary) }
        }
    }

    private func showUpdateNote(_ text: String) {
        updateNote = text
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if updateNote == text { updateNote = nil }
        }
    }

    private func delete(_ toDelete: [ShelfBook]) {
        Task {
            await removeFromShelf(toDelete)
            await reload()
        }
    }

    /// Removes shelf entries; a 本地 entry takes its local book with it (otherwise the next sync
    /// would just put it back).
    private func removeFromShelf(_ toDelete: [ShelfBook]) async {
        for book in toDelete {
            try? await env.shelfStore.remove(bookUrl: book.bookUrl)
            if let id = book.localBookId {
                try? await env.localBookStore.remove(id: id)
                try? await env.bookmarkStore.removeAll(bookIdentifier: id)
            }
        }
    }

    /// Applies the same group set to every selected book in a single batch write -- replaces each
    /// selected book's whole `groups`, matching the multi-select picker's "confirmed selection is
    /// the new complete membership" semantics used by the single-row picker too.
    private func batchSetGroups(to newGroups: [String]) async {
        var updates: [String: [String]] = [:]
        for bookUrl in selectedBookUrls {
            updates[bookUrl] = newGroups
        }
        try? await env.shelfStore.setGroups(updates)
        for group in newGroups {
            try? await env.shelfGroupStore.add(group)
        }
        exitSelection()
        await reload()
    }

    private func batchDelete() {
        let toDelete = books.filter { selectedBookUrls.contains($0.bookUrl) }
        Task {
            await removeFromShelf(toDelete)
            exitSelection()
            await reload()
        }
    }

    /// Exports every selected book that has at least one cached chapter, skipping the rest (a book
    /// with zero downloaded chapters has nothing to export) -- unlike `BookDetailView`'s single-book
    /// export, this doesn't require the *whole* book to be cached first, since gating an entire
    /// batch action on every selected book being 100% downloaded would make it rarely usable.
    private func batchExport() {
        let toExport = books.filter { selectedBookUrls.contains($0.bookUrl) }
        isBatchExporting = true
        Task {
            var items: [Any] = []
            for book in toExport {
                if let url = await exportedFileURL(for: book) {
                    items.append(url)
                }
            }
            isBatchExporting = false
            guard !items.isEmpty else { return }
            batchExportItems = items
            isShowingBatchExportSheet = true
        }
    }

    private func exportedFileURL(for book: ShelfBook) async -> URL? {
        if let id = book.localBookId {
            guard let local = (try? await env.localBookStore.all())?.first(where: { $0.id == id }) else { return nil }
            let combined = TxtExporter.combine(bookTitle: local.title, chapters: local.chapters.map { (title: $0.title, text: $0.text) })
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(TxtExporter.sanitizedFileName(local.title)).txt")
            guard (try? combined.write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
            return url
        }
        let sources = (try? await env.bookSourceStore.all()) ?? []
        guard let source = sources.first(where: { $0.bookSourceUrl == book.bookSourceUrl }) else { return nil }
        guard let chapters = try? await TocService.fetchChapterList(source: source, tocURL: book.tocUrl, httpClient: env.httpClient),
              !chapters.isEmpty else { return nil }

        var chapterTexts: [(title: String, text: String)] = []
        for chapter in chapters {
            guard let content = try? await env.chapterCacheStore.chapter(bookUrl: book.bookUrl, index: chapter.index) else { continue }
            chapterTexts.append((title: chapter.title, text: content.text))
        }
        guard !chapterTexts.isEmpty else { return nil }

        let combined = TxtExporter.combine(bookTitle: book.name, chapters: chapterTexts)
        let fileName = TxtExporter.sanitizedFileName(book.name)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(fileName).txt")
        guard (try? combined.write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        return url
    }

    private func exitSelection() {
        selectedBookUrls.removeAll()
        isSelecting = false
    }

    /// Swaps a shelf entry to a different source for the same book. The chapter *index* carries
    /// over as a best-effort approximation (chapter numbering is usually close enough across
    /// sources for the same book), but the character offset resets to 0 -- the old offset was
    /// measured against the old source's own text extraction, which won't line up with the new
    /// source's formatting/pagination of the same content.
    private func switchSource(of oldBook: ShelfBook, to newSource: BookSource, match: SearchResult) async {
        let bookInfo = try? await BookInfoService.fetchBookInfo(source: newSource, bookURL: match.bookUrl, httpClient: env.httpClient)
        let newBook = ShelfBook(
            bookSourceUrl: newSource.bookSourceUrl,
            bookUrl: match.bookUrl,
            name: bookInfo?.name ?? match.name,
            author: bookInfo?.author ?? match.author,
            coverUrl: bookInfo?.coverUrl ?? match.coverUrl,
            intro: bookInfo?.intro ?? match.intro,
            tocUrl: bookInfo?.tocUrl ?? match.bookUrl,
            lastChapterTitle: bookInfo?.lastChapter ?? match.lastChapter,
            addedAt: oldBook.addedAt,
            // Real bug: this used to drop groups/canUpdate/custom overrides/pin on every shelf-side
            // 换源 (row menu, swipe, batch) -- `BookDetailView`/`ReaderView`'s own switchSource
            // already carried these over; now all three paths agree.
            groups: oldBook.groups,
            lastReadChapterIndex: oldBook.lastReadChapterIndex,
            lastReadChapterTitle: oldBook.lastReadChapterTitle,
            lastReadCharacterOffset: 0,
            lastReadAt: oldBook.lastReadAt,
            canUpdate: oldBook.canUpdate,
            customName: oldBook.customName, customAuthor: oldBook.customAuthor, customIntro: oldBook.customIntro,
            pinnedAt: oldBook.pinnedAt, latestChapterAt: oldBook.latestChapterAt, order: oldBook.order
        )
        try? await env.shelfStore.remove(bookUrl: oldBook.bookUrl)
        try? await env.shelfStore.addOrUpdate(newBook)
        await reload()
    }

    /// Loads the enabled-source list for the target picker and shows it -- the user picks exactly
    /// one source, matching Legado's real batch change-source flow (see `batchChangeSource(to:)`'s
    /// doc comment for why this replaced the old "search everything, take whatever matches" behavior).
    private func presentBatchSourcePicker() async {
        batchSourcePickerOptions = (try? await env.bookSourceStore.enabled()) ?? []
        isShowingBatchSourcePicker = true
    }

    /// Batch 换源 -- the per-row/swipe 换源 already existed, but selecting multiple books had no
    /// equivalent, even though 移动分组/导出/删除 all did.
    ///
    /// Real bug found comparing against Legado: this used to search *every* enabled source
    /// independently per book and take whichever matched first, so two books in one batch could
    /// legitimately land on two different new sources. Legado's own batch change-source has the user
    /// pick exactly one target source up front (`presentBatchSourcePicker`), then migrates every
    /// selected book onto that same source -- mirrored here. Still only acts on an unambiguous exact
    /// name+author match on `target` and leaves anything less certain alone; the user can still fix
    /// those one at a time afterward.
    private func batchChangeSource(to target: BookSource) async {
        // 本地 books have no source to change.
        let targets = books.filter { selectedBookUrls.contains($0.bookUrl) && !$0.isLocal }
        guard !targets.isEmpty else { return }
        isBatchChangingSource = true
        var succeeded = 0
        var failed = 0
        for book in targets {
            if let match = await findExactMatchResult(for: book, on: target) {
                await switchSource(of: book, to: target, match: match)
                succeeded += 1
            } else {
                failed += 1
            }
        }
        isBatchChangingSource = false
        isSelecting = false
        selectedBookUrls.removeAll()
        batchChangeSourceSummary = failed == 0
            ? "已为 \(succeeded) 本书换源到「\(target.bookSourceName)」"
            : "已为 \(succeeded) 本书换源到「\(target.bookSourceName)」，\(failed) 本在这个源里没有找到精确匹配（可以在书架里单本手动换源）"
    }

    private func findExactMatchResult(for book: ShelfBook, on target: BookSource) async -> SearchResult? {
        let stream = MultiSourceSearchService.search(sources: [target], keyword: book.name, httpClient: env.httpClient)
        var allResults: [SearchResult] = []
        for await outcome in stream {
            allResults.append(contentsOf: outcome.results)
        }
        return allResults.first { $0.name == book.name && $0.author == book.author }
    }
}

/// Resolves a shelf entry's originating book source and fetches its chapter list directly, then
/// hands off straight to `ReaderView` -- deliberately does *not* route through `TocView`'s own List
/// UI (unlike the "查看目录"/"立即阅读" entry points elsewhere, which legitimately want to show a
/// browsable list). Real-device feedback was that tapping a shelf book felt like it went "through"
/// the table of contents before landing in the reader; fetching chapters here and rendering
/// `ReaderView` the moment they're ready means that list is never constructed at all for this path,
/// not just hidden behind a loading overlay.
struct ShelfBookResumeView: View {
    let book: ShelfBook
    /// 听书 from the shelf: open the reader and start reading aloud right away.
    var startsReadAloud: Bool = false

    @EnvironmentObject private var env: AppEnvironment
    @State private var source: BookSource?
    @State private var chapters: [BookChapter] = []
    @State private var errorMessage: String?
    /// A 本地 shelf entry's book (opened in the local reader instead).
    @State private var localBook: LocalBook?

    var body: some View {
        Group {
            if let localBook {
                LocalReaderView(book: localBook)
            } else if let source, !chapters.isEmpty {
                BookOpenerView(
                    source: source, bookUrl: book.bookUrl, tocUrl: book.tocUrl, chapters: chapters,
                    currentIndex: resumeIndex, bookTitle: book.name, bookAuthor: book.author,
                    resumeCharacterOffset: book.lastReadChapterIndex == resumeIndex ? book.lastReadCharacterOffset : 0,
                    startsReadAloud: startsReadAloud,
                    syncsCloudProgress: true
                )
            } else if let errorMessage {
                ContentUnavailableView("无法打开", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            } else {
                ProgressView("正在打开…")
            }
        }
        .task { await load() }
    }

    /// Falls back to the first chapter both when this book has never been read (`lastReadChapterIndex
    /// == nil`) and when a stored index no longer lines up with a freshly-fetched chapter list (the
    /// source's chapter count can shift between visits) -- either way, landing in the reader at
    /// chapter 1 is more useful than an error.
    private var resumeIndex: Int {
        book.lastReadChapterIndex.flatMap { chapters.indices.contains($0) ? $0 : nil } ?? 0
    }

    private func load() async {
        if let id = book.localBookId {
            if let found = (try? await env.localBookStore.all())?.first(where: { $0.id == id }) {
                localBook = found
            } else {
                errorMessage = "这本本地书已经被删除了"
            }
            return
        }
        let sources = (try? await env.bookSourceStore.all()) ?? []
        guard let match = sources.first(where: { $0.bookSourceUrl == book.bookSourceUrl }) else {
            errorMessage = "找不到这本书对应的书源，可能已被删除"
            return
        }
        source = match
        do {
            let fetched = try await TocService.fetchChapterList(source: match, tocURL: book.tocUrl, httpClient: env.httpClient)
            if fetched.isEmpty {
                errorMessage = "没有找到章节"
            } else {
                chapters = fetched
                try? await env.shelfStore.updateTotalChapterCount(bookUrl: book.bookUrl, count: fetched.count)
            }
        } catch {
            errorMessage = "\(error)"
        }
    }
}

/// Same source-resolution as `ShelfBookResumeView`, but hands off to `BookDetailView` instead of
/// jumping straight into reading -- reachable via a shelf row's long-press menu ("详情"), matching
/// Legado's own shelf context menu.
struct ShelfBookDetailView: View {
    let book: ShelfBook

    @EnvironmentObject private var env: AppEnvironment
    @State private var source: BookSource?
    @State private var errorMessage: String?

    var body: some View {
        if book.isLocal {
            LocalShelfBookInfoView(book: book)
        } else {
            onlineBody
        }
    }

    @ViewBuilder
    private var onlineBody: some View {
        Group {
            if let source {
                BookDetailView(source: source, shelfBook: book)
            } else if let errorMessage {
                ContentUnavailableView("无法打开", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            } else {
                ProgressView()
            }
        }
        .task { await load() }
    }

    private func load() async {
        let sources = (try? await env.bookSourceStore.all()) ?? []
        if let match = sources.first(where: { $0.bookSourceUrl == book.bookSourceUrl }) {
            source = match
        } else {
            errorMessage = "找不到这本书对应的书源，可能已被删除"
        }
    }
}

/// 详情 for a 本地 shelf entry: what's known about the file, and a way in.
struct LocalShelfBookInfoView: View {
    let book: ShelfBook

    var body: some View {
        List {
            Section {
                LabeledContent("书名", value: book.customName ?? book.name)
                if let author = book.customAuthor ?? book.author, !author.isEmpty {
                    LabeledContent("作者", value: author)
                }
                LabeledContent("来源", value: "本地导入")
                if let count = book.totalChapterCount {
                    LabeledContent("章节", value: "\(count) 章")
                }
                if let last = book.lastReadChapterTitle {
                    LabeledContent("上次读到", value: last)
                }
                LabeledContent("加入时间", value: book.addedAt.formatted(date: .abbreviated, time: .omitted))
            }
            Section {
                NavigationLink {
                    ShelfBookResumeView(book: book)
                } label: {
                    Label(book.lastReadChapterIndex == nil ? "开始阅读" : "继续阅读", systemImage: "book")
                }
            }
        }
        .navigationTitle(book.customName ?? book.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
