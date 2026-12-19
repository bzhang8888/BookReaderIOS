import XCTest
@testable import WebBookOrchestrator

final class TocDisplayHelpersTests: XCTestCase {
    // MARK: - ChapterWordCount

    func testExtractsWordCountFromUpdateInfo() {
        let r1 = ChapterWordCount.extract(fromInfo: "2024-01-01 3256字")
        XCTAssertEqual(r1.wordCount, "3256字")
        XCTAssertEqual(r1.remainingInfo, "2024-01-01")

        let r2 = ChapterWordCount.extract(fromInfo: "字数：1.2万字")
        XCTAssertEqual(r2.wordCount, "1.2万字")
        XCTAssertNil(r2.remainingInfo)

        let r3 = ChapterWordCount.extract(fromInfo: "2小时前更新")
        XCTAssertNil(r3.wordCount)
        XCTAssertEqual(r3.remainingInfo, "2小时前更新")

        XCTAssertNil(ChapterWordCount.extract(fromInfo: nil).wordCount)
    }

    func testFormatsLikeLegado() {
        XCTAssertEqual(ChapterWordCount.format(characterCount: 0), "")
        XCTAssertEqual(ChapterWordCount.format(characterCount: 850), "850字")
        XCTAssertEqual(ChapterWordCount.format(characterCount: 10_000), "10000字")
        XCTAssertEqual(ChapterWordCount.format(characterCount: 12_345), "1.2万字")
        XCTAssertEqual(ChapterWordCount.format(characterCount: 20_000), "2万字")
        XCTAssertEqual(ChapterWordCount.format(characterCount: 1_049_000), "104.9万字")
    }

    // MARK: - TocVolumeGrouping

    func testOwningVolumes() {
        let isVolume = [false, true, false, false, true, false]
        XCTAssertEqual(TocVolumeGrouping.owningVolumes(isVolume: isVolume), [nil, 1, 1, 1, 4, 4])
    }

    func testCollapsingHidesOnlyThatVolumesChapters() {
        let isVolume = [false, true, false, false, true, false]
        XCTAssertEqual(TocVolumeGrouping.visiblePositions(isVolume: isVolume, collapsed: []), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(TocVolumeGrouping.visiblePositions(isVolume: isVolume, collapsed: [1]), [0, 1, 4, 5])
        XCTAssertEqual(TocVolumeGrouping.visiblePositions(isVolume: isVolume, collapsed: [1, 4]), [0, 1, 4])
        XCTAssertTrue(TocVolumeGrouping.hasVolumes(isVolume))
        XCTAssertFalse(TocVolumeGrouping.hasVolumes([false, false]))
    }

    // MARK: - LongChapterSplitter

    private func paragraphs(_ count: Int, length: Int) -> String {
        (1...count).map { String(repeating: "\($0 % 10)", count: length) }.joined(separator: "\n")
    }

    func testShortChaptersAreUntouched() {
        let chapters = [TxtChapterSplitter.Chapter(title: "一", text: paragraphs(3, length: 100))]
        XCTAssertEqual(LongChapterSplitter.split(chapters, maxLength: 1_000, pieceLength: 500), chapters)
    }

    func testLongChapterIsCutAtLineBreaksWithNumberedTitles() {
        let text = paragraphs(30, length: 99)  // 30 paragraphs x 100 chars incl. newline
        let result = LongChapterSplitter.split(
            [TxtChapterSplitter.Chapter(title: "第一章", text: text), TxtChapterSplitter.Chapter(title: "第二章", text: "短")],
            maxLength: 1_000, pieceLength: 1_000
        )
        XCTAssertEqual(result.map(\.title), ["第一章(1)", "第一章(2)", "第一章(3)", "第二章"])
        // No paragraph split mid-way: rejoining the pieces gives back the original text.
        XCTAssertEqual(result.prefix(3).map(\.text).joined(separator: "\n"), text)
        XCTAssertTrue(result.prefix(3).allSatisfy { $0.text.split(separator: "\n").allSatisfy { $0.count == 99 } })
    }

    func testTinyTrailingFragmentIsFoldedIntoThePreviousPiece() {
        let text = paragraphs(10, length: 99) + "\n尾"
        let pieces = LongChapterSplitter.cut(text, pieceLength: 500)
        XCTAssertEqual(pieces.count, 2)
        XCTAssertTrue(pieces[1].hasSuffix("尾"))
    }
}
