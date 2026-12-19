import Foundation
import BookSourceModel

/// Finds which book source a pasted book-detail URL belongs to, for "添加网址" -- same lookup
/// order as Legado's `BookshelfViewModel.addBookByUrl`:
/// 1. an enabled source whose `bookSourceUrl` is exactly the URL's scheme+host(+port) base;
/// 2. otherwise the first enabled source whose `bookUrlPattern` regex matches the *whole* URL.
/// Only text sources are considered -- a pasted URL is added to the text shelf.
public enum BookUrlSourceMatcher {
    /// Splits pasted text into candidate URLs: one per line, trimmed, blanks dropped, duplicates
    /// removed (keeping first-seen order) -- Legado's dialog also accepts several URLs, one per line.
    public static func urls(in pasted: String) -> [String] {
        var seen = Set<String>()
        return pasted.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// `"https://www.example.com/book/1"` → `"https://www.example.com"`; nil for anything that
    /// isn't an absolute http(s) URL. Mirrors Legado's `NetworkUtils.getBaseUrl`.
    public static func baseUrl(of url: String) -> String? {
        let lower = url.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return nil }
        let schemeEnd = url.range(of: "://")!.upperBound
        guard let slash = url[schemeEnd...].firstIndex(of: "/") else { return url }
        return String(url[..<slash])
    }

    public static func source(for url: String, in sources: [BookSource]) -> BookSource? {
        guard let base = baseUrl(of: url) else { return nil }
        let candidates = sources.filter { $0.enabled && $0.isTextSource }
        if let exact = candidates.first(where: { normalized($0.bookSourceUrl) == normalized(base) }) {
            return exact
        }
        for source in candidates {
            guard let pattern = source.bookUrlPattern?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !pattern.isEmpty, pattern.uppercased() != "NONE",
                  let regex = try? NSRegularExpression(pattern: "^(?:\(pattern))$") else { continue }
            if regex.firstMatch(in: url, range: NSRange(location: 0, length: (url as NSString).length)) != nil {
                return source
            }
        }
        return nil
    }

    /// Hosts compare case-insensitively and a trailing slash on `bookSourceUrl` (common in
    /// hand-written sources) shouldn't prevent a match.
    private static func normalized(_ url: String) -> String {
        var trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed
    }
}
