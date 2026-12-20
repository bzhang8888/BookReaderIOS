import XCTest
@testable import Persistence

final class TextAnnotationTests: XCTestCase {
    private let chapter = "第一段文字，猫在睡觉。\n第二段：猫醒了，猫在吃饭。\n第三段结束"

    private func annotation(_ text: String, at offset: Int, chapterIndex: Int = 0, note: String? = nil) -> TextAnnotation {
        TextAnnotation(
            bookKey: "https://book/1", bookTitle: "书", chapterIndex: chapterIndex, chapterTitle: "第\(chapterIndex + 1)章",
            startOffset: offset, text: text, note: note, createdAt: Date(timeIntervalSince1970: 0)
        )
    }

    func testFindsThePassageAtItsOffsetOrTheNearestCopy() {
        let ns = chapter as NSString
        let second = ns.range(of: "猫在吃饭")
        XCTAssertEqual(AnnotationAnchor.range(of: annotation("猫在吃饭", at: second.location), in: chapter), second)

        // The text moved a few characters (something got purified out earlier in the chapter).
        let shifted = "第一段，猫在睡觉。\n第二段：猫醒了，猫在吃饭。\n第三段结束"
        XCTAssertEqual(
            AnnotationAnchor.range(of: annotation("猫在吃饭", at: second.location), in: shifted),
            (shifted as NSString).range(of: "猫在吃饭")
        )

        // Of several copies, the one nearest the saved offset wins.
        let firstCat = ns.range(of: "猫").location
        let lastCat = ns.range(of: "猫", options: .backwards).location
        XCTAssertEqual(AnnotationAnchor.range(of: annotation("猫", at: lastCat - 1), in: chapter)?.location, lastCat)
        XCTAssertEqual(AnnotationAnchor.range(of: annotation("猫", at: firstCat + 1), in: chapter)?.location, firstCat)

        XCTAssertNil(AnnotationAnchor.range(of: annotation("狗", at: 3), in: chapter), "gone from the text")
        XCTAssertNil(AnnotationAnchor.range(of: annotation("", at: 3), in: chapter))
    }

    func testMarksAreClippedToEachPieceOfText() {
        let anchored = AnchoredAnnotation(annotation: annotation("x", at: 0), range: NSRange(location: 8, length: 10))
        // The piece ends inside the passage, the next piece starts inside it, a third misses it.
        XCTAssertEqual(AnnotationAnchor.marks([anchored], inPieceAt: 0, length: 12).map(\.range), [NSRange(location: 8, length: 4)])
        XCTAssertEqual(AnnotationAnchor.marks([anchored], inPieceAt: 12, length: 30).map(\.range), [NSRange(location: 0, length: 6)])
        XCTAssertTrue(AnnotationAnchor.marks([anchored], inPieceAt: 18, length: 5).isEmpty)
        let mark = AnnotationAnchor.marks([anchored], inPieceAt: 0, length: 30)[0]
        XCTAssertEqual(mark.style, .highlight)
        XCTAssertEqual(mark.color, .yellow)

        // The reader drops a paragraph's leading blanks before indenting it.
        XCTAssertEqual(mark.droppingLeading(0), mark)
        XCTAssertEqual(mark.droppingLeading(2)?.range, NSRange(location: 6, length: 10))
        XCTAssertEqual(mark.droppingLeading(12)?.range, NSRange(location: 0, length: 6))
        XCTAssertNil(mark.droppingLeading(18))
    }

    func testSelectionIsTrimmedOfBlanks() {
        let text = "开头　　要划的这句 \n下一段"
        let ns = text as NSString
        let raw = NSRange(location: 2, length: ns.range(of: "\n").location - 2 + 1)
        let trimmed = AnnotationAnchor.trimmedSelection(raw, in: text)
        XCTAssertEqual(trimmed?.text, "要划的这句")
        XCTAssertEqual(trimmed?.range, ns.range(of: "要划的这句"))
        XCTAssertNil(AnnotationAnchor.trimmedSelection(NSRange(location: 2, length: 2), in: text), "only blanks")
        XCTAssertNil(AnnotationAnchor.trimmedSelection(NSRange(location: 0, length: 99), in: text), "out of range")
    }

    func testSearchAndReadingOrder() {
        let a = annotation("猫在睡觉", at: 6, note: "可爱")
        let b = annotation("第三段", at: 2, chapterIndex: 1)
        let c = annotation("第一段", at: 0)
        XCTAssertTrue(a.matches(keyword: "可爱"))
        XCTAssertTrue(b.matches(keyword: "第2章"))
        XCTAssertFalse(c.matches(keyword: "狗"))
        XCTAssertTrue(c.matches(keyword: "  "))
        XCTAssertEqual([a, b, c].sorted(by: TextAnnotation.readingOrder).map(\.text), ["第一段", "猫在睡觉", "第三段"])
        XCTAssertTrue(a.hasNote)
        XCTAssertFalse(annotation("x", at: 0, note: "  ").hasNote)
    }

    func testMarkdownExport() {
        let items = [
            annotation("第三段", at: 2, chapterIndex: 1),
            annotation("猫在睡觉", at: 6, note: "可爱"),
            annotation("第一段", at: 0),
        ]
        let markdown = AnnotationExporter.markdown(bookTitle: "书", author: "某人", items)
        XCTAssertEqual(markdown, """
        # 书 · 某人

        共 3 条划线

        ## 第1章

        > 第一段

        > 猫在睡觉

        笔记：可爱

        ## 第2章

        > 第三段

        """)
    }

    func testStoreSavesRemovesAndMergesByLastEdit() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("annotations-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = TextAnnotationStore(fileURL: url)
        var first = annotation("第二段", at: 12)
        try await store.save(first)
        try await store.save(annotation("第一段", at: 0))
        try await store.save(TextAnnotation(bookKey: "other", bookTitle: "别的书", chapterIndex: 0, chapterTitle: "", startOffset: 0, text: "x"))
        var mine = try await store.annotations(bookKey: "https://book/1")
        XCTAssertEqual(mine.map(\.text), ["第一段", "第二段"])

        first.note = "改过"
        first.updatedAt = Date(timeIntervalSince1970: 100)
        try await store.save(first)
        mine = try await store.annotations(bookKey: "https://book/1")
        XCTAssertEqual(mine.last?.note, "改过")

        // An older copy from a backup doesn't undo the edit; a new one is added.
        var stale = first
        stale.note = "旧的"
        stale.updatedAt = Date(timeIntervalSince1970: 50)
        try await store.merge([stale, annotation("第三段", at: 30)])
        mine = try await store.annotations(bookKey: "https://book/1")
        XCTAssertEqual(mine.count, 3)
        XCTAssertEqual(mine.first { $0.id == first.id }?.note, "改过")

        try await store.remove(id: first.id)
        let all = try await store.all()
        XCTAssertEqual(all.count, 3)
    }
}
