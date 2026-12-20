import Foundation

/// Picking one source out of hundreds (发现页的书源选择): filter by name / address and group,
/// plus a short "最近用过" list.
public enum SourcePicking {
    public static func filter(_ sources: [BookSource], keyword: String, group: String?) -> [BookSource] {
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        return sources.filter { source in
            if let group, !BookSourceGroups.names(source.bookSourceGroup).contains(group) { return false }
            guard !key.isEmpty else { return true }
            return source.bookSourceName.localizedCaseInsensitiveContains(key)
                || source.bookSourceUrl.localizedCaseInsensitiveContains(key)
                || (source.bookSourceGroup?.localizedCaseInsensitiveContains(key) ?? false)
        }
    }

    /// The remembered recent sources that still exist, most recent first.
    public static func recents(_ urls: [String], in sources: [BookSource]) -> [BookSource] {
        let byUrl = Dictionary(sources.map { ($0.bookSourceUrl, $0) }, uniquingKeysWith: { first, _ in first })
        return urls.compactMap { byUrl[$0] }
    }

    /// `url` moved to the front of the recent list, without duplicates, at most `limit` long.
    public static func remembering(_ url: String, in recents: [String], limit: Int = 8) -> [String] {
        Array(([url] + recents.filter { $0 != url }).prefix(max(limit, 1)))
    }

    /// Stored as one string for `@AppStorage`.
    public static func encode(_ urls: [String]) -> String { urls.joined(separator: "\n") }

    public static func decode(_ raw: String) -> [String] {
        raw.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }
}
