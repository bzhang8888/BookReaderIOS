import Foundation
import BookSourceModel

/// Candidate order on the change-source picker -- Legado's `ChangeBookSourceViewModel` comparator
/// (book score, then source score, then original order) with this app's real fetched chapter count
/// slotted in before the original order: the user's own votes always win, and among sources they
/// haven't voted on, the most complete one comes first.
public enum ChangeSourceRanking {
    public struct Candidate: Equatable {
        public var key: String
        public var bookScore: Int
        public var sourceScore: Int
        public var chapterCount: Int?

        public init(key: String, bookScore: Int = 0, sourceScore: Int = 0, chapterCount: Int? = nil) {
            self.key = key
            self.bookScore = bookScore
            self.sourceScore = sourceScore
            self.chapterCount = chapterCount
        }
    }

    /// Returns candidate keys in display order. Candidates without a known chapter count sort after
    /// those with one at the same score level (never as if they had zero chapters).
    public static func order(_ candidates: [Candidate]) -> [String] {
        candidates.enumerated().sorted { lhs, rhs in
            let l = lhs.element, r = rhs.element
            if l.bookScore != r.bookScore { return l.bookScore > r.bookScore }
            if l.sourceScore != r.sourceScore { return l.sourceScore > r.sourceScore }
            switch (l.chapterCount, r.chapterCount) {
            case let (a?, b?) where a != b: return a > b
            case (.some, nil): return true
            case (nil, .some): return false
            default: return lhs.offset < rhs.offset
            }
        }.map(\.element.key)
    }
}

/// In-memory, time-limited cache for change-source search results, so reopening 换源 for the same
/// book a minute later shows the previous results instantly instead of searching every enabled
/// source again (Legado keeps these in its `searchBooks` table for the same reason). Not
/// persisted: results go stale and a fresh launch should search fresh.
public final class ExpiringCache<Value>: @unchecked Sendable {
    private struct Entry {
        var value: Value
        var storedAt: Date
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    public let lifetime: TimeInterval
    private let now: () -> Date

    public init(lifetime: TimeInterval, now: @escaping () -> Date = Date.init) {
        self.lifetime = lifetime
        self.now = now
    }

    /// The cached value and when it was stored, or nil if absent or expired.
    public func value(for key: String) -> (value: Value, storedAt: Date)? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else { return nil }
        guard now().timeIntervalSince(entry.storedAt) < lifetime else {
            entries.removeValue(forKey: key)
            return nil
        }
        return (entry.value, entry.storedAt)
    }

    public func store(_ value: Value, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        entries[key] = Entry(value: value, storedAt: now())
    }

    public func remove(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeValue(forKey: key)
    }
}

/// 换源 results kept per book: what's been found and which sources were already asked. Keyed by the
/// book alone (not by the source it's on now), so after switching to one of the results the next
/// 换源 shows the same list straight away -- the source just left included -- and a search that was
/// interrupted (a result picked before every source answered) carries on with the sources it
/// hadn't reached instead of starting over.
public struct ChangeSourceSearchState {
    public var groups: [GroupedSearchResult]
    public var searchedSourceUrls: Set<String>

    public init(groups: [GroupedSearchResult] = [], searchedSourceUrls: Set<String> = []) {
        self.groups = groups
        self.searchedSourceUrls = searchedSourceUrls
    }

    /// One book (cleaned name and author, like search merging) of one kind (text / audio / manga).
    public static func key(name: String, author: String?, sourceType: Int) -> String {
        "\(sourceType)|" + GroupedSearchResult.groupKey(name: name, author: author)
    }

    /// The sources still to ask, in the given order.
    public func remaining(_ candidates: [BookSource]) -> [BookSource] {
        candidates.filter { !searchedSourceUrls.contains($0.bookSourceUrl) }
    }

    public mutating func record(_ results: [SearchResult], from sourceUrl: String) {
        groups = SearchResultGrouper.merge(results, into: groups)
        searchedSourceUrls.insert(sourceUrl)
    }

    /// The list to show for a book currently read on `sourceUrl`: that source's own entries left
    /// out (and any book only it had).
    public static func hiding(sourceUrl: String, in groups: [GroupedSearchResult]) -> [GroupedSearchResult] {
        groups.compactMap { group in
            var group = group
            group.entries.removeAll { $0.bookSourceUrl == sourceUrl }
            return group.entries.isEmpty ? nil : group
        }
    }
}
