import SwiftUI
import UniformTypeIdentifiers
import BookSourceModel
import Persistence
import NetworkClient
import WebBookOrchestrator

struct RssListView: View {
    @EnvironmentObject private var env: AppEnvironment
    @State private var sources: [RssSource] = []
    @State private var isShowingAddSheet = false
    @State private var editingSource: RssSource?
    @State private var isShowingURLImport = false
    @State private var isShowingFileImport = false
    @State private var importURL = ""
    @State private var importMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    OfficialSourceCard()
                    NavigationLink {
                        CandidateSourceCheckView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("检测候选书源")
                                Text("用你的手机测一批还没收录的书源，帮官方书源扩充")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "stethoscope")
                        }
                    }
                } header: {
                    Text("书源")
                } footer: {
                    Text("订阅后，官方书源有更新时会自动同步到书源管理里。")
                }
                Section("RSS") {
                if sources.isEmpty {
                    ContentUnavailableView(
                        "还没有 RSS 订阅", systemImage: "dot.radiowaves.up.forward",
                        description: Text("点右上角 + 添加一个 RSS 订阅")
                    )
                }
                ForEach(sources) { source in
                    NavigationLink {
                        RssArticleListView(source: source)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.sourceName).font(.headline)
                            Text(source.sourceUrl).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button {
                            editingSource = source
                        } label: {
                            Label("编辑", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                }
                .onDelete(perform: delete)
                }
            }
            .navigationTitle("订阅")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("手动添加", systemImage: "square.and.pencil") { isShowingAddSheet = true }
                        Button("网络导入", systemImage: "link") { isShowingURLImport = true }
                        Button("从剪贴板导入", systemImage: "doc.on.clipboard") {
                            Task { await importText(UIPasteboard.general.string ?? "") }
                        }
                        Button("从文件导入", systemImage: "folder") { isShowingFileImport = true }
                    } label: {
                        Label("添加", systemImage: "plus")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink {
                        RssFavoritesView()
                    } label: {
                        Label("收藏", systemImage: "star")
                    }
                }
            }
            .sheet(isPresented: $isShowingAddSheet, onDismiss: { Task { await reload() } }) {
                RssSourceEditView(source: nil)
            }
            .sheet(item: $editingSource, onDismiss: { Task { await reload() } }) { source in
                RssSourceEditView(source: source)
            }
            .task { await reload() }
            .refreshable { await reload() }
            .alert("网络导入订阅源", isPresented: $isShowingURLImport) {
                TextField("订阅源 JSON 的网址", text: $importURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("导入") { Task { await importFromURL() } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("支持 Legado 格式的订阅源（单个或数组）")
            }
            .fileImporter(isPresented: $isShowingFileImport, allowedContentTypes: [.json, .plainText, .text]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    Task { await importData(data) }
                }
            }
            .alert("订阅源导入", isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })) {
                Button("好") { importMessage = nil }
            } message: {
                Text(importMessage ?? "")
            }
        }
    }

    private func importFromURL() async {
        let address = importURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return }
        do {
            let response = try await env.httpClient.fetch(HTTPRequest(url: address, timeout: 30))
            await importData(response.rawBody ?? Data(response.body.utf8))
        } catch {
            importMessage = "下载失败：\(FriendlyError.message(for: error))"
        }
    }

    private func importText(_ text: String) async {
        await importData(Data(text.utf8))
    }

    private func importData(_ data: Data) async {
        do {
            let imported = try LegadoImportDecoding.decodeArrayOrSingle(RssSource.self, from: data)
            for source in imported { try await env.rssSourceStore.add(source) }
            let ruled = imported.filter(\.usesRules).count
            importMessage = "导入了 \(imported.count) 个订阅源" + (ruled > 0 ? "（其中 \(ruled) 个按规则抓取）" : "")
            await reload()
        } catch {
            importMessage = "没有找到可用的订阅源（需要 Legado 格式的 JSON）"
        }
    }

    private func reload() async {
        sources = (try? await env.rssSourceStore.all()) ?? []
    }

    private func delete(at offsets: IndexSet) {
        let toDelete = offsets.map { sources[$0] }
        Task {
            for source in toDelete {
                try? await env.rssSourceStore.remove(sourceUrl: source.sourceUrl)
            }
            await reload()
        }
    }
}

/// `source: nil` for add, non-nil for edit -- `RssSourceStore.add` already upserts by `sourceUrl`,
/// so both cases share the same save call. Same optional-source-for-edit-vs-add convention
/// `BookSourceEditView`/`HighlightRuleEditView` already use.
struct RssSourceEditView: View {
    let source: RssSource?

    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var url: String
    @State private var sortUrl: String
    @State private var loginUrl: String
    // Legado rule fields -- blank 列表规则 means a plain RSS/Atom feed.
    @State private var ruleArticles: String
    @State private var ruleTitle: String
    @State private var ruleLink: String
    @State private var rulePubDate: String
    @State private var ruleDescription: String
    @State private var ruleImage: String
    @State private var ruleNextPage: String
    @State private var ruleContent: String

