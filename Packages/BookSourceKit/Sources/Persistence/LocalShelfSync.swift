import Foundation

/// Local books (imported TXT / EPUB / PDF) live on the shelf too -- one `ShelfBook` per
/// `LocalBook`, addressed `local://<id>` and filed under 「本地」 by default -- so grouping,
/// sorting, pinning and batch actions work for them like for any other book. The local book's
/// own text stays in `LocalBookStore`; the shelf entry is only its place on the shelf.
public extension ShelfBook {
    static let localPrefix = "local://"
    static let localSourceUrl = "local"
    static let localGroup = "本地"

    var isLocal: Bool { bookUrl.hasPrefix(Self.localPrefix) }

    /// The `LocalBook.id` behind a local shelf entry.
    var localBookId: String? {
        isLocal ? String(bookUrl.dropFirst(Self.localPrefix.count)) : nil
    }

    static func localBookUrl(id: String) -> String { localPrefix + id }

    /// A new shelf entry for a local book (progress copied over, 「本地」 group).
    static func forLocalBook(_ book: LocalBook) -> ShelfBook {
        ShelfBook(
            bookSourceUrl: localSourceUrl, bookUrl: localBookUrl(id: book.id), name: book.title, tocUrl: "",
            lastChapterTitle: book.chapters.last?.title, addedAt: book.addedAt, groups: [localGroup],
            lastReadChapterIndex: book.lastReadChapterIndex,
            lastReadChapterTitle: book.lastReadChapterIndex.flatMap { book.chapters.indices.contains($0) ? book.chapters[$0].title : nil },
            lastReadCharacterOffset: book.lastReadCharacterOffset ?? 0, lastReadAt: book.lastReadAt,
            totalChapterCount: book.chapters.count
        )
    }
}

public enum LocalShelfSync {
    public struct Plan: Equatable {
        /// New shelf entries for local books not on the shelf yet.
        public var add: [ShelfBook]
        /// Local shelf entries whose book was deleted.
        public var remove: [String]
        /// Local shelf entries whose book changed (title, chapter count, newer progress).
        public var update: [ShelfBook]

        public var isEmpty: Bool { add.isEmpty && remove.isEmpty && update.isEmpty }
    }

    public static func plan(shelf: [ShelfBook], local: [LocalBook]) -> Plan {
        let localById = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let onShelf = Dictionary(
            shelf.filter(\.isLocal).compactMap { entry in entry.localBookId.map { ($0, entry) } },
            uniquingKeysWith: { first, _ in first }
        )
        let add = local.filter { onShelf[$0.id] == nil }.map(ShelfBook.forLocalBook)
        let remove = onShelf.filter { localById[$0.key] == nil }.map(\.value.bookUrl).sorted()
        var update: [ShelfBook] = []
        for (id, entry) in onShelf {
            guard let book = localById[id] else { continue }
            var changed = entry
            changed.name = book.title
            changed.totalChapterCount = book.chapters.count
            changed.lastChapterTitle = book.chapters.last?.title
            // Progress made in the local reader before this entry existed (or on an old version).
            if let read = book.lastReadAt, read > (entry.lastReadAt ?? .distantPast) {
                changed.lastReadAt = read
                changed.lastReadChapterIndex = book.lastReadChapterIndex
                changed.lastReadCharacterOffset = book.lastReadCharacterOffset ?? 0
                changed.lastReadChapterTitle = book.lastReadChapterIndex.flatMap {
                    book.chapters.indices.contains($0) ? book.chapters[$0].title : nil
                }
            }
            if changed != entry { update.append(changed) }
        }
        return Plan(add: add, remove: remove, update: update.sorted { $0.bookUrl < $1.bookUrl })
    }
}
