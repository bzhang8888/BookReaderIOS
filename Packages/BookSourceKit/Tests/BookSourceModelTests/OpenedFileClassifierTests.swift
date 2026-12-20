import XCTest
@testable import BookSourceModel

final class OpenedFileClassifierTests: XCTestCase {
    private func json(_ text: String) -> Data { Data(text.utf8) }

    func testBooksByExtension() {
        XCTAssertEqual(OpenedFileClassifier.classify(fileName: "斗破苍穹.txt", data: Data("第一章 开始\n正文".utf8)), .localBook(format: "txt"))
        XCTAssertEqual(OpenedFileClassifier.classify(fileName: "Book.EPUB", data: Data()), .localBook(format: "epub"))
        XCTAssertEqual(OpenedFileClassifier.classify(fileName: "a.pdf", data: Data()), .localBook(format: "pdf"))
    }

    func testLegadoJSONKinds() {
        let cases: [(String, OpenedFileKind)] = [
            (#"[{"bookSourceUrl":"https://a.com","bookSourceName":"甲"}]"#, .bookSources),
            (#"{"bookSourceUrl":"https://a.com","bookSourceName":"甲"}"#, .bookSources),
            (#"[{"sourceUrl":"https://r.com","sourceName":"订阅","ruleArticles":"@css:.a"}]"#, .rssSources),
            (#"[{"name":"去广告","pattern":"广告","replacement":"","isRegex":false}]"#, .replaceRules),
            (#"[{"name":"汉典","urlRule":"https://zdic.net/{{key}}","showRule":"@css:.content"}]"#, .dictRules),
            (#"[{"id":1,"name":"第X章","rule":"^第.+章","example":"第一章","serialNumber":0,"enable":true}]"#, .txtTocRules),
            (#"[{"name":"某朗读","url":"https://tts.com?t={{speakText}}","contentType":"audio/mpeg"}]"#, .httpTTS),
            (#"[{"name":"斗破苍穹","author":"天蚕土豆","intro":"……"}]"#, .bookList),
        ]
        for (text, expected) in cases {
            XCTAssertEqual(OpenedFileClassifier.classify(fileName: "x.json", data: json(text)), expected, text)
        }
        XCTAssertEqual(OpenedFileClassifier.classify(fileName: "x.json", data: json(#"{"foo":1}"#)), .unknown)
        XCTAssertEqual(OpenedFileClassifier.classify(fileName: "x.json", data: json("not json")), .unknown)
    }

    func testSourcesSharedAsTxtAreRecognisedButNovelsStayNovels() {
        let sources = Data("\u{FEFF}\n  [{\"bookSourceUrl\":\"https://a.com\",\"bookSourceName\":\"甲\"}]".utf8)
        XCTAssertEqual(OpenedFileClassifier.classify(fileName: "书源.txt", data: sources), .bookSources)
        // A novel that happens to start with a bracket is still a novel.
        XCTAssertEqual(OpenedFileClassifier.classify(fileName: "小说.txt", data: Data("【第一章】开始了".utf8)), .localBook(format: "txt"))
        XCTAssertEqual(OpenedFileClassifier.classify(fileName: "小说.txt", data: Data("[作者的话] 大家好".utf8)), .localBook(format: "txt"))
    }

    func testFilesWithoutAnExtensionGoByContent() {
        XCTAssertEqual(OpenedFileClassifier.classify(fileName: "download", data: Data("%PDF-1.7 ...".utf8)), .localBook(format: "pdf"))
        var epub = Data([0x50, 0x4B, 0x03, 0x04])
        epub.append(Data(String(repeating: "\u{0}", count: 26).utf8))
        epub.append(Data("mimetypeapplication/epub+zip".utf8))
        XCTAssertEqual(OpenedFileClassifier.classify(fileName: "file", data: epub), .localBook(format: "epub"))
        XCTAssertEqual(OpenedFileClassifier.classify(fileName: "src", data: json(#"[{"bookSourceUrl":"x"}]"#)), .bookSources)
        XCTAssertEqual(OpenedFileClassifier.classify(fileName: "novel", data: Data("第一章\n正文正文".utf8)), .localBook(format: "txt"))
        XCTAssertEqual(OpenedFileClassifier.classify(fileName: "blob.bin", data: Data([0x00, 0x01, 0x02])), .unknown)
    }

    func testDisplayNames() {
        XCTAssertEqual(OpenedFileKind.localBook(format: "txt").displayName, "TXT 小说")
        XCTAssertEqual(OpenedFileKind.localBook(format: "epub").displayName, "EPUB 电子书")
        XCTAssertEqual(OpenedFileKind.bookSources.displayName, "书源")
    }
}
