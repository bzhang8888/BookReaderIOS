import SwiftUI
import UniformTypeIdentifiers
import BookSourceModel
import Persistence
import NetworkClient
import WebBookOrchestrator

/// Full backup/restore of selected data categories to/from a WebDAV server. Deliberately not a
/// continuous background sync -- explicit "备份"/"恢复" buttons the user triggers, which is easier
/// to reason about and test than trying to get automatic conflict resolution right in a first
/// version. Which categories get included is user-selectable (see `BackupCategory`) rather than
/// always being "everything" -- some data is large (local books' full text) and some just isn't
/// everyone's concern to sync (RSS subscriptions, AI provider list).
///
/// Restoring downloads everything for the selected categories first, computes what it would
/// change (`RestorePreviewCalculator`, per-category new/update/skip counts against what's already
/// on this device) and shows that as a confirmation sheet -- nothing is written until the user
/// taps "确认恢复". Previously "从云端恢复" applied every category immediately with no way to see
/// what was about to be overwritten.
struct BackupSettingsView: View {
    @EnvironmentObject private var env: AppEnvironment
    @AppStorage("webdav.baseURL") private var baseURL: String = ""
    @AppStorage("webdav.username") private var username: String = ""
    @AppStorage(BackupCategory.enabledKey) private var enabledCategoriesRaw: String = BackupCategory.defaultEnabledRaw
    @State private var password: String = KeychainStore.get("webdav.password") ?? ""
    @State private var statusMessage: String?
    @State private var isWorking = false
    @State private var pendingRestore: RestorePlan?
    // Real usage feedback (from a Legado-comparison pass): this screen only ever backed up to
    // WebDAV -- someone with no WebDAV account/server had no backup option at all. A single combined
    // JSON file (not a `.zip` the way Legado's local backup is -- there's no binary/asset data here,
    // every category is already plain JSON) reuses `ShareSheet`/`.fileImporter`, both already used
    // elsewhere in this app, and feeds into the exact same `RestorePreviewCalculator`/confirmation-
    // sheet flow the WebDAV path already has -- only *where the bytes come from* differs.
    @State private var isShowingLocalExportSheet = false
    @State private var localExportURL: URL?
    @State private var isShowingLocalImporter = false
    /// The one file picker either restores a 拾光 backup (.json) or imports an Android 「阅读」 one (.zip).
    @State private var isPickingLegadoBackup = false
    /// Someone who changed their backup choices before 阅读时长记录 existed has a saved list without
    /// it; it's switched on for them once, like it is for everyone else.
    @AppStorage("backup.readingTimeOffered") private var readingTimeOffered = false
    @AppStorage("backup.offeredCategories") private var offeredCategoriesRaw = ""
    @AppStorage(ReadingProgressSync.enabledKey) private var syncBookProgress = true
    @AppStorage(AutoBackup.enabledKey) private var autoBackupEnabled = true
    @AppStorage(AutoBackup.intervalKey) private var autoBackupInterval = 1
    @AppStorage(AutoBackup.keepKey) private var autoBackupKeep = 7
    @AppStorage(AutoBackup.deviceNameKey) private var deviceName = AutoBackup.defaultDeviceName
    @AppStorage(AutoBackup.folderKey) private var historyFolder = "backups"
    @AppStorage(AutoBackup.lastKey) private var lastAutoBackup: Double = 0

    private var enabledCategories: Set<BackupCategory> {
        Set(enabledCategoriesRaw.split(separator: ",").compactMap { BackupCategory(rawValue: String($0)) })
    }

