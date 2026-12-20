import Foundation
import BookSourceModel

/// Persisted collection of imported 书源. Importing is upsert-by-`bookSourceUrl` (the source's
/// own primary key), matching how real book-source files get re-imported/updated in practice —
/// re-importing the same file (e.g. after the maintainer fixes a rule) should update in place,
/// not duplicate.
public actor BookSourceStore {
    private let store: JSONFileStore<[BookSource]>

    public init(fileURL: URL) {
        self.store = JSONFileStore(fileURL: fileURL)
    }

    public func all() async throws -> [BookSource] {
        try await store.load() ?? []
    }

    public func enabled() async throws -> [BookSource] {
        try await all().filter(\.enabled)
    }

    /// Imports (inserting or updating by `bookSourceUrl`) a batch of sources, as decoded from one
    /// real-world book-source JSON file (which is usually an array of many sources).
    /// Returns (inserted, updated) counts.
    @discardableResult
    public func importSources(_ newSources: [BookSource]) async throws -> (inserted: Int, updated: Int) {
        var existing = try await all()
        var indexByUrl: [String: Int] = [:]
        for (i, source) in existing.enumerated() { indexByUrl[source.bookSourceUrl] = i }

        var inserted = 0
        var updated = 0
        for source in newSources {
            if let idx = indexByUrl[source.bookSourceUrl] {
                existing[idx] = source
                updated += 1
            } else {
                indexByUrl[source.bookSourceUrl] = existing.count
                existing.append(source)
                inserted += 1
            }
        }
        try await store.save(existing)
        return (inserted, updated)
    }

    public func setEnabled(bookSourceUrl: String, enabled: Bool) async throws {
        var sources = try await all()
        guard let idx = sources.firstIndex(where: { $0.bookSourceUrl == bookSourceUrl }) else { return }
        sources[idx].enabled = enabled
        try await store.save(sources)
    }

    /// Bulk enable/disable every source at once -- e.g. "disable all, then turn back on just the
    /// ones you actually use" is a much faster workflow than tapping through a hundred rows.
    public func setAllEnabled(_ enabled: Bool) async throws {
        var sources = try await all()
        for i in sources.indices { sources[i].enabled = enabled }
        try await store.save(sources)
    }

    /// Batch group reassignment, keyed by `bookSourceUrl` -- see `ShelfStore.setGroups`'s matching
    /// doc comment for why the value is `String??` (present-but-nil vs. absent-from-the-dictionary
    /// aren't the same thing: only URLs that are actual keys get touched at all, and a present `nil`
    /// value clears that source's group rather than leaving it alone). Used by
    /// `SourceGroupManagementView` to rename/delete a group across every source in it in one write.
    public func setGroups(_ groups: [String: String?]) async throws {
        var sources = try await all()
        for idx in sources.indices {
            if let newGroup = groups[sources[idx].bookSourceUrl] {
                sources[idx].bookSourceGroup = newGroup
            }
        }
        try await store.save(sources)
    }

    /// Merges the latest 官方书源 list in (see `OfficialSourceSync.merge`) and saves the result
    /// in one write.
    public func applyOfficialSources(
        _ official: [BookSource], previousOfficial: Set<String>, dismissed: Set<String>, includeAdult: Bool
    ) async throws -> OfficialSourceSync.Result {
        let result = OfficialSourceSync.merge(
            existing: try await all(), official: official,
            previousOfficial: previousOfficial, dismissed: dismissed, includeAdult: includeAdult
        )
        try await store.save(result.sources)
        return result
    }

    // MARK: - 书源管理 batch actions (one write each)

    public func setEnabled(_ urls: Set<String>, enabled: Bool) async throws {
        try await update(urls) { $0.enabled = enabled }
    }

    public func setExploreEnabled(_ urls: Set<String>, enabled: Bool) async throws {
        try await update(urls) { $0.enabledExplore = enabled }
    }

    public func addGroup(_ group: String, to urls: Set<String>) async throws {
        try await update(urls) { $0.bookSourceGroup = BookSourceGroups.adding(group, to: $0.bookSourceGroup) }
    }

    public func removeGroup(_ group: String, from urls: Set<String>) async throws {
        try await update(urls) { $0.bookSourceGroup = BookSourceGroups.removing(group, from: $0.bookSourceGroup) }
    }

    /// 置顶 / 置底 in the stored (手动) order.
    public func move(_ urls: Set<String>, toTop: Bool) async throws {
        let sources = try await all()
        try await store.save(BookSourceGroups.moving(urls, toTop: toTop, in: sources))
    }

    public func remove(_ urls: Set<String>) async throws {
        var sources = try await all()
        sources.removeAll { urls.contains($0.bookSourceUrl) }
        try await store.save(sources)
    }

    private func update(_ urls: Set<String>, _ change: (inout BookSource) -> Void) async throws {
        var sources = try await all()
        for index in sources.indices where urls.contains(sources[index].bookSourceUrl) {
            change(&sources[index])
        }
        try await store.save(sources)
    }

    public func remove(bookSourceUrl: String) async throws {
        var sources = try await all()
        sources.removeAll { $0.bookSourceUrl == bookSourceUrl }
        try await store.save(sources)
    }
}
