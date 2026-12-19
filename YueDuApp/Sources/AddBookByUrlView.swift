import SwiftUI
import UIKit
import BookSourceModel
import WebBookOrchestrator
import Persistence

/// "添加网址" -- Legado's bookshelf menu action: paste one or more book detail-page URLs (one per
/// line), each is matched to an installed source (`BookUrlSourceMatcher`), its book info fetched,
/// and the book added to the shelf. Shows a per-URL result instead of Legado's single
/// success/failure toast, so a batch where some URLs had no matching source says which ones.
struct AddBookByUrlView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    let onAdded: () async -> Void

    @State private var text = ""
    @State private var isAdding = false
    @State private var results: [UrlResult] = []

    struct UrlResult: Identifiable {
        let id = UUID()
        let url: String
        let message: String
        let succeeded: Bool
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 120)
                        .font(.callout.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        if let pasted = UIPasteboard.general.string {
                            text = text.isEmpty ? pasted : text + "\n" + pasted
                        }
                    } label: {
                        Label("粘贴", systemImage: "doc.on.clipboard")
                    }
                } header: {
                    Text("书籍详情页网址")
                } footer: {
                    Text("每行一个网址。会按网址的域名（或书源里的「书籍网址规则」）找到对应的书源，所以需要先导入这个网站的书源。")
                }
                if !results.isEmpty {
                    Section("结果") {
                        ForEach(results) { result in
                            VStack(alignment: .leading, spacing: 2) {
                                Label(result.message, systemImage: result.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(result.succeeded ? Color.green : Color.red)
                                Text(result.url)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .navigationTitle("添加网址")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isAdding {
                        ProgressView()
                    } else {
                        Button("添加") { Task { await addAll() } }
                            .disabled(BookUrlSourceMatcher.urls(in: text).isEmpty)
                    }
                }
            }
        }
    }

    private func addAll() async {
        isAdding = true
        defer { isAdding = false }
        let urls = BookUrlSourceMatcher.urls(in: text)
        let sources = (try? await env.bookSourceStore.all()) ?? []
        var newResults: [UrlResult] = []
        for url in urls {
            newResults.append(await add(url, sources: sources))
        }
        results = newResults
        if newResults.contains(where: \.succeeded) {
            await onAdded()
            // Leave only the ones that failed in the box, so fixing/retrying them is one tap.
            text = newResults.filter { !$0.succeeded }.map(\.url).joined(separator: "\n")
        }
    }

    private func add(_ url: String, sources: [BookSource]) async -> UrlResult {
        guard BookUrlSourceMatcher.baseUrl(of: url) != nil else {
            return UrlResult(url: url, message: "不是有效的网址（需要以 http:// 或 https:// 开头）", succeeded: false)
        }
        if let existing = try? await env.shelfStore.book(bookUrl: url) {
            return UrlResult(url: url, message: "「\(existing.name)」已经在书架上了", succeeded: true)
        }
        guard let source = BookUrlSourceMatcher.source(for: url, in: sources) else {
            return UrlResult(url: url, message: "没有找到这个网站的书源", succeeded: false)
        }
        do {
            let info = try await BookInfoService.fetchBookInfo(source: source, bookURL: url, httpClient: env.httpClient)
            guard let name = info.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                return UrlResult(url: url, message: "「\(source.bookSourceName)」没能从这个页面解析出书名", succeeded: false)
            }
            let book = ShelfBook(
                bookSourceUrl: source.bookSourceUrl, bookUrl: url, name: name, author: info.author,
                coverUrl: info.coverUrl, intro: info.intro, tocUrl: info.tocUrl, lastChapterTitle: info.lastChapter
            )
            try await env.shelfStore.addOrUpdate(book)
            return UrlResult(url: url, message: "已添加「\(name)」（\(source.bookSourceName)）", succeeded: true)
        } catch {
            return UrlResult(url: url, message: FriendlyError.message(for: error), succeeded: false)
        }
    }
}
