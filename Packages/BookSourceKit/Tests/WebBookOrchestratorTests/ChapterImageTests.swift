import XCTest
@testable import WebBookOrchestrator

final class ChapterImageTests: XCTestCase {
    func testImageLinesAreRecognised() {
        XCTAssertEqual(ChapterImage.url(in: #"<img src="https://a.com/1.jpg">"#), "https://a.com/1.jpg")
        XCTAssertEqual(ChapterImage.url(in: #"  <img src='https://a.com/2.png'>  "#), "https://a.com/2.png")
        XCTAssertNil(ChapterImage.url(in: "普通的一段正文"))
        XCTAssertNil(ChapterImage.url(in: #"图前<img src="https://a.com/1.jpg">图后"#), "only a line that is just the image")
        XCTAssertEqual(ChapterImage.line(url: "https://a.com/x.jpg"), #"<img src="https://a.com/x.jpg">"#)
    }

    func testLazyLoadAttributesWinOverPlaceholders() {
        XCTAssertEqual(
            ChapterImage.source(fromTag: #"<img src="/loading.gif" data-original="https://cdn.com/real.jpg">"#),
            "https://cdn.com/real.jpg"
        )
        XCTAssertEqual(
            ChapterImage.source(fromTag: #"<img data-src="https://cdn.com/a.jpg" src="data:image/gif;base64,R0lGOD">"#),
            "https://cdn.com/a.jpg"
        )
        XCTAssertEqual(ChapterImage.source(fromTag: "<img src=https://a.com/n.jpg alt=x>"), "https://a.com/n.jpg")
        XCTAssertNil(ChapterImage.source(fromTag: #"<img src="data:image/png;base64,AAAA">"#))
        XCTAssertNil(ChapterImage.source(fromTag: "<img alt=\"x\">"))
    }

    func testHTMLKeepsImagesAsTheirOwnLinesWithResolvedAddresses() {
        let html = #"<p>第一段</p><p><img src="/pic/1.jpg?a=1&amp;b=2"></p>第二段<img data-original="//cdn.com/2.png" src="/x.gif"><br>第三段"#
        let text = HTMLTextFormatter.plainText(from: html, baseURL: "https://book.com/c/1.html")
        XCTAssertEqual(text.components(separatedBy: "\n"), [
            "第一段",
            #"<img src="https://book.com/pic/1.jpg?a=1&b=2">"#,
            "第二段",
            #"<img src="https://cdn.com/2.png">"#,
            "第三段",
        ])
        // Without a base the address is kept as written; an <img> with no usable source just goes.
        XCTAssertEqual(HTMLTextFormatter.plainText(from: #"<img src="data:x">文字"#), "文字")
    }

    func testAddressesWithRequestOptionsSurviveTheRoundTrip() {
        let double = #"https://a.com/1.jpg,{"headers":{"Referer":"https://a.com"}}"#
        XCTAssertEqual(ChapterImage.url(in: ChapterImage.line(url: double)), double)
        let both = #"https://a.com/1.jpg,{"headers":{"X":"it's"}}"#
        XCTAssertEqual(ChapterImage.url(in: ChapterImage.line(url: both)), both)

        // Only the URL part is resolved; the options stay as written.
        XCTAssertEqual(
            ChapterImage.resolve(#"/p/2.png,{'headers':{'Referer':'https://b.com'}}"#, against: "https://b.com/book/3.html"),
            #"https://b.com/p/2.png,{'headers':{'Referer':'https://b.com'}}"#
        )
        XCTAssertEqual(ChapterImage.resolve("img/3.png", against: "https://b.com/book/3.html"), "https://b.com/book/img/3.png")
        let html = #"<img src="/p/2.png,{&quot;headers&quot;:{&quot;Referer&quot;:&quot;https://b.com&quot;}}">"#
        let line = HTMLTextFormatter.plainText(from: html, baseURL: "https://b.com/book/3.html")
        XCTAssertEqual(ChapterImage.url(in: line), #"https://b.com/p/2.png,{"headers":{"Referer":"https://b.com"}}"#)
    }

    func testImageRequestCarriesSourceHeadersRefererAndOptions() {
        let plain = ChapterImage.request(
            for: "https://cdn.com/1.jpg", sourceHeaders: ["User-Agent": "UA"], referer: "https://book.com/c/1.html"
        )
        XCTAssertEqual(plain.url, "https://cdn.com/1.jpg")
        XCTAssertEqual(plain.method, "GET")
        XCTAssertEqual(plain.headers, ["User-Agent": "UA", "Referer": "https://book.com/c/1.html"])

        // The source's own Referer wins over the chapter page; the address's options win over both.
        let sourceReferer = ChapterImage.request(
            for: "https://cdn.com/1.jpg", sourceHeaders: ["referer": "https://src.com"], referer: "https://book.com/c/1.html"
        )
        XCTAssertEqual(sourceReferer.headers, ["referer": "https://src.com"])
        let withOptions = ChapterImage.request(
            for: #"https://cdn.com/2.jpg,{"headers":{"Referer":"https://x.com","Cookie":"a=1"}}"#,
            sourceHeaders: ["User-Agent": "UA", "referer": "https://src.com"], referer: nil
        )
        XCTAssertEqual(withOptions.url, "https://cdn.com/2.jpg")
        XCTAssertEqual(withOptions.headers, ["User-Agent": "UA", "Referer": "https://x.com", "Cookie": "a=1"])
    }

    func testEveryLegadoLineBreakTagStartsANewLine() {
        let html = #"<div id="c">第一段<br class="x">第二段</br>第三段<p>第四段<p>第五段<dd>第六段<hr/>第七段<BR>第八段</div>"#
        XCTAssertEqual(
            HTMLTextFormatter.plainText(from: html).components(separatedBy: "\n"),
            ["第一段", "第二段", "第三段", "第四段", "第五段", "第六段", "第七段", "第八段"]
        )
        // <pre> / <param> aren't <p>.
        XCTAssertEqual(HTMLTextFormatter.plainText(from: "a<pre>b</pre>c"), "abc")
        XCTAssertEqual(HTMLTextFormatter.plainText(from: "甲&emsp;乙&ensp;丙"), "甲\u{3000}乙 丙")
    }

    func testOtherLineBreakCharactersAndIndentsInTheMiddleOfALine() {
        XCTAssertEqual(HTMLTextFormatter.unifiedLineBreaks("一\r\n二\r三\u{2028}四"), "一\n二\n三\n四")
        // A page flattened by @text: paragraphs only show as 首行缩进 mid-line.
        let flattened = "　　第一段结束了。　　第二段开始。    第三段在这里。\u{00A0}\u{00A0}\u{00A0}\u{00A0}第四段。"
        XCTAssertEqual(
            HTMLTextFormatter.splittingMergedParagraphs(flattened).components(separatedBy: "\n"),
            ["　　第一段结束了。", "第二段开始。", "第三段在这里。", "第四段。"]
        )
        XCTAssertEqual(HTMLTextFormatter.splittingMergedParagraphs("一句话 两个词"), "一句话 两个词", "ordinary spaces stay")
    }

    func testReadAloudSkipsImageLines() {
        XCTAssertFalse(ReadAloudTextFilter.isSpeakable(#"<img src="https://a.com/1.jpg">"#))
        XCTAssertTrue(ReadAloudTextFilter.isSpeakable("有图片的那一章"))
    }

    func testDisplayHeight() {
        XCTAssertEqual(ChapterImage.displayHeight(width: 350, pageHeight: 700), 217, accuracy: 0.01)
        XCTAssertEqual(ChapterImage.displayHeight(width: 1000, pageHeight: 400), 320, accuracy: 0.01)
        XCTAssertEqual(ChapterImage.displayHeight(width: 60, pageHeight: 700), 80)
        XCTAssertEqual(ChapterImage.displayHeight(width: 0, pageHeight: 700), 0)
    }
}
