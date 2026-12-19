import Foundation

/// One tab of the shelf's group-filter bar -- Legado's bookshelf `TabLayout` (全部 / each group /
/// 未分组). Has a string form so the selected tab can live in `@AppStorage`.
public enum ShelfGroupTab: Hashable, Sendable {
    case all
    case ungrouped
    case group(String)

    public init(rawValue: String) {
        switch rawValue {
        case "ungrouped": self = .ungrouped
        case let raw where raw.hasPrefix("group:"): self = .group(String(raw.dropFirst("group:".count)))
        default: self = .all
        }
    }

    public var rawValue: String {
        switch self {
        case .all: return "all"
        case .ungrouped: return "ungrouped"
        case .group(let name): return "group:\(name)"
        }
    }

    public var displayName: String {
        switch self {
        case .all: return "全部"
        case .ungrouped: return "未分组"
        case .group(let name): return name
        }
    }
}

public enum ShelfGroupTabs {
    /// 全部, then every group (in use on a book, or registered ahead of time in `ShelfGroupStore`)
    /// sorted the same way the sectioned shelf sorts them, then 未分组 -- only when some book
    /// actually has no group, so the bar doesn't offer a tab that's always empty.
    public static func tabs(books: [ShelfBook], registeredGroups: [String]) -> [ShelfGroupTab] {
        var names = Set(registeredGroups.map(trim).filter { !$0.isEmpty })
        var hasUngrouped = false
        for book in books {
            let groups = book.groups.map(trim).filter { !$0.isEmpty }
            if groups.isEmpty { hasUngrouped = true }
            names.formUnion(groups)
        }
        let sorted = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return [.all] + sorted.map { .group($0) } + (hasUngrouped ? [.ungrouped] : [])
    }

    /// Keeps `books`' existing order (the caller's sort, pinned-first included).
    public static func filter(_ books: [ShelfBook], by tab: ShelfGroupTab) -> [ShelfBook] {
        switch tab {
        case .all:
            return books
        case .ungrouped:
            return books.filter { $0.groups.map(trim).allSatisfy(\.isEmpty) }
        case .group(let name):
            return books.filter { $0.groups.map(trim).contains(name) }
        }
    }

    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
}