    init(source: RssSource?) {
        self.source = source
        _name = State(initialValue: source?.sourceName ?? "")
        _url = State(initialValue: source?.sourceUrl ?? "")
        _sortUrl = State(initialValue: source?.sortUrl ?? "")
        _loginUrl = State(initialValue: source?.loginUrl ?? "")
        _ruleArticles = State(initialValue: source?.ruleArticles ?? "")
        _ruleTitle = State(initialValue: source?.ruleTitle ?? "")
        _ruleLink = State(initialValue: source?.ruleLink ?? "")
        _rulePubDate = State(initialValue: source?.rulePubDate ?? "")
        _ruleDescription = State(initialValue: source?.ruleDescription ?? "")
        _ruleImage = State(initialValue: source?.ruleImage ?? "")
        _ruleNextPage = State(initialValue: source?.ruleNextPage ?? "")
        _ruleContent = State(initialValue: source?.ruleContent ?? "")
    }

    private func ruleField(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text, axis: .vertical)
            .lineLimit(1...4)
            .font(.callout.monospaced())
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $name)
                    TextField("订阅地址（RSS/Atom，或网页地址+下面的规则）", text: $url)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                }
                Section {
                    TextField("分类地址（可留空，一行一个）", text: $sortUrl, axis: .vertical)
                        .lineLimit(3...6)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("分类")
                } footer: {
                    Text("同一订阅有多个分类源时，一行一个，格式\u{201C}分类名::地址\u{201D}，不写分类名就只写地址。")
                }
                Section {
                    TextField("登录页地址（可留空）", text: $loginUrl)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                } header: {
                    Text("登录")
                } footer: {
                    Text("部分订阅内容需要登录才能看到，填了登录页地址后可以在文章列表页用网页登录、抓取 Cookie。")
                }
                Section {
                    ruleField("列表规则 ruleArticles", $ruleArticles)
                    ruleField("标题 ruleTitle", $ruleTitle)
                    ruleField("链接 ruleLink", $ruleLink)
                    ruleField("时间 rulePubDate", $rulePubDate)
                    ruleField("描述 ruleDescription", $ruleDescription)
                    ruleField("图片 ruleImage", $ruleImage)
                    ruleField("下一页 ruleNextPage（规则或 PAGE）", $ruleNextPage)
                    ruleField("正文 ruleContent", $ruleContent)
                } header: {
                    Text("规则（可选，同 Legado 订阅源）")
                } footer: {
                    Text("填了列表规则，就按规则从网页里抓文章列表（写法和书源规则一样）；不填就当普通 RSS/Atom 订阅。正文规则留空时直接打开文章网页。")
                }
            }
            .navigationTitle(source == nil ? "添加订阅" : "编辑订阅")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedSortUrl = sortUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedLoginUrl = loginUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            // Same rename-produces-duplicate fix already applied to
                            // `BookSourceEditView` -- `RssSourceStore.add` upserts by matching
                            // `sourceUrl`, so changing the URL while editing needs the old entry
                            // removed explicitly first, or it's left behind as an orphaned duplicate.
                            if let source, source.sourceUrl != trimmedURL {
                                try? await env.rssSourceStore.remove(sourceUrl: source.sourceUrl)
                            }
                            // Start from the existing source so fields this form doesn't show (header,
                            // jsLib, icon, ...) survive an edit -- rebuilding from scratch used to wipe
                            // an imported Legado 订阅源's rules.
                            var updated = source ?? RssSource(sourceUrl: trimmedURL, sourceName: trimmedURL)
                            updated.sourceUrl = trimmedURL
                            updated.sourceName = trimmedName.isEmpty ? trimmedURL : trimmedName
                            updated.sortUrl = trimmedSortUrl.isEmpty ? nil : trimmedSortUrl
                            updated.loginUrl = trimmedLoginUrl.isEmpty ? nil : trimmedLoginUrl
                            func clean(_ value: String) -> String? {
                                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                                return trimmed.isEmpty ? nil : trimmed
                            }
                            updated.ruleArticles = clean(ruleArticles)
                            updated.ruleTitle = clean(ruleTitle)
                            updated.ruleLink = clean(ruleLink)
                            updated.rulePubDate = clean(rulePubDate)
                            updated.ruleDescription = clean(ruleDescription)
                            updated.ruleImage = clean(ruleImage)
                            updated.ruleNextPage = clean(ruleNextPage)
                            updated.ruleContent = clean(ruleContent)
                            try? await env.rssSourceStore.add(updated)
                            dismiss()
                        }
                    }
                    .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
