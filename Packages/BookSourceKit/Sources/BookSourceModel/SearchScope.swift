import Foundation

/// Which book sources a search runs against -- Legado's `SearchScope`: every enabled source, the
/// sources in one or more groups, or a hand-picked list of sources. The reference reading app shows
/// the same choice as its 「全部书源 / 指定书源」 chips above the search box.
public enum SearchScope: Codable, Equatable, Sendable {
    case all
    /// Sources whose `bookSourceGroup` contains any of these group names.
    case groups([String])
    /// Sources picked one by one, by `bookSourceUrl`.
    case sources([String])

    public var isAll: Bool {
        if case .all = self { return true }
        return false
    }

    /// The enabled sources this scope covers, in their original order. Like Legado, a scope that
    /// no longer matches anything (its group was emptied or its sources deleted/disabled) falls
    /// back to every enabled source rather than searching nothing.
    public func resolve(_ enabled: [BookSource]) -> [BookSource] {
        let picked: [BookSource]
        switch self {
        case .all:
            return enabled
        case .groups(let names):
            let wanted = Set(names)
            picked = enabled.filter { !wanted.isDisjoint(with: Self.groupNames(of: $0)) }
        case .sources(let urls):
            let wanted = Set(urls)
            picked = enabled.filter { wanted.contains($0.bookSourceUrl) }
        }
        return picked.isEmpty ? enabled : picked
    }

    /// Whether `resolve` would have to fall back to all sources.
    public func isEmpty(in enabled: [BookSource]) -> Bool {
        switch self {
        case .all:
            return false
        case .groups(let names):
            let wanted = Set(names)
            return !enabled.contains { !wanted.isDisjoint(with: Self.groupNames(of: $0)) }
        case .sources(let urls):
            let wanted = Set(urls)
            return !enabled.contains { wanted.contains($0.bookSourceUrl) }
        }
    }

    /// Short label for the chip: "全部书源", "分组A、分组B", "书源名 +2".
    public func displayName(in sources: [BookSource]) -> String {
        switch self {
        case .all:
            return "全部书源"
        case .groups(let names):
            return names.isEmpty ? "全部书源" : names.joined(separator: "、")
        case .sources(let urls):
            guard let first = urls.first else { return "全部书源" }
            let name = sources.first { $0.bookSourceUrl == first }?.bookSourceName ?? first
            return urls.count > 1 ? "\(name) +\(urls.count - 1)" : name
        }
    }

    /// A source's groups -- Legado lets `bookSourceGroup` hold several, separated by commas or
    /// semicolons.
    public static func groupNames(of source: BookSource) -> Set<String> {
        let raw = source.bookSourceGroup ?? ""
        return Set(
            raw.split(whereSeparator: { ",;，；".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
    }

    /// Every group name used by these sources, sorted.
    public static func allGroupNames(in sources: [BookSource]) -> [String] {
        Array(sources.reduce(into: Set<String>()) { $0.formUnion(groupNames(of: $1)) }).sorted()
    }

    // MARK: - Persistence (a JSON string, for `@AppStorage`)

    public var storageString: String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    public init(storageString: String) {
        if let data = storageString.data(using: .utf8),
           let scope = try? JSONDecoder().decode(SearchScope.self, from: data) {
            self = scope
        } else {
            self = .all
        }
    }
}

/// Legado's 精准搜索 (`PreferKey.precisionSearch`): only keep results whose name, author or kind
/// actually contains the keyword, dropping the loosely-related titles many sources return.
public enum PrecisionSearchFilter {
    public static func keeps(name: String, author: String?, kind: String?, keyword: String) -> Bool {
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return true }
        return name.contains(key) || (author?.contains(key) ?? false) || (kind?.contains(key) ?? false)
    }
}
