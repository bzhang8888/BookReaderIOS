import Foundation

/// Reading position for one local book, kept apart from the book's text -- see `LocalBookStore`.
struct LocalBookProgress: Codable, Equatable, Sendable {
    var chapterIndex: Int
    var characterOffset: Int
    var lastReadAt: Date
}

public actor LocalBookStore {
    private let store: JSONFileStore<[LocalBook]>
    /// Reading progress lives in its own small file. `local_books.json` holds every local book's
    /// full text (easily several MB), and progress is saved on every page turn -- writing progress
    /// into that file meant decoding, re-encoding and rewriting the whole library each time, getting
    /// slower with every book imported. Progress written here overrides whatever position the main
    /// file still carries (which, for books read before this split existed, is the only record).
    private let progressStore: JSONFileStore<[String: LocalBookProgress]>

    public init(fileURL: URL) {
        self.store = JSONFileStore(fileURL: fileURL)
        let progressName = fileURL.deletingPathExtension().lastPathComponent + "_progress.json"
        self.progressStore = JSONFileStore(fileURL: fileURL.deletingLastPathComponent().appendingPathComponent(progressName))
    }

    public func all() async throws -> [LocalBook] {
        let books = try await store.load() ?? []
        let progress = (try? await progressStore.load()) ?? [:]
        guard !progress.isEmpty else { return books }
        return books.map { book in
            guard let saved = progress[book.id] else { return book }
            var merged = book
            merged.lastReadChapterIndex = saved.chapterIndex
            merged.lastReadCharacterOffset = saved.characterOffset
            merged.lastReadAt = saved.lastReadAt
            return merged
        }
    }

    @discardableResult
    public func add(_ book: LocalBook) async throws -> [LocalBook] {
        var books = try await all()
        books.append(book)
        try await store.save(books)
        return books
    }

    public func remove(id: String) async throws {
        var books = try await all()
        books.removeAll { $0.id == id }
        try await store.save(books)
        try await removeProgress(id: id)
    }

    /// Replaces an existing local book's title/chapters in place, preserving its `id` -- and so any
    /// bookmarks/reading-progress state keyed off that id -- rather than `add`'s always-append
    /// behavior, which used to produce a second, fully duplicate entry (with orphaned bookmarks
    /// pointing at the now-abandoned original) every time the same file was re-imported. Reading
    /// progress resets: a re-split file can shift chapter boundaries, so a stale
    /// `lastReadChapterIndex` would silently point at the wrong chapter rather than visibly (but
    /// correctly) starting over. A no-op if `id` isn't actually on the shelf.
    public func replaceContent(id: String, title: String, chapters: [LocalChapter]) async throws {
        var books = try await all()
        guard let idx = books.firstIndex(where: { $0.id == id }) else { return }
        books[idx].title = title
        books[idx].chapters = chapters
        books[idx].lastReadChapterIndex = nil
        books[idx].lastReadCharacterOffset = nil
        books[idx].lastReadAt = nil
        try await store.save(books)
        try await removeProgress(id: id)
    }

    /// `characterOffset` defaults to 0 (start of chapter) rather than being required -- most call
    /// sites are a plain chapter change, where 0 is exactly right; only the periodic/`onDisappear`
    /// position-save calls pass a real mid-chapter value. Touches only the small progress file,
    /// never the book text file. An id that isn't in the library just leaves an entry `all()`
    /// never surfaces.
    public func updateProgress(id: String, chapterIndex: Int, characterOffset: Int = 0) async throws {
        var progress = (try? await progressStore.load()) ?? [:]
        progress[id] = LocalBookProgress(chapterIndex: chapterIndex, characterOffset: characterOffset, lastReadAt: Date())
        try await progressStore.save(progress)
    }

    private func removeProgress(id: String) async throws {
        var progress = (try? await progressStore.load()) ?? [:]
        guard progress.removeValue(forKey: id) != nil else { return }
        try await progressStore.save(progress)
    }
}
