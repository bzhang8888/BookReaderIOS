import Foundation

/// 书架排序 -- Legado's `bookshelfSort` options: 按阅读时间 / 按更新时间 / 按书名 / 手动排序 /
/// 综合排序 / 按作者, plus 加入时间. Pinned books always come first whatever the option
/// (`pinnedFirst`).
public enum ShelfSort: String, CaseIterable, Identifiable, Sendable {
    case recentlyRead, recentlyUpdated, smart, name, author, recentlyAdded, manual

    public var id: String { rawValue }

    public init(stored: String) {
        self = ShelfSort(rawValue: stored) ?? .recentlyRead
    }

    public var displayName: String {
        switch self {
        case .recentlyRead: return "最近阅读"
        case .recentlyUpdated: return "最近更新"
        case .smart: return "综合（阅读或更新，取较新的）"
        case .name: return "书名"
        case .author: return "作者"
        case .recentlyAdded: return "加入时间"
        case .manual: return "手动排序"
        }
    }

    public func sorted(_ books: [ShelfBook]) -> [ShelfBook] {
        func read(_ b: ShelfBook) -> Date { b.lastReadAt ?? b.addedAt }
        func updated(_ b: ShelfBook) -> Date { b.latestChapterAt ?? b.addedAt }
        func title(_ b: ShelfBook) -> String { b.customName ?? b.name }
        func byTitle(_ a: ShelfBook, _ b: ShelfBook) -> Bool {
            title(a).localizedStandardCompare(title(b)) == .orderedAscending
        }
        let ordered: [ShelfBook]
        switch self {
        case .recentlyRead:
            ordered = books.sorted { read($0) > read($1) }
        case .recentlyUpdated:
            ordered = books.sorted { updated($0) != updated($1) ? updated($0) > updated($1) : read($0) > read($1) }
        case .smart:
            ordered = books.sorted { max(read($0), updated($0)) > max(read($1), updated($1)) }
        case .name:
            ordered = books.sorted(by: byTitle)
        case .author:
            ordered = books.sorted { a, b in
                let x = a.customAuthor ?? a.author ?? "", y = b.customAuthor ?? b.author ?? ""
                if x.isEmpty != y.isEmpty { return !x.isEmpty }  // books without an author last
                let order = x.localizedStandardCompare(y)
                return order == .orderedSame ? byTitle(a, b) : order == .orderedAscending
            }
        case .recentlyAdded:
            ordered = books.sorted { $0.addedAt > $1.addedAt }
        case .manual:
            ordered = books.sorted { a, b in
                switch (a.order, b.order) {
                case let (x?, y?): return x != y ? x < y : a.addedAt > b.addedAt
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return a.addedAt > b.addedAt
                }
            }
        }
        return ordered.pinnedFirst()
    }

    /// 手动排序 after dragging within `visible` (a filtered view of `all`, e.g. one group tab):
    /// the dragged books take their new order, and the books not shown keep their places. Returns
    /// the whole shelf order as book URLs.
    public static func reorder(all: [String], visible: [String], from source: IndexSet, to destination: Int) -> [String] {
        var moved = visible
        let items = source.sorted().map { moved[$0] }
        let insertAt = destination - source.filter { $0 < destination }.count
        for index in source.sorted(by: >) { moved.remove(at: index) }
        moved.insert(contentsOf: items, at: max(0, min(insertAt, moved.count)))
        // Put the visible books back into the slots visible books occupied, in their new order.
        let visibleSet = Set(visible)
        var iterator = moved.makeIterator()
        return all.map { url in visibleSet.contains(url) ? (iterator.next() ?? url) : url }
    }
}
