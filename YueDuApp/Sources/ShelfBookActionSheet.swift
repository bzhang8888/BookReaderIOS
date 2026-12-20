import SwiftUI
import BookSourceModel
import WebBookOrchestrator
import Persistence

/// Everything you can do to one shelf book, as a grid of icons in a bottom sheet -- the reference
/// reading app's shelf "…" sheet: 详情 / 置顶 / 听书 / 更新 / 标记已读 / 重命名 / 更换封面 /
/// 移至分组 / 缓存 / 导出 / 分享书单 / 删除, plus this app's own 换源 and 自动更新 switch that the
/// old menu already had.
enum ShelfBookAction: Hashable {
    case detail, pin, listen, update, markRead, rename, cover, group, cache, export, shareList, delete
    case changeSource, autoUpdate
}

struct ShelfBookActionSheet: View {
    let book: ShelfBook
    let onAction: (ShelfBookAction) -> Void

    @Environment(\.dismiss) private var dismiss

    private struct Item: Identifiable {
        let action: ShelfBookAction
        let title: String
        let icon: String
        var role: ButtonRole?
        var id: ShelfBookAction { action }
    }

    private var items: [Item] {
        [
            Item(action: .detail, title: "详情", icon: "info.circle"),
            Item(action: .pin, title: book.pinnedAt == nil ? "置顶" : "取消置顶", icon: book.pinnedAt == nil ? "pin" : "pin.slash"),
            Item(action: .listen, title: "听书", icon: "play.circle"),
            Item(action: .update, title: "更新", icon: "arrow.clockwise"),
            Item(action: .markRead, title: "标记已读", icon: "checkmark.bubble"),
            Item(action: .rename, title: "重命名", icon: "pencil.line"),
            Item(action: .cover, title: "更换封面", icon: "photo"),
            Item(action: .group, title: "移至分组", icon: "folder"),
            Item(action: .cache, title: "缓存", icon: "icloud.and.arrow.down"),
            Item(action: .export, title: "导出", icon: "square.and.arrow.up"),
            Item(action: .shareList, title: "分享书单", icon: "person.2.wave.2"),
            Item(action: .changeSource, title: "换源", icon: "arrow.triangle.2.circlepath"),
            Item(
                action: .autoUpdate, title: (book.canUpdate ?? true) ? "停止更新" : "恢复更新",
                icon: (book.canUpdate ?? true) ? "pause.circle" : "play.circle.fill"
            ),
            Item(action: .delete, title: "删除", icon: "trash", role: .destructive),
        ]
    }

    /// 听书 / 更新 / 缓存 / 换源 / 自动更新 need a book source -- not offered for 本地 books.
    private var shownItems: [Item] {
        guard book.isLocal else { return items }
        let online: Set<ShelfBookAction> = [.listen, .update, .cache, .changeSource, .autoUpdate]
        return items.filter { !online.contains($0.action) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Text(book.customName ?? book.name)
                    .font(.headline)
                    .lineLimit(1)
                if let author = book.customAuthor ?? book.author, !author.isEmpty {
                    Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 18) {
                ForEach(shownItems) { item in
                    Button(role: item.role) {
                        onAction(item.action)
                        dismiss()
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: item.icon)
                                .font(.title3)
                                .frame(height: 26)
                            Text(item.title)
                                .font(.caption)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(item.role == .destructive ? Color.red : Color.primary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 12)
        .presentationDetents([.height(300)])
        .presentationDragIndicator(.visible)
    }
}

/// 缓存 from the shelf: downloads every chapter not cached yet, a few at a time, with progress
/// and a stop button -- the same work `BookDetailView`'s 缓存全本 does, without going through the
/// detail page first.
struct ShelfBookCacheSheet: View {
    let book: ShelfBook

    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var total = 0
    @State private var done = 0
    @State private var failed = 0
    @State private var message: String?
    @State private var isRunning = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Text(book.customName ?? book.name).font(.headline)
                if total > 0 {
                    ProgressView(value: Double(done), total: Double(max(total, 1)))
                    Text("已缓存 \(done)/\(total) 章" + (failed > 0 ? "，\(failed) 章失败" : ""))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if message == nil {
                    ProgressView("正在获取目录…")
                }
                if let message {
                    Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                Spacer()
            }
            .padding()
            .navigationTitle("缓存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(isRunning ? "停止" : "完成") {
                        task?.cancel()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
        .task { start() }
        .onDisappear { task?.cancel() }
    }

    private func start() {
        guard task == nil else { return }
        isRunning = true
        task = Task {
            defer { isRunning = false }
            let sources = (try? await env.bookSourceStore.all()) ?? []
            guard let source = sources.first(where: { $0.bookSourceUrl == book.bookSourceUrl }) else {
                message = "找不到这本书对应的书源，可能已被删除"
                return
            }
            guard let chapters = try? await TocService.fetchChapterList(source: source, tocURL: book.tocUrl, httpClient: env.httpClient),
                  !chapters.isEmpty else {
                message = "目录获取失败，稍后再试"
                return
            }
            let cached = (try? await env.chapterCacheStore.downloadedIndices(bookUrl: book.bookUrl)) ?? []
            let remaining = chapters.filter { !cached.contains($0.index) }
            total = chapters.count
            done = chapters.count - remaining.count
            guard !remaining.isEmpty else {
                message = "全部章节都已缓存"
                return
            }
            let httpClient = env.httpClient
            let cacheStore = env.chapterCacheStore
            let bookUrl = book.bookUrl
            var offset = 0
            let concurrency = 4
            while offset < remaining.count, !Task.isCancelled {
                let batch = Array(remaining[offset..<min(offset + concurrency, remaining.count)])
                let results = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
                    for chapter in batch {
                        group.addTask {
                            let next = chapters.indices.contains(chapter.index + 1) ? chapters[chapter.index + 1].url : nil
                            guard let content = try? await ContentService.fetchContent(
                                source: source, chapter: chapter, httpClient: httpClient, nextChapterUrl: next
                            ) else { return false }
                            try? await cacheStore.save(bookUrl: bookUrl, index: chapter.index, content: content)
                            return true
                        }
                    }
                    var all: [Bool] = []
                    for await ok in group { all.append(ok) }
                    return all
                }
                done += results.filter { $0 }.count
                failed += results.filter { !$0 }.count
                offset += batch.count
            }
            if !Task.isCancelled {
                message = failed > 0 ? "缓存完成，有 \(failed) 章没有下载成功，可以再缓存一次补上" : "缓存完成"
            }
        }
    }
}
