import SwiftUI
import BookSourceModel
import NetworkClient
import Persistence
import WebBookOrchestrator

struct RootView: View {
    @EnvironmentObject private var env: AppEnvironment
    // Reads the standard NSUserDefaults "argument domain" (launch arguments like
    // `-selectedTabIndex 1`) so CI's screenshot workflow can launch straight into a specific tab
    // without needing XCUITest automation to tap through the UI -- normal app launches never pass
    // this argument, so this has no effect outside of CI.
    @State private var selectedTab = UserDefaults.standard.integer(forKey: "selectedTabIndex")

    // Same mechanism, but for jumping straight into a screen that isn't a root tab at all (e.g. the
    // reader, which needs an actual book to display). `-uiTestingScreen localReader` bypasses the
    // TabView entirely and renders a hardcoded sample book -- lets the screenshot CI actually
    // capture what reading text looks like (font/theme/paragraph spacing/chapter nav), which no
    // screenshot this whole project has covered so far since every prior shot only reached a root
    // tab's list/empty state.
    private let uiTestingScreen = UserDefaults.standard.string(forKey: "uiTestingScreen")

    // CI's screenshot workflow always passes one of these launch arguments; a real user launch
    // never does. The app-lock gate below must not block CI (there's no way for it to type a
    // password), so it's skipped whenever either is present.
    private var isUITesting: Bool {
        uiTestingScreen != nil || UserDefaults.standard.object(forKey: "selectedTabIndex") != nil
    }

    @State private var isLocked = AppLockStore.isEnabled
    @Environment(\.scenePhase) private var scenePhase

    // "legado://import/<kind>?src=<url>" -- lets a shared link or QR code jump straight into
    // importing something instead of the user having to copy/paste the URL by hand. Matches
    // Legado's own real-world import-link convention (see project.yml's CFBundleURLTypes comment
    // and `FileAssociationActivity.kt`'s real dispatch, confirmed against the actual source rather
    // than guessed) so links/QR codes made for actual Legado are compatible here too, for whichever
    // of the 7 types this app actually has somewhere to import into (see `LegadoImportKind`).
    private struct PendingImport {
        var kind: LegadoImportKind
        var url: URL
    }
    @State private var pendingImport: PendingImport?
    @State private var importResultMessage: String?
    /// A `legado://import/bookSource` link's sources go through the same pick-what-to-import
    /// preview as the source library's own import (see `SourceImportPreviewView`).
    @State private var pendingSourceImport: PendingSourceImport?
    @State private var sourceImportResult: String?
    /// Set by the launch-time update check (see `AppUpdateService.automaticCheck`).
    @State private var availableUpdate: AppUpdateInfo?

    // 「用拾光打开」: a file handed over from 文件 / 微信 / 邮件 (see `openFile`).
    private struct PendingFileImport: Identifiable {
        let id = UUID()
        let kind: LegadoImportKind
        let data: Data
        let fileName: String
        let count: Int
    }
    private struct PendingBookList: Identifiable {
        let id = UUID()
        let text: String
    }
    @State private var pendingFileImport: PendingFileImport?
    @State private var pendingLocalBook: PendingLocalImport?
    @State private var localBookSplitRules: [TxtSplitRule] = []
    @State private var localBookTitles: Set<String> = []
    @State private var localBookImportResult: String?
    @State private var pendingBookList: PendingBookList?
    /// A file opened while the app lock was up -- handled once unlocked.
    @State private var queuedFileURL: URL?
    @AppStorage(ReaderSettingsKey.localImportCharset) private var localImportCharset: LocalImportCharset = .auto

