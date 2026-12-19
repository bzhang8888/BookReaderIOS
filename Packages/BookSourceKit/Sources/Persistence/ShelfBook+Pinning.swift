import Foundation

extension Array where Element == ShelfBook {
    /// Moves every pinned book (`pinnedAt != nil`) to the front, most-recently-pinned first, and
    /// keeps everything else in exactly the order it already had -- so the caller applies whatever
    /// normal shelf sort is selected first, then calls this, and pinning always wins regardless of
    /// that sort option. Lives here rather than in `ShelfView` so it's testable with `swift test`.
    public func pinnedFirst() -> [ShelfBook] {
        let pinned = filter { $0.pinnedAt != nil }
            .sorted { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
        let unpinned = filter { $0.pinnedAt == nil }
        return pinned + unpinned
    }
}
