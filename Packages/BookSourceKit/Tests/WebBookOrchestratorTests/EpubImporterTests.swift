import XCTest
@testable import WebBookOrchestrator

final class EpubImporterTests: XCTestCase {
    private let container = """
    <?xml version="1.0"?>
    <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
    </container>
    """

    private func epub(_ files: [String: String], order: [String]? = nil) -> Data {
        var writer = ZipWriter()
        writer.addEntry(name: "mimetype", data: Data("application/epub+zip".utf8))
        writer.addEntry(name: "META-INF/container.xml", data: Data(container.utf8))
        for name in order ?? files.keys.sorted() {
            writer.addEntry(name: name, data: Data(files[name]!.utf8))
        }
        return writer.finalize()
    }

    private func xhtml(_ body: String, title: String = "") -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head><title>\(title)</title><style>p { text-indent: 2em; }</style></head>
        <body>\(body)</body>
        </html>
        """
    }

    private func opf(manifest: String, spine: String, title: String = "测试之书", toc: String = "ncx") -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>\(title)</dc:title><dc:creator>某作者</dc:creator>
          </metadata>
          <manifest>\(manifest)</manifest>
          <spine toc="\(toc)">\(spine)</spine>
        </package>
        """
    }

    private func ncx(_ points: [(String, String)]) -> String {
        let navPoints = points.enumerated().map { i, p in
            "<navPoint id=\"n\(i)\" playOrder=\"\(i + 1)\"><navLabel><text>\(p.0)</text></navLabel><content src=\"\(p.1)\"/></navPoint>"
        }.joined()
        return """
        <?xml version="1.0" encoding="utf-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><navMap>\(navPoints)</navMap></ncx>
        """
    }

    // MARK: -

    func testRoundTripsThisAppsOwnEpubExport() throws {
        let data = EpubExporter.build(bookTitle: "导出的书", author: "作者甲", chapters: [
            (title: "第一章 开始", text: "第一段\n第二段"),
            (title: "第二章 继续", text: "第三段 & <特殊> 字符")
        ])
        let book = try EpubImporter.parse(data)
        XCTAssertEqual(book.title, "导出的书")
        XCTAssertEqual(book.chapters.map(\.title), ["第一章 开始", "第二章 继续"])
        XCTAssertTrue(book.chapters[0].text.contains("第一段\n第二段"))
        XCTAssertTrue(book.chapters[1].text.contains("第三段 & <特殊> 字符"))
    }

    func testUsesNcxTitlesAndSpineOrder() throws {
        let data = epub([
            "OEBPS/content.opf": opf(
                manifest: """
                <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
                <item id="c2" href="Text/c2.xhtml" media-type="application/xhtml+xml"/>
                <item id="c1" href="Text/c1.xhtml" media-type="application/xhtml+xml"/>
                """,
                spine: #"<itemref idref="c1"/><itemref idref="c2"/>"#
            ),
            "OEBPS/toc.ncx": ncx([("第一章 甲", "Text/c1.xhtml"), ("第二章 乙", "Text/c2.xhtml")]),
            "OEBPS/Text/c1.xhtml": xhtml("<h2>第一章 甲</h2><p>甲的正文。</p><p>第二段&nbsp;有空格。</p>"),
            "OEBPS/Text/c2.xhtml": xhtml("<p>乙的正文。</p>")
        ])
        let book = try EpubImporter.parse(data)
        XCTAssertEqual(book.title, "测试之书")
        XCTAssertEqual(book.author, "某作者")
        XCTAssertEqual(book.chapters.map(\.title), ["第一章 甲", "第二章 乙"])
        XCTAssertEqual(book.chapters[0].text, "第一章 甲\n甲的正文。\n第二段 有空格。")
        XCTAssertEqual(book.chapters[1].text, "乙的正文。")
    }

    func testSplitsOneFileAtTocAnchors() throws {
        let data = epub([
            "OEBPS/content.opf": opf(
                manifest: """
                <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
                <item id="all" href="all.xhtml" media-type="application/xhtml+xml"/>
                """,
                spine: #"<itemref idref="all"/>"#
            ),
            "OEBPS/toc.ncx": ncx([("第一回", "all.xhtml#ch1"), ("第二回", "all.xhtml#ch2"), ("第三回", "all.xhtml#ch3")]),
            "OEBPS/all.xhtml": xhtml("""
            <h1 id="ch1">第一回</h1><p>一的内容。</p>
            <div><h1 id="ch2">第二回</h1><p>二的内容。</p></div>
            <h1 id="ch3">第三回</h1><p>三的内容。</p>
            """)
        ])
        let book = try EpubImporter.parse(data)
        XCTAssertEqual(book.chapters.map(\.title), ["第一回", "第二回", "第三回"])
        XCTAssertEqual(book.chapters.map(\.text), ["第一回\n一的内容。", "第二回\n二的内容。", "第三回\n三的内容。"])
    }

    func testContinuationFileWithoutTocEntryIsAppendedAndCoverIsDropped() throws {
        let data = epub([
            "OEBPS/content.opf": opf(
                manifest: """
                <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
                <item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/>
                <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
                <item id="c1b" href="c1_part2.xhtml" media-type="application/xhtml+xml"/>
                <item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/>
                """,
                spine: #"<itemref idref="cover"/><itemref idref="c1"/><itemref idref="c1b"/><itemref idref="c2"/>"#
            ),
            "OEBPS/toc.ncx": ncx([("第一章", "c1.xhtml"), ("第二章", "c2.xhtml")]),
            "OEBPS/cover.xhtml": xhtml(#"<div><img src="cover.jpg" alt="封面"/></div>"#),
            "OEBPS/c1.xhtml": xhtml("<p>前半。</p>"),
            "OEBPS/c1_part2.xhtml": xhtml("<p>后半。</p>"),
            "OEBPS/c2.xhtml": xhtml("<p>第二章内容。</p>")
        ])
        let book = try EpubImporter.parse(data)
        XCTAssertEqual(book.chapters.map(\.title), ["第一章", "第二章"])
        XCTAssertEqual(book.chapters[0].text, "前半。\n后半。")
    }

    func testFallsBackToEpub3NavAndResolvesRelativeAndEncodedPaths() throws {
        let nav = xhtml("""
        <nav epub:type="landmarks"><ol><li><a href="text/c2.xhtml">不是目录</a></li></ol></nav>
        <nav epub:type="toc"><ol>
          <li><a href="text/%E7%AB%A0%E4%B8%80.xhtml">章一</a></li>
          <li><a href="./text/../text/c2.xhtml">章二</a></li>
        </ol></nav>
        """)
        let data = epub([
            "OEBPS/content.opf": opf(
                manifest: """
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="c1" href="text/章一.xhtml" media-type="application/xhtml+xml"/>
                <item id="c2" href="text/c2.xhtml" media-type="application/xhtml+xml"/>
                """,
                spine: #"<itemref idref="nav" linear="no"/><itemref idref="c1"/><itemref idref="c2"/>"#,
                toc: ""
            ),
            "OEBPS/nav.xhtml": nav,
            "OEBPS/text/章一.xhtml": xhtml("<p>一。</p>"),
            "OEBPS/text/c2.xhtml": xhtml("<p>二。</p>")
        ])
        let book = try EpubImporter.parse(data)
        XCTAssertEqual(book.chapters.map(\.title), ["章一", "章二"])
        XCTAssertEqual(book.chapters.map(\.text), ["一。", "二。"])
    }

    func testWithoutAnyTocEachFileIsAChapterTitledByItsHeading() throws {
        let data = epub([
            "OEBPS/content.opf": opf(
                manifest: """
                <item id="a" href="a.xhtml" media-type="application/xhtml+xml"/>
                <item id="b" href="b.xhtml" media-type="application/xhtml+xml"/>
                """,
                spine: #"<itemref idref="a"/><itemref idref="b"/>"#, toc: ""
            ),
            "OEBPS/a.xhtml": xhtml("<h1>楔子</h1><p>开头。</p>"),
            "OEBPS/b.xhtml": xhtml("<p>没有标题的一节。</p>", title: "")
        ])
        let book = try EpubImporter.parse(data)
        XCTAssertEqual(book.chapters.map(\.title), ["楔子", "第2节"])
    }

    func testDrmEncryptedContentIsRejectedButObfuscatedFontsAreFine() throws {
        func encryption(_ uri: String) -> String {
            """
            <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
              <enc:EncryptedData><enc:CipherData><enc:CipherReference URI="\(uri)"/></enc:CipherData></enc:EncryptedData>
            </encryption>
            """
        }
        let base: [String: String] = [
            "OEBPS/content.opf": opf(
                manifest: #"<item id="a" href="a.xhtml" media-type="application/xhtml+xml"/>"#,
                spine: #"<itemref idref="a"/>"#, toc: ""
            ),
            "OEBPS/a.xhtml": xhtml("<p>正文。</p>")
        ]
        var drm = base
        drm["META-INF/encryption.xml"] = encryption("OEBPS/a.xhtml")
        XCTAssertThrowsError(try EpubImporter.parse(epub(drm))) { error in
            XCTAssertEqual(error as? EpubImporter.ImportError, .drmProtected)
        }
        var fonts = base
        fonts["META-INF/encryption.xml"] = encryption("OEBPS/fonts/body.otf")
        XCTAssertEqual(try EpubImporter.parse(epub(fonts)).chapters.map(\.text), ["正文。"])
    }

    func testImageOnlyBookThrowsNoReadableText() {
        let data = epub([
            "OEBPS/content.opf": opf(
                manifest: #"<item id="a" href="a.xhtml" media-type="application/xhtml+xml"/>"#,
                spine: #"<itemref idref="a"/>"#, toc: ""
            ),
            "OEBPS/a.xhtml": xhtml(#"<div><img src="p1.jpg"/></div>"#)
        ])
        XCTAssertThrowsError(try EpubImporter.parse(data)) { error in
            XCTAssertEqual(error as? EpubImporter.ImportError, .noReadableText)
        }
    }

    func testGarbageIsNotAnEpub() {
        XCTAssertThrowsError(try EpubImporter.parse(Data("nope".utf8))) { error in
            XCTAssertEqual(error as? EpubImporter.ImportError, .notAnEpub)
        }
    }

    func testResolveHandlesDotSegmentsAndRootRelativePaths() {
        XCTAssertEqual(EpubImporter.resolve("../Images/a.jpg", relativeTo: "OEBPS/Text/"), "OEBPS/Images/a.jpg")
        XCTAssertEqual(EpubImporter.resolve("/OEBPS/a.xhtml#x", relativeTo: "OEBPS/"), "OEBPS/a.xhtml")
        XCTAssertEqual(EpubImporter.resolve("a%20b.xhtml", relativeTo: ""), "a b.xhtml")
    }
}
