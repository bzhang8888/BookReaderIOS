import XCTest
import WebBookOrchestrator
@testable import Persistence

final class LegadoBackupImporterTests: XCTestCase {
    private func zip(_ files: [String: String]) -> Data {
        var writer = ZipWriter()
        for (name, text) in files.sorted(by: { $0.key < $1.key }) {
            writer.addEntry(name: name, data: Data(text.utf8))
        }
        return writer.finalize()
    }

    private let bookshelf = #"""
    [
      {"bookUrl":"https://a.com/book/1","tocUrl":"https://a.com/toc/1","origin":"https://a.com","originName":"甲源",
       "name":"诡秘之主","author":"爱潜水的乌贼","coverUrl":"https://a.com/c.jpg","customCoverUrl":null,"intro":"简介",
       "type":0,"group":5,"latestChapterTitle":"第1000章","latestChapterTime":1766000000000,"totalChapterNum":1000,
       "durChapterTitle":"第13章 雾","durChapterIndex":12,"durChapterPos":345,"durChapterTime":1766200000000,
       "canUpdate":true,"order":3,"readConfig":{"reverseToc":false},"variable":null},
      {"bookUrl":"/storage/emulated/0/本地.txt","origin":"loc_book","name":"本地书","author":"","type":32},
      {"bookUrl":"https://b.com/2","origin":"https://b.com","name":"没目录地址","author":""}
    ]
    """#

    func testShelfComesOverWithProgressGroupsAndCovers() throws {
        let contents = try LegadoBackupImporter.read(zip([
            "bookshelf.json": bookshelf,
            "bookGroup.json": #"[{"groupId":-1,"groupName":"全部"},{"groupId":1,"groupName":"玄幻","order":2},{"groupId":2,"groupName":"完结","order":1},{"groupId":4,"groupName":"追更","order":3}]"#,
        ]))
        XCTAssertEqual(contents.shelf.count, 2)
        XCTAssertEqual(contents.skippedLocalBooks, 1)
        XCTAssertEqual(contents.shelfGroups, ["完结", "玄幻", "追更"])

        let book = contents.shelf[0]
        XCTAssertEqual(book.bookSourceUrl, "https://a.com")
        XCTAssertEqual(book.tocUrl, "https://a.com/toc/1")
        XCTAssertEqual(book.author, "爱潜水的乌贼")
        XCTAssertEqual(Set(book.groups), ["玄幻", "追更"], "group mask 5 = bits 1 and 4")
        XCTAssertEqual(book.lastReadChapterIndex, 12)
        XCTAssertEqual(book.lastReadCharacterOffset, 345)
        XCTAssertEqual(book.lastReadChapterTitle, "第13章 雾")
        XCTAssertEqual(book.lastReadAt, Date(timeIntervalSince1970: 1_766_200_000))
        XCTAssertEqual(book.totalChapterCount, 1000)
        XCTAssertEqual(book.coverUrl, "https://a.com/c.jpg")
        XCTAssertEqual(book.order, 3)
        XCTAssertEqual(contents.shelf[1].tocUrl, "https://b.com/2", "no tocUrl falls back to the book page")
        XCTAssertNil(contents.shelf[1].author)
    }

    func testBookmarksAttachToImportedBooksOnly() throws {
        let contents = try LegadoBackupImporter.read(zip([
            "bookshelf.json": bookshelf,
            "bookmark.json": #"""
            [{"time":1766100000000,"bookName":"诡秘之主","bookAuthor":"爱潜水的乌贼","chapterIndex":3,"chapterPos":50,
              "chapterName":"第4章","bookText":"摘录的句子","content":"我的笔记"},
             {"time":1,"bookName":"不在书架","bookAuthor":"某人","chapterIndex":0,"chapterPos":0,"chapterName":"","bookText":"","content":""}]
            """#,
        ]))
        XCTAssertEqual(contents.bookmarks.count, 1)
        XCTAssertEqual(contents.skippedBookmarks, 1)
        let mark = contents.bookmarks[0]
        XCTAssertEqual(mark.bookIdentifier, "https://a.com/book/1")
        XCTAssertEqual(mark.bookSourceUrl, "https://a.com")
        XCTAssertEqual(mark.chapterIndex, 3)
        XCTAssertEqual(mark.characterOffset, 50)
        XCTAssertEqual(mark.excerpt, "摘录的句子")
        XCTAssertEqual(mark.note, "我的笔记")
        XCTAssertEqual(mark.id, "legado-1766100000000-https://a.com/book/1", "the same backup imported twice doesn't duplicate")
    }

    func testRulesSourcesEnginesAndReadingTime() throws {
        let contents = try LegadoBackupImporter.read(zip([
            "backup/bookSource.json": #"[{"bookSourceUrl":"https://a.com","bookSourceName":"甲源","bookSourceType":0,"enabled":true}]"#,
            "backup/replaceRule.json": #"[{"id":7,"name":"去广告","pattern":"广告","replacement":"","isRegex":false,"isEnabled":true,"order":1}]"#,
            "backup/txtTocRule.json": #"[{"id":2,"name":"章节","rule":"^第.+章","enable":true}]"#,
            "backup/httpTTS.json": #"[{"id":9,"name":"简单","url":"https://tts.com/api?t={{java.encodeURI(speakText)}}"},{"id":10,"name":"要JS","url":"https://tts.com/{{speakText}}?s={{speakSpeed}}"}]"#,
            "backup/readRecord.json": #"[{"deviceId":"x","bookName":"诡秘之主","readTime":7200000,"lastRead":1766200000000},{"deviceId":"y","bookName":"诡秘之主","readTime":1800000,"lastRead":1766200000000}]"#,
            "backup/config.xml": "<map/>",
        ]), timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(contents.bookSources.map(\.bookSourceName), ["甲源"])
        XCTAssertEqual(contents.replaceRules.map(\.name), ["去广告"])
        XCTAssertEqual(contents.txtSplitRules.map(\.pattern), ["^第.+章"])
        XCTAssertEqual(contents.httpTTSEngines.map(\.urlTemplate), ["https://tts.com/api?t={{text}}"], "templates needing other JS are left out")
        XCTAssertEqual(contents.readingTime, [ReadingTimeEntry(day: "2025-12-20", bookName: "诡秘之主", author: "", seconds: 9000)])
        XCTAssertFalse(contents.isEmpty)
    }

    func testNonBackupZipsAreRejected() {
        XCTAssertThrowsError(try LegadoBackupImporter.read(zip(["notes.txt": "hi"]))) { error in
            XCTAssertEqual(error as? LegadoBackupImporter.ImportError, .notALegadoBackup)
        }
        XCTAssertThrowsError(try LegadoBackupImporter.read(Data("not a zip".utf8)))
    }
}