    var body: some View {
        Group {
            if uiTestingScreen == "localReader" {
                NavigationStack {
                    LocalReaderView(book: Self.uiTestingSeedBook)
                }
            } else if uiTestingScreen == "localReaderToc" {
                NavigationStack {
                    LocalReaderView(book: Self.uiTestingSeedBook, startWithTocOpen: true)
                }
            } else if uiTestingScreen == "onlineReader" {
                // The online reader (`ReaderView`) -- every network-book feature lives there, and CI
                // never opened it before; chapters come from a pre-filled cache, so no network.
                NavigationStack {
                    UITestingOnlineReader()
                }
            } else if isLocked && !isUITesting {
                AppLockView(onUnlock: { isLocked = false })
            } else {
                mainTabView
            }
        }
        .onOpenURL { url in
            handleIncomingURL(url)
        }
        .onChange(of: isLocked) { _, locked in
            if !locked, let url = queuedFileURL {
                queuedFileURL = nil
                Task { await openFile(url) }
            }
        }
        .alert(
            "导入\(pendingFileImport?.kind.displayName ?? "")？",
            isPresented: Binding(get: { pendingFileImport != nil }, set: { if !$0 { pendingFileImport = nil } })
        ) {
            Button("导入") {
                if let pending = pendingFileImport {
                    pendingFileImport = nil
                    Task {
                        do {
                            importResultMessage = try await importPayload(kind: pending.kind, data: pending.data)
                        } catch {
                            importResultMessage = "导入失败: \(error)"
                        }
                    }
                }
            }
            Button("取消", role: .cancel) { pendingFileImport = nil }
        } message: {
            if let pendingFileImport {
                Text("「\(pendingFileImport.fileName)」里有 \(pendingFileImport.count) 条\(pendingFileImport.kind.displayName)")
            }
        }
        .sheet(item: $pendingLocalBook, onDismiss: {
            if let result = localBookImportResult {
                importResultMessage = result
                localBookImportResult = nil
            }
        }) { pending in
            LocalImportPreviewView(pending: pending, splitRules: localBookSplitRules, existingTitles: localBookTitles) { title, chapters in
                await saveOpenedLocalBook(title: title, chapters: chapters)
            }
        }
        .sheet(item: $pendingBookList) { list in
            NavigationStack {
                ShelfListImportExportView(initialText: list.text)
                    .navigationTitle("导入书单")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { pendingBookList = nil }
                        }
                    }
            }
        }
        .alert(pendingImportAlertTitle, isPresented: Binding(
            get: { pendingImport != nil },
            set: { if !$0 { pendingImport = nil } }
        )) {
            if pendingImport?.kind.isSupported == true {
                Button("导入") { Task { await confirmPendingImport() } }
                Button("取消", role: .cancel) { pendingImport = nil }
            } else {
                Button("好") { pendingImport = nil }
            }
        } message: {
            if let pendingImport {
                Text(pendingImport.kind.isSupported
                    ? pendingImport.url.absoluteString
                    : "本 App 暂不支持导入\(pendingImport.kind.displayName)")
            }
        }
        // The result alert is shown from onDismiss: presenting it while the preview sheet is still
        // animating away would silently fail.
        .sheet(item: $pendingSourceImport, onDismiss: {
            importResultMessage = sourceImportResult
            sourceImportResult = nil
        }) { pending in
            SourceImportPreviewView(plan: pending.plan) { sources in
                do {
                    let (inserted, updated) = try await env.bookSourceStore.importSources(sources)
                    sourceImportResult = "导入完成：新增 \(inserted) 个，更新 \(updated) 个"
                } catch {
                    sourceImportResult = "导入失败: \(error)"
                }
            }
        }
        .alert("导入结果", isPresented: Binding(
            get: { importResultMessage != nil },
            set: { if !$0 { importResultMessage = nil } }
        )) {
            Button("好") { importResultMessage = nil }
        } message: {
            Text(importResultMessage ?? "")
        }
    }

    // Tab order/labels match Legado_Max's real stock-Legado-derived bottom nav (书架/发现/订阅/我的)
    // rather than this app's earlier ad-hoc arrangement -- confirmed against the actual Fragment/
    // menu XML in that local reference repo, not guessed from memory. "书源库" isn't a tab anymore;
    // it's reachable from "我的" (see SettingsView), matching how Legado's own book-source manager
    // is a settings entry, not a bottom-nav destination.
    // Icon-only tab items (no text label) -- confirmed against Legado_Max's real `activity_main.xml`,
    // which sets `app:labelVisibilityMode="unlabeled"` on its bottom nav. A `.tabItem` whose content
    // is a bare `Image` (no `Text`/`Label`) is SwiftUI's own idiom for suppressing the title, so this
    // doesn't need a `UITabBarAppearance` proxy hack -- just not wrapping the icon in `Label(_:
    // systemImage:)` (which always renders icon+text) like the previous version did.
    private var mainTabView: some View {
        TabView(selection: $selectedTab) {
            ShelfView()
                .tabItem { Image(systemName: "books.vertical") }
                .tag(0)
            ExploreView()
                .tabItem { Image(systemName: "safari") }
                .tag(1)
            RssListView()
                .tabItem { Image(systemName: "dot.radiowaves.up.forward") }
                .tag(2)
            SettingsView()
                .tabItem { Image(systemName: "person.circle") }
                .tag(3)
        }
        .task {
            guard !isUITesting else { return }
            availableUpdate = await AppUpdateService.automaticCheck(httpClient: env.httpClient)
        }
        .task {
            // Subscribers follow the official source list without reinstalling the app.
            guard !isUITesting else { return }
            _ = await OfficialSourceService.automaticSync(env: env)
        }
        .task {
            // 自动备份: one backup per launch when it's due (see `AutoBackup`).
            guard !isUITesting else { return }
            await AutoBackup.runIfDue(env: env)
        }
        .appUpdateAlert($availableUpdate)
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .inactive, .background:
                // See `PrivacyCover`: cover first (before the app-switcher snapshot is taken),
                // lock only once actually backgrounded.
                if AppLockStore.isEnabled && !isUITesting { PrivacyCover.show() }
                if newPhase == .background && AppLockStore.isEnabled {
                    isLocked = true
                }
                if newPhase == .background && !isUITesting {
                    Task { await AutoBackup.runIfDue(env: env) }
                }
            case .active:
                PrivacyCover.hide()
            @unknown default:
                break
            }
        }
    }

    private var pendingImportAlertTitle: String {
        guard let kind = pendingImport?.kind else { return "" }
        return kind.isSupported ? "导入\(kind.displayName)？" : "无法导入"
    }

    /// Ignores incoming links entirely while locked -- importing something before the user has
    /// unlocked would defeat the point of having a lock at all, and there's no good place to queue
    /// the link for after unlock without a lot of extra state, so this keeps it simple: re-tap the
    /// link once you're in.
    private func handleIncomingURL(_ url: URL) {
        // 「用拾光打开」 hands over a file URL. Unlike a link it's a copy that stays put, so with the
        // app locked it's kept for after unlocking instead of being dropped.
        if url.isFileURL {
            if isLocked {
                queuedFileURL = url
            } else {
                Task { await openFile(url) }
            }
            return
        }
        guard !isLocked else { return }
        guard url.scheme?.lowercased() == "legado", url.host == "import" else { return }
        guard let kind = LegadoImportKind(path: url.path) else { return }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let src = components.queryItems?.first(where: { $0.name == "src" })?.value,
              let srcURL = URL(string: src) else { return }
        pendingImport = PendingImport(kind: kind, url: srcURL)
    }

    /// A file from 文件 / 微信 / 邮件: novels go through the same split-preview as importing from
    /// 本地书籍, book sources through the pick-what-to-import preview, other Legado JSON through a
    /// confirmation, a 书单 into the 书单导入 screen.
    private func openFile(_ url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if accessed { url.stopAccessingSecurityScopedResource() }
        // Our own copy in Documents/Inbox -- not needed once read.
        if url.pathComponents.contains("Inbox") { try? FileManager.default.removeItem(at: url) }
        let fileName = url.lastPathComponent
        guard let data, !data.isEmpty else {
            importResultMessage = "读取不了「\(fileName)」"
            return
        }
        let itemCount: Int = {
            let root = try? JSONSerialization.jsonObject(with: data)
            return (root as? [Any])?.count ?? 1
        }()
        switch OpenedFileClassifier.classify(fileName: fileName, data: data) {
        case .localBook(let format):
            do {
                let rules = (try? await env.txtSplitRuleStore.enabled()) ?? []
                let parsed = try await LocalImportParser.parse(
                    data: data, fileExtension: format, fileTitle: url.deletingPathExtension().lastPathComponent,
                    splitRules: rules.map(\.pattern),
                    charset: localImportCharset == .auto ? nil : localImportCharset.charsetIdentifier
                )
                guard !parsed.chapters.isEmpty else { throw LocalImportError.emptyFile }
                localBookSplitRules = rules
                localBookTitles = Set(((try? await env.localBookStore.all()) ?? []).map(\.title))
                pendingLocalBook = PendingLocalImport(
                    title: parsed.title, chapters: parsed.chapters, formatLabel: format.uppercased(), rawText: parsed.rawText
                )
            } catch {
                importResultMessage = "\(fileName)：\(error.localizedDescription)"
            }
        case .bookSources:
            do {
                let sources = try BookSourceImportDecoder.decode(from: data)
                let plan = SourceImportPlan(incoming: sources, installed: try await env.bookSourceStore.all())
                pendingSourceImport = PendingSourceImport(plan: plan)
            } catch {
                importResultMessage = "书源解析失败: \(error)"
            }
        case .rssSources:
            pendingFileImport = PendingFileImport(kind: .rssSource, data: data, fileName: fileName, count: itemCount)
        case .replaceRules:
            pendingFileImport = PendingFileImport(kind: .replaceRule, data: data, fileName: fileName, count: itemCount)
        case .dictRules:
            pendingFileImport = PendingFileImport(kind: .dictRule, data: data, fileName: fileName, count: itemCount)
        case .txtTocRules:
            pendingFileImport = PendingFileImport(kind: .txtRule, data: data, fileName: fileName, count: itemCount)
        case .httpTTS:
            importResultMessage = "暂时还不能直接导入朗读引擎文件，可以在 我的 → 朗读引擎 里手动添加。"
        case .bookList:
            pendingBookList = PendingBookList(text: String(decoding: data, as: UTF8.self))
        case .unknown:
            importResultMessage = "拾光打不开「\(fileName)」。支持 TXT / EPUB / PDF 小说，以及 Legado 的书源、订阅源、净化规则、词典规则、分章规则和书单 JSON。"
        }
    }

    /// Same title-dedup as `LocalBookListView`: re-opening the same novel updates it in place.
    private func saveOpenedLocalBook(title: String, chapters split: [TxtChapterSplitter.Chapter]) async {
        let chapters = split.map { LocalChapter(title: $0.title, text: $0.text) }
        do {
            if let existing = try await env.localBookStore.all().first(where: { $0.title == title }) {
                try await env.localBookStore.replaceContent(id: existing.id, title: title, chapters: chapters)
            } else {
                _ = try await env.localBookStore.add(LocalBook(title: title, chapters: chapters))
            }
            await env.syncLocalShelf()
            localBookImportResult = "已导入《\(title)》，共 \(chapters.count) 章，已放在书架的「本地」分组里。"
        } catch {
            localBookImportResult = "导入失败: \(error.localizedDescription)"
        }
    }

    private func confirmPendingImport() async {
        guard let pending = pendingImport, pending.kind.isSupported else { return }
        pendingImport = nil
        do {
            let response = try await env.httpClient.fetch(HTTPRequest(url: pending.url.absoluteString))
            guard let data = response.body.data(using: .utf8) else {
                importResultMessage = "下载内容无法解析为文本"
                return
            }
            if pending.kind == .bookSource {
                let sources = try BookSourceImportDecoder.decode(from: data)
                let plan = SourceImportPlan(incoming: sources, installed: try await env.bookSourceStore.all())
                pendingSourceImport = PendingSourceImport(plan: plan)
                return
            }
            importResultMessage = try await importPayload(kind: pending.kind, data: data)
        } catch {
            importResultMessage = "导入失败: \(error)"
        }
    }

    /// One case per `legado://import/<kind>` path segment this app recognizes -- routing +
    /// decode + store target for each. `bookSource`/`dictRule`/`rssSource` decode straight into
    /// this app's own models since their real Legado field names already match (confirmed against
    /// source, not assumed); `replaceRule`/`txtRule` go through a small field-mapping struct (see
    /// `LegadoImportMapping.swift`) since a few field *names* differ even though the underlying
    /// concept is the same.
    private func importPayload(kind: LegadoImportKind, data: Data) async throws -> String {
        switch kind {
        case .bookSource:
            let sources = try BookSourceImportDecoder.decode(from: data)
            let (inserted, updated) = try await env.bookSourceStore.importSources(sources)
            return "导入完成：新增 \(inserted) 个，更新 \(updated) 个"
        case .rssSource:
            let sources = try LegadoImportDecoding.decodeArrayOrSingle(RssSource.self, from: data)
            for source in sources { try await env.rssSourceStore.add(source) }
            return "导入完成：\(sources.count) 个订阅源"
        case .dictRule:
            let rules = try LegadoImportDecoding.decodeArrayOrSingle(DictRule.self, from: data)
            for rule in rules { try await env.dictRuleStore.add(rule) }
            return "导入完成：\(rules.count) 条词典规则"
        case .replaceRule:
            let imported = try LegadoImportDecoding.decodeArrayOrSingle(LegadoReplaceRuleImport.self, from: data)
            for rule in imported { try await env.replaceRuleStore.add(rule.toReplaceRule()) }
            return "导入完成：\(imported.count) 条替换净化规则"
        case .txtRule:
            let imported = try LegadoImportDecoding.decodeArrayOrSingle(LegadoTxtTocRuleImport.self, from: data)
            for rule in imported { try await env.txtSplitRuleStore.add(rule.toTxtSplitRule()) }
            return "导入完成：\(imported.count) 条 TXT 分章规则"
        case .httpTts, .theme:
            // Unreachable -- `confirmPendingImport` only calls this for `kind.isSupported` types.
            return ""
        }
    }

    fileprivate static let uiTestingSeedBook = LocalBook(
        title: "示例小说",
        chapters: [
            LocalChapter(
                title: "第一章 开始",
                text: "这是第一章的正文内容，用来验证阅读器的字号、行间距和主题配色是否正常显示。\n这是第二段，段落之间应该有一定的间距。\n第三段继续测试换行是否正常，以及中文文字的渲染效果。"
            ),
            LocalChapter(
                title: "第二章 风起",
                text: "这是第二章的正文内容，用来验证翻页后标题栏和正文内容都能正确更新。"
            )
        ]
    )
}
