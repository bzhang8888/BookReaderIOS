import Foundation

/// The 拾光官方书源 subscription: where the list lives online, and how a fresh copy of it is
/// merged into the user's own sources so subscribers follow every update without reinstalling.
public enum OfficialSourceSync {
    /// Published by CI next to the IPA and apps.json on the `latest` release -- the same host the
    /// app already downloads updates from. The copy bundled in the app is the offline fallback.
    public static let remoteURL = "https://github.com/bzhang8888/BookReaderIOS/releases/download/latest/OfficialBookSources.json"

    /// Automatic checks run at most this often (seconds).
    public static let autoCheckInterval: TimeInterval = 6 * 60 * 60

    public static func shouldAutoCheck(lastCheck: Date?, now: Date = Date()) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= autoCheckInterval
    }

    /// Sources marked 🔞 in their name or group.
    public static func isAdult(_ source: BookSource) -> Bool {
        source.bookSourceName.contains("🔞") || (source.bookSourceGroup ?? "").contains("🔞")
    }

    public struct Result: Equatable {
        /// The user's whole source list after the merge.
        public var sources: [BookSource]
        public var inserted: Int
        public var updated: Int
        public var removed: Int
        /// URLs that now count as official (to pass back in as `previousOfficial` next time).
        public var officialURLs: Set<String>
        /// Official URLs the user deleted themselves; never re-added.
        public var dismissedURLs: Set<String>
    }

    /// Merges the latest official list into `existing`:
    /// - new official sources are added (at the end, in list order);
    /// - official sources the user already has get the new rules, keeping their own enabled
    ///   switch and sort order;
    /// - sources that were official last time but have been dropped from the list are removed
    ///   (they stopped working);
    /// - an official source the user deleted (official last time, gone from `existing` now) is
    ///   remembered in `dismissedURLs` and not brought back.
    /// The user's own non-official sources are never touched.
    public static func merge(
        existing: [BookSource], official: [BookSource],
        previousOfficial: Set<String>, dismissed: Set<String>, includeAdult: Bool
    ) -> Result {
        func key(_ url: String) -> String { url.trimmingCharacters(in: .whitespacesAndNewlines) }
        let existingKeys = Set(existing.map { key($0.bookSourceUrl) })
        var dismissedURLs = dismissed.union(previousOfficial.filter { !existingKeys.contains($0) })

        var latest: [String: BookSource] = [:]
        var order: [String] = []
        for source in official where includeAdult || !isAdult(source) {
            let k = key(source.bookSourceUrl)
            guard !k.isEmpty, latest[k] == nil else { continue }
            latest[k] = source
            order.append(k)
        }
        // A source the user deleted stays deleted, but only while it's still on the list.
        dismissedURLs.formIntersection(Set(order).union(previousOfficial))

        var result: [BookSource] = []
        var seen = Set<String>()
        var updated = 0
        var removed = 0
        for source in existing {
            let k = key(source.bookSourceUrl)
            if var fresh = latest[k] {
                fresh.enabled = source.enabled
                fresh.customOrder = source.customOrder
                if fresh != source { updated += 1 }
                result.append(fresh)
                seen.insert(k)
            } else if previousOfficial.contains(k) {
                removed += 1
            } else {
                result.append(source)
                seen.insert(k)
            }
        }
        var nextOrder = (existing.map(\.customOrder).max() ?? -1) + 1
        var inserted = 0
        for k in order where !seen.contains(k) && !dismissedURLs.contains(k) {
            var fresh = latest[k]!
            fresh.customOrder = nextOrder
            nextOrder += 1
            result.append(fresh)
            inserted += 1
        }
        let officialURLs = Set(order).subtracting(dismissedURLs)
        return Result(
            sources: result, inserted: inserted, updated: updated, removed: removed,
            officialURLs: officialURLs, dismissedURLs: dismissedURLs
        )
    }
}
