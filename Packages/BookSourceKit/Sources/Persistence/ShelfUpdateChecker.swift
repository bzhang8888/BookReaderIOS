import Foundation
import BookSourceModel
import NetworkClient
import WebBookOrchestrator

/// The shelf's 检查更新: re-fetch each book's table of contents to learn its chapter count and
/// latest chapter. Books marked 停止更新 (`canUpdate == false`) and books whose source is gone are
/// skipped. At most `concurrency` books are fetched at once -- Legado caps this with its thread
/// count; firing every book's request together (the old behaviour) means a 100-book shelf opens
/// 100 connections in one go.
public enum ShelfUpdateChecker {
    public struct Outcome: Sendable, Equatable {
        public var bookUrl: String
        /// `nil` when the fetch failed.
        public var chapterCount: Int?
        public var lastChapterTitle: String?
        /// New chapters compared with what the shelf knew (0 when unknown before or failed).
        public var newChapters: Int
    }

    /// Books the check will actually fetch, in shelf order.
    public static func checkable(_ books: [ShelfBook], sources: [BookSource]) -> [(book: ShelfBook, source: BookSource)] {
        let byUrl = Dictionary(sources.map { ($0.bookSourceUrl, $0) }, uniquingKeysWith: { first, _ in first })
        return books.compactMap { book in
            guard book.canUpdate ?? true, let source = byUrl[book.bookSourceUrl] else { return nil }
            return (book, source)
        }
    }

    public static func newChapters(old: Int?, new: Int?) -> Int {
        guard let old, let new else { return 0 }
        return max(new - old, 0)
    }

    public static func check(
        _ books: [ShelfBook], sources: [BookSource], httpClient: HTTPClient, concurrency: Int = 8
    ) -> AsyncStream<Outcome> {
        let targets = checkable(books, sources: sources)
        return AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: Outcome.self) { group in
                    var iterator = targets.makeIterator()
                    func addNext() {
                        guard let (book, source) = iterator.next() else { return }
                        group.addTask {
                            let chapters = try? await TocService.fetchChapterList(
                                source: source, tocURL: book.tocUrl, httpClient: httpClient
                            )
                            let count = chapters.map(\.count)
                            return Outcome(
                                bookUrl: book.bookUrl, chapterCount: count, lastChapterTitle: chapters?.last?.title,
                                newChapters: newChapters(old: book.totalChapterCount, new: count)
                            )
                        }
                    }
                    for _ in 0..<max(concurrency, 1) { addNext() }
                    while let outcome = await group.next() {
                        continuation.yield(outcome)
                        if Task.isCancelled { break }
                        addNext()
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// When the shelf checks for updates by itself: once per app launch (when 打开 App 时自动检查更新
/// is on), and on pull-to-refresh -- but not again if a check finished only moments ago.
public enum ShelfAutoUpdatePolicy {
    public static let enabledKey = "shelf.autoRefreshOnLaunch"
    public static let minimumInterval: TimeInterval = 5 * 60

    public static func shouldCheck(lastCheck: Date?, now: Date = Date(), minimumInterval: TimeInterval = minimumInterval) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= minimumInterval
    }

    /// The short note shown after an automatic check.
    public static func summary(checked: Int, updatedBooks: Int, newChapters: Int, failed: Int) -> String {
        var text = updatedBooks > 0 ? "\(updatedBooks) 本书有更新，共 \(newChapters) 章新内容" : "检查了 \(checked) 本书，没有新章节"
        if failed > 0 { text += "（\(failed) 本没连上书源）" }
        return text
    }
}