    var body: some View {
        Form {
            Section("WebDAV 服务器") {
                TextField("服务器地址", text: $baseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("用户名", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("密码", text: $password)
                    .onChange(of: password) { _, newValue in
                        KeychainStore.set(newValue, forKey: "webdav.password")
                    }
            }

            Section {
                Toggle("同步阅读进度", isOn: $syncBookProgress)
                Button("立即同步书架上的阅读进度") { Task { await pullAllProgress() } }
                    .disabled(isWorking || baseURL.isEmpty || !syncBookProgress)
            } header: {
                Text("阅读进度")
            } footer: {
                Text("和 Legado 一样存在这个文件夹的 bookProgress 里：从书架继续阅读时，如果别的设备读得更靠后会自动跳过去；离开阅读页或切到后台时上传当前进度。安卓「阅读」指向同一个文件夹就能互通。")
            }

            Section {
                Toggle("自动备份", isOn: $autoBackupEnabled)
                Picker("间隔", selection: $autoBackupInterval) {
                    Text("每天").tag(1)
                    Text("每 3 天").tag(3)
                    Text("每周").tag(7)
                }
                Stepper("保留最近 \(autoBackupKeep) 份", value: $autoBackupKeep, in: 1...30)
                LabeledContent("设备名称") {
                    TextField("设备名称", text: $deviceName)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("WebDAV 子文件夹") {
                    TextField("backups", text: $historyFolder)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Button("立即备份一份") { Task { await makeHistoryBackup() } }
                    .disabled(isWorking || enabledCategories.isEmpty)
                NavigationLink("从历史备份恢复") {
                    BackupHistoryView { data in Task { await previewBackup(data) } }
                }
            } header: {
                Text("自动备份与历史")
            } footer: {
                Text(lastAutoBackupText + "每份是一个完整的备份文件（和「导出到文件」相同，按上面勾选的内容），存在本机；设置了 WebDAV 时也传到它的子文件夹里。文件名带设备名称，几台设备共用一个文件夹时只清理本机的旧备份。")
            }

            Section("备份内容") {
                ForEach(BackupCategory.allCases) { category in
                    Toggle(category.displayName, isOn: Binding(
                        get: { enabledCategories.contains(category) },
                        set: { setCategory(category, enabled: $0) }
                    ))
                }
            }

            Section {
                Button("立即备份") { Task { await backup() } }
                    .disabled(isWorking || baseURL.isEmpty || enabledCategories.isEmpty)
                Button("从云端恢复") { Task { await downloadAndPreviewRestore() } }
                    .disabled(isWorking || baseURL.isEmpty || enabledCategories.isEmpty)
            } footer: {
                Text("恢复前会先显示每一类将新增/更新/跳过多少项，确认后才会真正写入。")
            }

            Section {
                Button("导出到文件") { Task { await exportToLocalFile() } }
                    .disabled(isWorking || enabledCategories.isEmpty)
                Button("从文件恢复") {
                    isPickingLegadoBackup = false
                    isShowingLocalImporter = true
                }
                    .disabled(isWorking || enabledCategories.isEmpty)
            } header: {
                Text("本地文件备份")
            } footer: {
                Text("不需要 WebDAV 账号：导出成一个 JSON 文件，可以存到\u{201C}文件\u{201D} App、发送给自己，或者用其他方式转移到新设备上再导入。同样先预览再确认写入。")
            }

            Section {
                Button("选择备份 ZIP 文件") {
                    isPickingLegadoBackup = true
                    isShowingLocalImporter = true
                }
                .disabled(isWorking)
                NavigationLink("从 WebDAV 选择备份包") {
                    LegadoWebDAVBackupList { data in Task { await importLegadoBackup(data) } }
                }
                .disabled(isWorking || baseURL.isEmpty)
            } header: {
                Text("从安卓「阅读」迁移")
            } footer: {
                Text("导入安卓「阅读」（Legado）备份出来的 backup*.zip：书架（带阅读进度和分组）、书签、书源、净化规则、订阅源、TXT 分章规则、词典规则、朗读引擎和阅读时长。同样先预览再确认写入；安卓上的本地书文件不在备份里，需要另外导入。")
            }

            if isWorking {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }

            if let statusMessage {
                Section {
                    Text(statusMessage).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("备份与同步")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $pendingRestore) { plan in
            NavigationStack {
                RestorePreviewSheet(
                    plan: plan,
                    onConfirm: {
                        pendingRestore = nil
                        Task { await applyRestore(plan) }
                    },
                    onCancel: { pendingRestore = nil }
                )
            }
        }
        .sheet(isPresented: $isShowingLocalExportSheet) {
            if let localExportURL {
                ShareSheet(items: [localExportURL])
            }
        }
        .fileImporter(isPresented: $isShowingLocalImporter, allowedContentTypes: isPickingLegadoBackup ? [.zip] : [.json]) { result in
            if isPickingLegadoBackup {
                Task { await importLegadoBackupFile(result) }
            } else {
                Task { await importFromLocalFile(result) }
            }
        }
        .onAppear { offerLaterCategories() }
    }

    /// Categories added after someone may already have saved their choices start out switched on
    /// for them too -- once each, so turning one off afterwards sticks.
    private func offerLaterCategories() {
        var offered = Set(offeredCategoriesRaw.split(separator: ",").map(String.init))
        if readingTimeOffered { offered.insert(BackupCategory.readingTime.rawValue) }
        for category in [BackupCategory.readingTime, .annotations] where !offered.contains(category.rawValue) {
            setCategory(category, enabled: true)
            offered.insert(category.rawValue)
        }
        readingTimeOffered = true
        offeredCategoriesRaw = offered.sorted().joined(separator: ",")
    }

    private var lastAutoBackupText: String {
        guard lastAutoBackup > 0 else { return "还没有备份过。" }
        return "上次备份：" + Date(timeIntervalSince1970: lastAutoBackup).formatted(date: .abbreviated, time: .shortened) + "。"
    }

    private func importLegadoBackupFile(_ result: Result<URL, Error>) async {
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            await importLegadoBackup(data)
        } catch {
            statusMessage = "读取备份包失败: " + FriendlyError.message(for: error)
        }
    }

    /// An Android 「阅读」 backup → the same preview-then-confirm restore as a 拾光 backup.
    private func importLegadoBackup(_ data: Data) async {
        isWorking = true
        statusMessage = nil
        let contents: LegadoBackupContents
        do {
            contents = try await Task.detached(priority: .userInitiated) { try LegadoBackupImporter.read(data) }.value
        } catch LegadoBackupImporter.ImportError.notALegadoBackup {
            statusMessage = "这不是安卓「阅读」的备份包（里面没有 bookshelf.json、bookSource.json 等文件）"
            isWorking = false
            return
        } catch {
            statusMessage = "读取备份包失败: " + FriendlyError.message(for: error)
            isWorking = false
            return
        }
        guard !contents.isEmpty else {
            statusMessage = "备份包里没有可以导入的内容"
            isWorking = false
            return
        }
        var bundle = LocalBackupBundle()
        func list<T>(_ items: [T]) -> [T]? { items.isEmpty ? nil : items }
        bundle.bookSources = list(contents.bookSources)
        bundle.shelf = list(contents.shelf)
        bundle.shelfGroups = list(contents.shelfGroups)
        bundle.bookmarks = list(contents.bookmarks)
        bundle.replaceRules = list(contents.replaceRules)
        bundle.rssSources = list(contents.rssSources)
        bundle.txtSplitRules = list(contents.txtSplitRules)
        bundle.dictRules = list(contents.dictRules)
        bundle.httpTTSEngines = list(contents.httpTTSEngines)
        bundle.readingTime = list(contents.readingTime)
        isWorking = false
        do {
            await previewBackup(try bundle.encoded())
        } catch {
            statusMessage = "读取备份包失败: " + FriendlyError.message(for: error)
            return
        }
        var notes: [String] = []
        if contents.skippedLocalBooks > 0 { notes.append("\(contents.skippedLocalBooks) 本本地书的文件不在备份里，没有导入") }
        if contents.skippedBookmarks > 0 { notes.append("\(contents.skippedBookmarks) 个书签对应的书不在书架上，没有导入") }
        if !notes.isEmpty { statusMessage = notes.joined(separator: "；") }
    }

    private func makeHistoryBackup() async {
        isWorking = true
        statusMessage = nil
        do {
            statusMessage = "已备份到" + (try await AutoBackup.backUpNow(env: env))
        } catch {
            statusMessage = "备份失败: " + FriendlyError.message(for: error)
        }
        isWorking = false
    }

    /// 同步阅读进度 for the whole shelf at once.
    private func pullAllProgress() async {
        isWorking = true
        statusMessage = nil
        do {
            let changed = try await ReadingProgressCloud.pullAll(shelfStore: env.shelfStore, httpClient: env.httpClient)
            statusMessage = changed > 0 ? "已从云端更新 \(changed) 本书的阅读进度" : "书架上的阅读进度都已是最新"
        } catch {
            statusMessage = "同步阅读进度失败: " + FriendlyError.message(for: error)
        }
        isWorking = false
    }

    private func setCategory(_ category: BackupCategory, enabled: Bool) {
        var set = enabledCategories
        if enabled { set.insert(category) } else { set.remove(category) }
        enabledCategoriesRaw = set.map(\.rawValue).joined(separator: ",")
    }

    private func makeClient() -> WebDAVClient {
        WebDAVClient(
            httpClient: env.httpClient,
            config: WebDAVConfig(baseURL: baseURL, username: username, password: password)
        )
    }

    private func jsonString<T: Encodable>(_ value: T, _ encoder: JSONEncoder) throws -> String {
        String(data: try encoder.encode(value), encoding: .utf8) ?? "[]"
    }

    private func backup() async {
        isWorking = true
        statusMessage = nil
        var summary: [String] = []
        do {
            let client = makeClient()
            try await client.makeDirectoryIfNeeded(path: "")
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let categories = enabledCategories

            if categories.contains(.bookSources) {
                let items = try await env.bookSourceStore.all()
                try await client.upload(path: BackupCategory.bookSources.fileName, content: try jsonString(items, encoder))
                summary.append("书源 \(items.count)")
            }
            if categories.contains(.shelf) {
                let items = try await env.shelfStore.all()
                try await client.upload(path: BackupCategory.shelf.fileName, content: try jsonString(items, encoder))
                summary.append("书架 \(items.count)")
            }
            if categories.contains(.replaceRules) {
                let items = try await env.replaceRuleStore.all()
                try await client.upload(path: BackupCategory.replaceRules.fileName, content: try jsonString(items, encoder))
                summary.append("净化规则 \(items.count)")
            }
            if categories.contains(.highlightRules) {
                let items = try await env.highlightRuleStore.all()
                try await client.upload(path: BackupCategory.highlightRules.fileName, content: try jsonString(items, encoder))
                summary.append("高亮规则 \(items.count)")
            }
            if categories.contains(.tagGroupRules) {
                let items = try await env.tagGroupRuleStore.all()
                try await client.upload(path: BackupCategory.tagGroupRules.fileName, content: try jsonString(items, encoder))
                summary.append("分组规则 \(items.count)")
            }
            if categories.contains(.txtSplitRules) {
                let items = try await env.txtSplitRuleStore.all()
                try await client.upload(path: BackupCategory.txtSplitRules.fileName, content: try jsonString(items, encoder))
                summary.append("TXT 分章规则 \(items.count)")
            }
            if categories.contains(.rssSources) {
                let items = try await env.rssSourceStore.all()
                try await client.upload(path: BackupCategory.rssSources.fileName, content: try jsonString(items, encoder))
                summary.append("RSS 订阅源 \(items.count)")
            }
            if categories.contains(.bookmarks) {
                let items = try await env.bookmarkStore.all()
                try await client.upload(path: BackupCategory.bookmarks.fileName, content: try jsonString(items, encoder))
                summary.append("书签 \(items.count)")
            }
            if categories.contains(.localBooks) {
                let items = try await env.localBookStore.all()
                try await client.upload(path: BackupCategory.localBooks.fileName, content: try jsonString(items, encoder))
                summary.append("本地书籍 \(items.count)")
            }
            if categories.contains(.aiProviders) {
                let items = try await env.aiProviderStore.all()
                try await client.upload(path: BackupCategory.aiProviders.fileName, content: try jsonString(items, encoder))
                summary.append("AI 服务商 \(items.count)")
            }
            if categories.contains(.dictRules) {
                let items = try await env.dictRuleStore.all()
                try await client.upload(path: BackupCategory.dictRules.fileName, content: try jsonString(items, encoder))
                summary.append("词典规则 \(items.count)")
            }
            if categories.contains(.webSearchEngines) {
                let items = try await env.webSearchEngineStore.all()
                try await client.upload(path: BackupCategory.webSearchEngines.fileName, content: try jsonString(items, encoder))
                summary.append("自定义搜索引擎 \(items.count)")
            }
            if categories.contains(.httpTTSEngines) {
                let items = try await env.httpTTSEngineStore.all()
                try await client.upload(path: BackupCategory.httpTTSEngines.fileName, content: try jsonString(items, encoder))
                summary.append("自定义朗读引擎 \(items.count)")
            }
            if categories.contains(.coverGallery) {
                let items = try await env.coverGalleryStore.all()
                try await client.upload(path: BackupCategory.coverGallery.fileName, content: try jsonString(items, encoder))
                summary.append("封面相册 \(items.count)")
            }
            if categories.contains(.coverGalleryGroups) {
                let backup = try await env.coverGalleryGroupStore.exportBackup()
                try await client.upload(path: BackupCategory.coverGalleryGroups.fileName, content: try jsonString(backup, encoder))
                summary.append("封面图集 \(backup.groups.count)")
            }
            if categories.contains(.shelfGroups) {
                let items = try await env.shelfGroupStore.all()
                try await client.upload(path: BackupCategory.shelfGroups.fileName, content: try jsonString(items, encoder))
                summary.append("书架分组 \(items.count)")
            }
            if categories.contains(.rssFavorites) {
                let items = try await env.rssFavoriteStore.all()
                try await client.upload(path: BackupCategory.rssFavorites.fileName, content: try jsonString(items, encoder))
                summary.append("RSS 收藏 \(items.count)")
            }
            if categories.contains(.readingTime) {
                let items = try await env.readingTimeStore.all()
                try await client.upload(path: BackupCategory.readingTime.fileName, content: try jsonString(items, encoder))
                summary.append("阅读时长 \(items.count) 条")
            }
            if categories.contains(.annotations) {
                let items = try await env.annotationStore.all()
                try await client.upload(path: BackupCategory.annotations.fileName, content: try jsonString(items, encoder))
                summary.append("划线 \(items.count) 条")
            }

            statusMessage = "备份完成：" + summary.joined(separator: "，")
        } catch {
            statusMessage = "备份失败: " + FriendlyError.message(for: error)
        }
        isWorking = false
    }

    /// Downloads and decodes every selected category (without writing anything yet), diffs each
    /// against what's already on this device, and hands the result to a confirmation sheet.
    private func downloadAndPreviewRestore() async {
        isWorking = true
        statusMessage = nil
        do {
            let client = makeClient()
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let categories = enabledCategories
            var plan = RestorePlan()
            var previews: [RestoreCategoryPreview] = []

            if categories.contains(.bookSources) {
                let items = try decoder.decode(
                    [BookSource].self, from: Data(try await client.download(path: BackupCategory.bookSources.fileName).utf8)
                )
                plan.bookSources = items
                let localIds = Set(try await env.bookSourceStore.all().map(\.bookSourceUrl))
                previews.append(RestoreCategoryPreview(
                    category: .bookSources, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.bookSourceUrl), localIds: localIds, style: .upsert)
                ))
            }
            if categories.contains(.shelf) {
                let items = try decoder.decode(
                    [ShelfBook].self, from: Data(try await client.download(path: BackupCategory.shelf.fileName).utf8)
                )
                plan.shelf = items
                let localIds = Set(try await env.shelfStore.all().map(\.bookUrl))
                previews.append(RestoreCategoryPreview(
                    category: .shelf, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.bookUrl), localIds: localIds, style: .upsert)
                ))
            }
            if categories.contains(.replaceRules) {
                let items = try decoder.decode(
                    [ReplaceRule].self, from: Data(try await client.download(path: BackupCategory.replaceRules.fileName).utf8)
                )
                plan.replaceRules = items
                let localIds = Set(try await env.replaceRuleStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .replaceRules, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if categories.contains(.highlightRules) {
                let items = try decoder.decode(
                    [HighlightRule].self, from: Data(try await client.download(path: BackupCategory.highlightRules.fileName).utf8)
                )
                plan.highlightRules = items
                let localIds = Set(try await env.highlightRuleStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .highlightRules, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if categories.contains(.tagGroupRules) {
                let items = try decoder.decode(
                    [TagGroupRule].self, from: Data(try await client.download(path: BackupCategory.tagGroupRules.fileName).utf8)
                )
                plan.tagGroupRules = items
                let localIds = Set(try await env.tagGroupRuleStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .tagGroupRules, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if categories.contains(.txtSplitRules) {
                let items = try decoder.decode(
                    [TxtSplitRule].self, from: Data(try await client.download(path: BackupCategory.txtSplitRules.fileName).utf8)
                )
                plan.txtSplitRules = items
                let localIds = Set(try await env.txtSplitRuleStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .txtSplitRules, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if categories.contains(.rssSources) {
                let items = try decoder.decode(
                    [RssSource].self, from: Data(try await client.download(path: BackupCategory.rssSources.fileName).utf8)
                )
                plan.rssSources = items
                let localIds = Set(try await env.rssSourceStore.all().map(\.sourceUrl))
                previews.append(RestoreCategoryPreview(
                    category: .rssSources, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.sourceUrl), localIds: localIds, style: .upsert)
                ))
            }
            if categories.contains(.bookmarks) {
                let items = try decoder.decode(
                    [Bookmark].self, from: Data(try await client.download(path: BackupCategory.bookmarks.fileName).utf8)
                )
                plan.bookmarks = items
                let localIds = Set(try await env.bookmarkStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .bookmarks, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .appendDedup)
                ))
            }
            if categories.contains(.localBooks) {
                let items = try decoder.decode(
                    [LocalBook].self, from: Data(try await client.download(path: BackupCategory.localBooks.fileName).utf8)
                )
                plan.localBooks = items
                let localIds = Set(try await env.localBookStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .localBooks, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .appendDedup)
                ))
            }
            if categories.contains(.aiProviders) {
                let items = try decoder.decode(
                    [AIProvider].self, from: Data(try await client.download(path: BackupCategory.aiProviders.fileName).utf8)
                )
                plan.aiProviders = items
                let localIds = Set(try await env.aiProviderStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .aiProviders, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if categories.contains(.dictRules) {
                let items = try decoder.decode(
                    [DictRule].self, from: Data(try await client.download(path: BackupCategory.dictRules.fileName).utf8)
                )
                plan.dictRules = items
                let localIds = Set(try await env.dictRuleStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .dictRules, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if categories.contains(.webSearchEngines) {
                let items = try decoder.decode(
                    [WebSearchEngine].self, from: Data(try await client.download(path: BackupCategory.webSearchEngines.fileName).utf8)
                )
                plan.webSearchEngines = items
                let localIds = Set(try await env.webSearchEngineStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .webSearchEngines, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if categories.contains(.httpTTSEngines) {
                let items = try decoder.decode(
                    [HttpTTSEngine].self, from: Data(try await client.download(path: BackupCategory.httpTTSEngines.fileName).utf8)
                )
                plan.httpTTSEngines = items
                let localIds = Set(try await env.httpTTSEngineStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .httpTTSEngines, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if categories.contains(.coverGalleryGroups) {
                let backup = try decoder.decode(
                    CoverGalleryGroupStore.Backup.self,
                    from: Data(try await client.download(path: BackupCategory.coverGalleryGroups.fileName).utf8)
                )
                plan.coverGalleryGroups = backup
                let localIds = Set(try await env.coverGalleryGroupStore.groups().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .coverGalleryGroups, remoteCount: backup.groups.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: backup.groups.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if categories.contains(.coverGallery) {
                let items = try decoder.decode(
                    [SavedCover].self, from: Data(try await client.download(path: BackupCategory.coverGallery.fileName).utf8)
                )
                plan.coverGallery = items
                let localIds = Set(try await env.coverGalleryStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .coverGallery, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if categories.contains(.shelfGroups) {
                let items = try decoder.decode(
                    [String].self, from: Data(try await client.download(path: BackupCategory.shelfGroups.fileName).utf8)
                )
                plan.shelfGroups = items
                let localIds = Set(try await env.shelfGroupStore.all())
                previews.append(RestoreCategoryPreview(
                    category: .shelfGroups, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items, localIds: localIds, style: .appendDedup)
                ))
            }
            if categories.contains(.rssFavorites) {
                let items = try decoder.decode(
                    [RssFavoriteArticle].self, from: Data(try await client.download(path: BackupCategory.rssFavorites.fileName).utf8)
                )
                plan.rssFavorites = items
                let localIds = Set(try await env.rssFavoriteStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .rssFavorites, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .appendDedup)
                ))
            }
            // A backup made before 阅读时长记录 existed has no such file -- skipped, not a failure.
            if categories.contains(.readingTime),
               let text = try? await client.download(path: BackupCategory.readingTime.fileName),
               let items = try? decoder.decode([ReadingTimeEntry].self, from: Data(text.utf8)) {
                plan.readingTime = items
                let localIds = Set(try await env.readingTimeStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .readingTime, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }

            if categories.contains(.annotations),
               let text = try? await client.download(path: BackupCategory.annotations.fileName),
               let items = try? decoder.decode([TextAnnotation].self, from: Data(text.utf8)) {
                plan.annotations = items
                let localIds = Set(try await env.annotationStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .annotations, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }

            plan.previews = previews
            pendingRestore = plan
        } catch {
            statusMessage = "预览失败: " + FriendlyError.message(for: error)
        }
        isWorking = false
    }

    /// Builds every enabled category's data in one pass and writes it as a single JSON file to a
    /// temp location, then hands that off to the system share sheet (already used elsewhere in this
    /// app as `ShareSheet`) -- "保存到文件" App, AirDrop to another of the user's own devices,
    /// email-to-self, whatever the user's share sheet offers, all work without this needing to know
    /// about any of them specifically.
    private func exportToLocalFile() async {
        isWorking = true
        statusMessage = nil
        do {
            let data = try await LocalBackupBundle.make(env: env, categories: enabledCategories).encoded()

            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let fileName = "YueDu备份-\(formatter.string(from: Date())).json"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            try data.write(to: url, options: .atomic)

            localExportURL = url
            isShowingLocalExportSheet = true
            statusMessage = "已生成备份文件"
        } catch {
            statusMessage = "导出失败: " + FriendlyError.message(for: error)
        }
        isWorking = false
    }

    /// The local-file mirror of `downloadAndPreviewRestore` -- same per-category diff-then-preview
    /// shape, just sourced from one already-decoded `LocalBackupBundle` (the whole file was one
    /// `Data` read, not N separate downloads) instead of N separate WebDAV downloads. Feeds into the
    /// exact same `pendingRestore`/`RestorePreviewSheet`/`applyRestore` the WebDAV path uses --
    /// nothing about confirming or writing the restore differs based on where the plan came from.
    private func importFromLocalFile(_ result: Result<URL, Error>) async {
        let data: Data
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            data = try Data(contentsOf: url)
        } catch {
            statusMessage = "导入失败: " + FriendlyError.message(for: error)
            return
        }
        await previewBackup(data)
    }

    /// One whole-backup file (导出到文件 / 历史备份) → the same preview-then-confirm restore.
    private func previewBackup(_ data: Data) async {
        isWorking = true
        statusMessage = nil
        do {
            let bundle = try LocalBackupBundle.decode(data)

            var plan = RestorePlan()
            var previews: [RestoreCategoryPreview] = []

            if let items = bundle.bookSources {
                plan.bookSources = items
                let localIds = Set(try await env.bookSourceStore.all().map(\.bookSourceUrl))
                previews.append(RestoreCategoryPreview(
                    category: .bookSources, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.bookSourceUrl), localIds: localIds, style: .upsert)
                ))
            }
            if let items = bundle.shelf {
                plan.shelf = items
                let localIds = Set(try await env.shelfStore.all().map(\.bookUrl))
                previews.append(RestoreCategoryPreview(
                    category: .shelf, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.bookUrl), localIds: localIds, style: .upsert)
                ))
            }
            if let items = bundle.replaceRules {
                plan.replaceRules = items
                let localIds = Set(try await env.replaceRuleStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .replaceRules, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if let items = bundle.highlightRules {
                plan.highlightRules = items
                let localIds = Set(try await env.highlightRuleStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .highlightRules, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if let items = bundle.tagGroupRules {
                plan.tagGroupRules = items
                let localIds = Set(try await env.tagGroupRuleStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .tagGroupRules, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if let items = bundle.txtSplitRules {
                plan.txtSplitRules = items
                let localIds = Set(try await env.txtSplitRuleStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .txtSplitRules, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if let items = bundle.rssSources {
                plan.rssSources = items
                let localIds = Set(try await env.rssSourceStore.all().map(\.sourceUrl))
                previews.append(RestoreCategoryPreview(
                    category: .rssSources, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.sourceUrl), localIds: localIds, style: .upsert)
                ))
            }
            if let items = bundle.bookmarks {
                plan.bookmarks = items
                let localIds = Set(try await env.bookmarkStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .bookmarks, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .appendDedup)
                ))
            }
            if let items = bundle.localBooks {
                plan.localBooks = items
                let localIds = Set(try await env.localBookStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .localBooks, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .appendDedup)
                ))
            }
            if let items = bundle.aiProviders {
                plan.aiProviders = items
                let localIds = Set(try await env.aiProviderStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .aiProviders, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if let items = bundle.dictRules {
                plan.dictRules = items
                let localIds = Set(try await env.dictRuleStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .dictRules, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if let items = bundle.webSearchEngines {
                plan.webSearchEngines = items
                let localIds = Set(try await env.webSearchEngineStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .webSearchEngines, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if let items = bundle.httpTTSEngines {
                plan.httpTTSEngines = items
                let localIds = Set(try await env.httpTTSEngineStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .httpTTSEngines, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if let backup = bundle.coverGalleryGroups {
                plan.coverGalleryGroups = backup
                let localIds = Set(try await env.coverGalleryGroupStore.groups().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .coverGalleryGroups, remoteCount: backup.groups.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: backup.groups.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if let items = bundle.coverGallery {
                plan.coverGallery = items
                let localIds = Set(try await env.coverGalleryStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .coverGallery, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }
            if let items = bundle.shelfGroups {
                plan.shelfGroups = items
                let localIds = Set(try await env.shelfGroupStore.all())
                previews.append(RestoreCategoryPreview(
                    category: .shelfGroups, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items, localIds: localIds, style: .appendDedup)
                ))
            }
            if let items = bundle.rssFavorites {
                plan.rssFavorites = items
                let localIds = Set(try await env.rssFavoriteStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .rssFavorites, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .appendDedup)
                ))
            }
            if let items = bundle.readingTime {
                plan.readingTime = items
                let localIds = Set(try await env.readingTimeStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .readingTime, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }

            if let items = bundle.annotations {
                plan.annotations = items
                let localIds = Set(try await env.annotationStore.all().map(\.id))
                previews.append(RestoreCategoryPreview(
                    category: .annotations, remoteCount: items.count,
                    diff: RestorePreviewCalculator.diff(remoteIds: items.map(\.id), localIds: localIds, style: .upsert)
                ))
            }

            plan.previews = previews
            pendingRestore = plan
        } catch {
            statusMessage = "导入失败: " + FriendlyError.message(for: error)
        }
        isWorking = false
    }

    /// Actually writes a previously downloaded-and-previewed plan into the local stores. Reuses the
    /// same per-category merge behavior the old direct-restore code had (upsert for most categories;
    /// dedupe-by-id before appending for bookmarks/local books, since those stores' `add` always
    /// appends).
    private func applyRestore(_ plan: RestorePlan) async {
        isWorking = true
        statusMessage = nil
        var summary: [String] = []
        do {
            if let items = plan.bookSources {
                let (inserted, updated) = try await env.bookSourceStore.importSources(items)
                summary.append("书源新增 \(inserted)/更新 \(updated)")
            }
            if let items = plan.shelf {
                for item in items { try await env.shelfStore.addOrUpdate(item) }
                summary.append("书架 \(items.count)")
            }
            if let items = plan.replaceRules {
                for item in items { try await env.replaceRuleStore.add(item) }
                summary.append("净化规则 \(items.count)")
            }
            if let items = plan.highlightRules {
                for item in items { try await env.highlightRuleStore.add(item) }
                summary.append("高亮规则 \(items.count)")
            }
            if let items = plan.tagGroupRules {
                for item in items { try await env.tagGroupRuleStore.add(item) }
                summary.append("分组规则 \(items.count)")
            }
            if let items = plan.txtSplitRules {
                for item in items { try await env.txtSplitRuleStore.add(item) }
                summary.append("TXT 分章规则 \(items.count)")
            }
            if let items = plan.rssSources {
                for item in items { try await env.rssSourceStore.add(item) }
                summary.append("RSS 订阅源 \(items.count)")
            }
            if let items = plan.bookmarks {
                let existingIds = Set(try await env.bookmarkStore.all().map(\.id))
                var added = 0
                for item in items where !existingIds.contains(item.id) {
                    try await env.bookmarkStore.add(item)
                    added += 1
                }
                summary.append("书签新增 \(added)")
            }
            if let items = plan.localBooks {
                let existingIds = Set(try await env.localBookStore.all().map(\.id))
                var added = 0
                for item in items where !existingIds.contains(item.id) {
                    try await env.localBookStore.add(item)
                    added += 1
                }
                summary.append("本地书籍新增 \(added)")
            }
            if let items = plan.aiProviders {
                for item in items { try await env.aiProviderStore.add(item) }
                summary.append("AI 服务商 \(items.count)")
            }
            if let items = plan.dictRules {
                for item in items { try await env.dictRuleStore.add(item) }
                summary.append("词典规则 \(items.count)")
            }
            if let items = plan.webSearchEngines {
                for item in items { try await env.webSearchEngineStore.add(item) }
                summary.append("自定义搜索引擎 \(items.count)")
            }
            if let items = plan.httpTTSEngines {
                for item in items { try await env.httpTTSEngineStore.add(item) }
                summary.append("自定义朗读引擎 \(items.count)")
            }
            if let items = plan.coverGallery {
                for item in items { try await env.coverGalleryStore.add(item) }
                summary.append("封面相册 \(items.count)")
            }
            if let backup = plan.coverGalleryGroups {
                try await env.coverGalleryGroupStore.restore(backup)
                summary.append("封面图集 \(backup.groups.count)")
            }
            if let items = plan.shelfGroups {
                // `ShelfGroupStore` has no bulk upsert -- `add` is already idempotent (a no-op if
                // the name is already registered), so no need to pre-check against existing names.
                for item in items { try await env.shelfGroupStore.add(item) }
                summary.append("书架分组 \(items.count)")
            }
            if let items = plan.rssFavorites {
                // `RssFavoriteStore.add` is already idempotent (a no-op if the link is already
                // favorited), matching `shelfGroups`'s reasoning above.
                for item in items { try await env.rssFavoriteStore.add(item) }
                summary.append("RSS 收藏 \(items.count)")
            }
            if let items = plan.readingTime {
                // Per day and book the larger count wins, so restoring twice never doubles it.
                try await env.readingTimeStore.merge(items)
                summary.append("阅读时长 \(items.count) 条")
            }
            if let items = plan.annotations {
                // New ones are added; ones already here keep whichever was edited last.
                try await env.annotationStore.merge(items)
                summary.append("划线 \(items.count) 条")
            }

            statusMessage = "恢复完成：" + summary.joined(separator: "，")
        } catch {
            statusMessage = "恢复失败: " + FriendlyError.message(for: error)
        }
        isWorking = false
    }
}

/// One category's decoded remote data plus its precomputed diff, waiting on user confirmation.
/// Holding the already-decoded arrays (rather than re-downloading on confirm) means the preview the
/// user reviewed is exactly what gets written -- no risk of the server-side data changing between
/// preview and confirm.
/// The local-file backup's on-disk shape -- deliberately the same field set as `RestorePlan` (minus
/// `id`/`previews`, which only make sense for the in-memory preview state), so `exportToLocalFile`/
/// `importFromLocalFile` can build/read it with the exact same per-category logic the WebDAV path
/// already uses. One combined JSON file, not a `.zip` the way Legado's local backup is -- there's no
/// binary/asset data in any of these categories (local book *content* stays in `LocalBook` as plain
/// text, no separate cover/font files to bundle), so a single JSON object is already the whole
/// backup, not an approximation of one.
struct LocalBackupBundle: Codable {
    var bookSources: [BookSource]?
    var shelf: [ShelfBook]?
    var replaceRules: [ReplaceRule]?
    var highlightRules: [HighlightRule]?
    var tagGroupRules: [TagGroupRule]?
    var txtSplitRules: [TxtSplitRule]?
    var rssSources: [RssSource]?
    var bookmarks: [Bookmark]?
    var localBooks: [LocalBook]?
    var aiProviders: [AIProvider]?
    var dictRules: [DictRule]?
    var webSearchEngines: [WebSearchEngine]?
    var httpTTSEngines: [HttpTTSEngine]?
    var coverGallery: [SavedCover]?
    var shelfGroups: [String]?
    var rssFavorites: [RssFavoriteArticle]?
    var coverGalleryGroups: CoverGalleryGroupStore.Backup?
    var readingTime: [ReadingTimeEntry]?
    var annotations: [TextAnnotation]?
}

extension LocalBackupBundle {
    /// Every selected category, read from the stores (导出到文件 and 自动备份 alike).
    static func make(env: AppEnvironment, categories: Set<BackupCategory>) async throws -> LocalBackupBundle {
        var bundle = LocalBackupBundle()
        if categories.contains(.bookSources) { bundle.bookSources = try await env.bookSourceStore.all() }
        if categories.contains(.shelf) { bundle.shelf = try await env.shelfStore.all() }
        if categories.contains(.replaceRules) { bundle.replaceRules = try await env.replaceRuleStore.all() }
        if categories.contains(.highlightRules) { bundle.highlightRules = try await env.highlightRuleStore.all() }
        if categories.contains(.tagGroupRules) { bundle.tagGroupRules = try await env.tagGroupRuleStore.all() }
        if categories.contains(.txtSplitRules) { bundle.txtSplitRules = try await env.txtSplitRuleStore.all() }
        if categories.contains(.rssSources) { bundle.rssSources = try await env.rssSourceStore.all() }
        if categories.contains(.bookmarks) { bundle.bookmarks = try await env.bookmarkStore.all() }
        if categories.contains(.localBooks) { bundle.localBooks = try await env.localBookStore.all() }
        if categories.contains(.aiProviders) { bundle.aiProviders = try await env.aiProviderStore.all() }
        if categories.contains(.dictRules) { bundle.dictRules = try await env.dictRuleStore.all() }
        if categories.contains(.webSearchEngines) { bundle.webSearchEngines = try await env.webSearchEngineStore.all() }
        if categories.contains(.httpTTSEngines) { bundle.httpTTSEngines = try await env.httpTTSEngineStore.all() }
        if categories.contains(.coverGallery) { bundle.coverGallery = try await env.coverGalleryStore.all() }
        if categories.contains(.coverGalleryGroups) { bundle.coverGalleryGroups = try await env.coverGalleryGroupStore.exportBackup() }
        if categories.contains(.shelfGroups) { bundle.shelfGroups = try await env.shelfGroupStore.all() }
        if categories.contains(.rssFavorites) { bundle.rssFavorites = try await env.rssFavoriteStore.all() }
        if categories.contains(.readingTime) { bundle.readingTime = try await env.readingTimeStore.all() }
        if categories.contains(.annotations) { bundle.annotations = try await env.annotationStore.all() }
        return bundle
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> LocalBackupBundle {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(LocalBackupBundle.self, from: data)
    }
}

private struct RestorePlan: Identifiable {
    let id = UUID()
    var bookSources: [BookSource]?
    var shelf: [ShelfBook]?
    var replaceRules: [ReplaceRule]?
    var highlightRules: [HighlightRule]?
    var tagGroupRules: [TagGroupRule]?
    var txtSplitRules: [TxtSplitRule]?
    var rssSources: [RssSource]?
    var bookmarks: [Bookmark]?
    var localBooks: [LocalBook]?
    var aiProviders: [AIProvider]?
    var dictRules: [DictRule]?
    var webSearchEngines: [WebSearchEngine]?
    var httpTTSEngines: [HttpTTSEngine]?
    var coverGallery: [SavedCover]?
    var shelfGroups: [String]?
    var rssFavorites: [RssFavoriteArticle]?
    var coverGalleryGroups: CoverGalleryGroupStore.Backup?
    var readingTime: [ReadingTimeEntry]?
    var annotations: [TextAnnotation]?
    var previews: [RestoreCategoryPreview] = []
}

private struct RestoreCategoryPreview: Identifiable {
    let category: BackupCategory
    let remoteCount: Int
    let diff: RestoreDiff
    var id: String { category.rawValue }

    var summary: String {
        if diff.willUpdate > 0 {
            return "远端 \(remoteCount) 项 → 新增 \(diff.willInsert)，更新 \(diff.willUpdate)"
        } else if diff.willSkip > 0 {
            return "远端 \(remoteCount) 项 → 新增 \(diff.willInsert)，跳过 \(diff.willSkip) 项重复"
        } else if remoteCount == 0 {
            return "远端没有数据"
        } else {
            return "远端 \(remoteCount) 项 → 全部新增"
        }
    }
}

private struct RestorePreviewSheet: View {
    let plan: RestorePlan
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        Form {
            Section {
                ForEach(plan.previews) { preview in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preview.category.displayName).font(.subheadline)
                        Text(preview.summary).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("确认后会立即写入本机存储，覆盖同名/同 ID 的已有数据。")
            }
        }
        .navigationTitle("恢复预览")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消", action: onCancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("确认恢复", action: onConfirm)
            }
        }
    }
}
