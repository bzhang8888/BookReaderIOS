import XCTest
@testable import BookSourceModel

final class OfficialSourceSyncTests: XCTestCase {
    private func source(_ url: String, _ name: String = "源", group: String? = nil, search: String? = nil, enabled: Bool = true, order: Int = 0) -> BookSource {
        var s = BookSource(bookSourceUrl: url, bookSourceName: name)
        s.bookSourceGroup = group
        s.searchUrl = search
        s.enabled = enabled
        s.customOrder = order
        return s
    }

    func testFirstSyncAddsEverythingAfterTheUsersOwnSources() {
        let mine = source("https://mine", order: 5)
        let r = OfficialSourceSync.merge(
            existing: [mine], official: [source("https://a"), source("https://b")],
            previousOfficial: [], dismissed: [], includeAdult: true
        )
        XCTAssertEqual(r.sources.map(\.bookSourceUrl), ["https://mine", "https://a", "https://b"])
        XCTAssertEqual(r.sources.map(\.customOrder), [5, 6, 7])
        XCTAssertEqual(r.inserted, 2)
        XCTAssertEqual(r.officialURLs, ["https://a", "https://b"])
    }

    func testUpdateKeepsUsersSwitchAndOrderAndDropsRetiredSources() {
        let existing = [source("https://a", search: "old", enabled: false, order: 9), source("https://gone", order: 1), source("https://mine", order: 2)]
        let r = OfficialSourceSync.merge(
            existing: existing, official: [source("https://a", search: "new"), source("https://c")],
            previousOfficial: ["https://a", "https://gone"], dismissed: [], includeAdult: true
        )
        XCTAssertEqual(r.sources.map(\.bookSourceUrl), ["https://a", "https://mine", "https://c"])
        let a = r.sources[0]
        XCTAssertEqual(a.searchUrl, "new")
        XCTAssertFalse(a.enabled)
        XCTAssertEqual(a.customOrder, 9)
        XCTAssertEqual(r.updated, 1)
        XCTAssertEqual(r.removed, 1)
        XCTAssertEqual(r.inserted, 1)
    }

    func testSourceTheUserDeletedIsNotBroughtBack() {
        // "https://b" was official last time and the user has since deleted it.
        let r = OfficialSourceSync.merge(
            existing: [source("https://a")], official: [source("https://a"), source("https://b")],
            previousOfficial: ["https://a", "https://b"], dismissed: [], includeAdult: true
        )
        XCTAssertEqual(r.sources.map(\.bookSourceUrl), ["https://a"])
        XCTAssertEqual(r.dismissedURLs, ["https://b"])
        let again = OfficialSourceSync.merge(
            existing: r.sources, official: [source("https://a"), source("https://b")],
            previousOfficial: r.officialURLs, dismissed: r.dismissedURLs, includeAdult: true
        )
        XCTAssertEqual(again.sources.map(\.bookSourceUrl), ["https://a"])
        XCTAssertEqual(again.inserted, 0)
    }

    func testAdultSourcesFollowTheSwitch() {
        let official = [source("https://a"), source("https://x", "🔞某站"), source("https://y", "站", group: "🔞")]
        let without = OfficialSourceSync.merge(existing: [], official: official, previousOfficial: [], dismissed: [], includeAdult: false)
        XCTAssertEqual(without.sources.map(\.bookSourceUrl), ["https://a"])
        let with = OfficialSourceSync.merge(existing: without.sources, official: official, previousOfficial: without.officialURLs, dismissed: without.dismissedURLs, includeAdult: true)
        XCTAssertEqual(with.sources.count, 3)
        let offAgain = OfficialSourceSync.merge(existing: with.sources, official: official, previousOfficial: with.officialURLs, dismissed: with.dismissedURLs, includeAdult: false)
        XCTAssertEqual(offAgain.sources.map(\.bookSourceUrl), ["https://a"])
        XCTAssertEqual(offAgain.removed, 2)
    }

    func testUnchangedListReportsNoUpdates() {
        let official = [source("https://a", search: "s")]
        let first = OfficialSourceSync.merge(existing: [], official: official, previousOfficial: [], dismissed: [], includeAdult: true)
        let second = OfficialSourceSync.merge(existing: first.sources, official: official, previousOfficial: first.officialURLs, dismissed: [], includeAdult: true)
        XCTAssertEqual(second.updated, 0)
        XCTAssertEqual(second.inserted, 0)
        XCTAssertEqual(second.removed, 0)
    }

    func testAutoCheckInterval() {
        let now = Date()
        XCTAssertTrue(OfficialSourceSync.shouldAutoCheck(lastCheck: nil, now: now))
        XCTAssertFalse(OfficialSourceSync.shouldAutoCheck(lastCheck: now.addingTimeInterval(-60), now: now))
        XCTAssertTrue(OfficialSourceSync.shouldAutoCheck(lastCheck: now.addingTimeInterval(-7 * 3600), now: now))
    }
}
