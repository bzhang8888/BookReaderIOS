import XCTest
import BookSourceModel
import NetworkClient
@testable import WebBookOrchestrator

final class WebBookDetectorTests: XCTestCase {
    private let biqugeToc = """
    <html><head><title>斗罗大陆最新章节_斗罗大陆全文阅读_笔趣阁</title>
    <meta property="og:novel:book_name" content="斗罗大陆"><meta property="og:novel:author" content="唐家三少">
    <meta property="og:description" content="唐门外门弟子唐三，因偷学内门绝学为唐门所不容……"><meta property="og:image" content="https://site.test/cover/1.jpg">
    </head><body>
    <div class="header"><a href="/">首页</a><a href="/sort/1/">玄幻</a><a href="/top/">排行榜</a></div>
    <div id="list"><dl>
      <dt>《斗罗大陆》最新章节</dt>
      <dd><a href="/book/1/5.html">第五章 双生武魂</a></dd><dd><a href="/book/1/4.html">第四章 魂师</a></dd>
      <dt>《斗罗大陆》正文</dt>
      <dd><a href="/book/1/1.html">第一章 斗罗大陆，异界唐三</a></dd><dd><a href="/book/1/2.html">第二章 废武魂与先天满魂力</a></dd>
      <dd><a href="/book/1/3.html">第三章 唐门暗器</a></dd><dd><a href="/book/1/4.html">第四章 魂师</a></dd>
      <dd><a href="/book/1/5.html">第五章 双生武魂</a></dd>
    </dl></div>
    <div class="footer"><a href="/about.html">关于我们</a></div></body></html>
    """

    func testBiqugeStyleTocKeepsReadingOrderWithoutTheLatestBlock() {
        let page = WebBookDetector.tocPage(html: biqugeToc, baseURL: "https://www.site.test/book/1/")
        XCTAssertEqual(page.chapters.map(\.title), ["第一章 斗罗大陆，异界唐三", "第二章 废武魂与先天满魂力", "第三章 唐门暗器", "第四章 魂师", "第五章 双生武魂"])
        XCTAssertEqual(page.chapters.first?.url, "https://www.site.test/book/1/1.html")
    }

    func testVolumeSplitAndDescendingLists() {
        let volumes = """
        <div class="volume"><h3>第一卷</h3><ul class="chapters"><li><a href="/c/1">第1章 起</a></li><li><a href="/c/2">第2章 承</a></li></ul></div>
        <div class="volume"><h3>第二卷</h3><ul class="chapters"><li><a href="/c/3">第3章 转</a></li><li><a href="/c/4">第4章 合</a></li></ul></div>
        <ul class="side"><li><a href="/hot/1">热门小说一</a></li><li><a href="/hot/2">热门小说二</a></li></ul>
        """
        XCTAssertEqual(WebBookDetector.tocPage(html: volumes, baseURL: "https://m.site.test/b/").chapters.map(\.url),
                       ["https://m.site.test/c/1", "https://m.site.test/c/2", "https://m.site.test/c/3", "https://m.site.test/c/4"])
        let newestFirst = "<ul>" + (1...6).reversed().map { "<li><a href='/c/\($0)'>第\($0)章 标题\($0)</a></li>" }.joined() + "</ul>"
        XCTAssertEqual(WebBookDetector.tocPage(html: newestFirst, baseURL: "https://site.test/").chapters.map(\.title).first, "第1章 标题1")
    }

    func testTocPaginationAndOffSiteLinks() {
        let html = """
        <ul class="list">\((1...5).map { "<li><a href='/b/\($0).html'>第\($0)章</a></li>" }.joined())
        <li><a href='https://other.test/x.html'>第9章 别的网站</a></li></ul>
        <div class="page"><a href="/b/index_1.html">上一页</a><a href="/b/index_3.html">下一页</a></div>
        """
        let page = WebBookDetector.tocPage(html: html, baseURL: "https://site.test/b/index_2.html")
        XCTAssertEqual(page.chapters.count, 5)
        XCTAssertEqual(page.nextPageURL, "https://site.test/b/index_3.html")
    }

    func testBrContentWithAdsAndPageTurn() {
        let html = """
        <html><body><div class="nav"><a href="/">首页</a> &gt; <a href="/book/1/">斗罗大陆</a></div>
        <h1>第一章 斗罗大陆，异界唐三</h1>
        <div class="bottem"><a href="/book/1/">返回目录</a><a href="/book/1/1_2.html">下一页</a></div>
        <div id="content">&nbsp;&nbsp;&nbsp;&nbsp;唐家三少<br><br>&nbsp;&nbsp;&nbsp;&nbsp;一秒记住【笔趣阁 www.site.test】，精彩小说无弹窗免费阅读！<br>
        &nbsp;&nbsp;&nbsp;&nbsp;巴蜀，西南重地，从古至今，便是天府之国，人才辈出，但这里也是一处藏龙卧虎之地。<br>
        &nbsp;&nbsp;&nbsp;&nbsp;唐门，在这片土地上有着极其特殊的地位，三百年来从未有人能撼动它的根基。<br>
        <script>ad()</script>本章未完，请点击下一页继续阅读！</div>
        <div class="side"><a href="/hot">热门推荐</a></div></body></html>
        """
        let page = WebBookDetector.contentPage(html: html, baseURL: "https://site.test/book/1/1.html")
        XCTAssertEqual(page.title, "第一章 斗罗大陆，异界唐三")
        XCTAssertEqual(page.text.components(separatedBy: "\n"), [
            "唐家三少",
            "巴蜀，西南重地，从古至今，便是天府之国，人才辈出，但这里也是一处藏龙卧虎之地。",
            "唐门，在这片土地上有着极其特殊的地位，三百年来从未有人能撼动它的根基。",
        ])
        XCTAssertEqual(page.nextPageURL, "https://site.test/book/1/1_2.html")
    }

    func testParagraphContentAndNextChapterIsNotAPageTurn() {
        let html = """
        <article><h1>第2章 雨夜</h1><div class="read-content"><p>雨下了一整夜，街上的灯一盏接一盏地熄灭。</p><p>他站在屋檐下，看着那辆车慢慢开远，心里空落落的。</p></div>
        <div class="pager"><a href="/c/1.html">上一章</a><a href="/c/3.html">下一章</a></div></article>
        """
        let page = WebBookDetector.contentPage(html: html, baseURL: "https://site.test/c/2.html")
        XCTAssertEqual(page.text.components(separatedBy: "\n").count, 2)
        XCTAssertNil(page.nextPageURL)
        let split = WebBookDetector.contentPage(html: "<div id='c'>很长很长的正文内容。</div><a href='/c/2_2.html'>下一章</a>", baseURL: "https://site.test/c/2.html")
        XCTAssertEqual(split.nextPageURL, "https://site.test/c/2_2.html")
    }

    func testBookDetailsAndPageKinds() {
        let details = WebBookDetector.bookDetails(html: biqugeToc, baseURL: "https://www.site.test/book/1/")
        XCTAssertEqual(details.name, "斗罗大陆")
        XCTAssertEqual(details.author, "唐家三少")
        XCTAssertEqual(details.coverUrl, "https://site.test/cover/1.jpg")
        XCTAssertEqual(details.tocUrl, "https://www.site.test/book/1/")
        XCTAssertEqual(WebBookDetector.classify(html: biqugeToc, url: "https://www.site.test/book/1/"), .book(url: "https://www.site.test/book/1/"))

        let detailOnly = """
        <html><head><title>斗罗大陆_唐家三少_某某网</title></head><body><h1>斗罗大陆</h1><p>作者：唐家三少</p>
        <p class="intro">唐门外门弟子唐三……</p><a href="/book/1/list.html">查看目录</a><a href="/book/1/1.html">开始阅读</a></body></html>
        """
        XCTAssertEqual(WebBookDetector.bookDetails(html: detailOnly, baseURL: "https://site.test/book/1/").tocUrl, "https://site.test/book/1/list.html")
        XCTAssertEqual(WebBookDetector.bookDetails(html: detailOnly, baseURL: "https://site.test/book/1/").author, "唐家三少")
        XCTAssertEqual(WebBookDetector.classify(html: detailOnly, url: "https://site.test/book/1/"), .book(url: "https://site.test/book/1/"))

        let chapter = "<h1>第一章</h1><div id='content'>" + String(repeating: "这是很长的一段正文，用来模拟真实章节的长度。<br>", count: 30) + "</div><a href='/book/1/'>目录</a>"
        XCTAssertEqual(WebBookDetector.classify(html: chapter, url: "https://site.test/book/1/1.html"), .chapter(tocUrl: "https://site.test/book/1/"))
        XCTAssertEqual(WebBookDetector.classify(html: "<a href='/'>首页</a><p>欢迎</p>", url: "https://site.test/"), .unknown)
    }

    func testServicesReadAWebBookSourceWithoutRules() async throws {
        let source = BookSource.webBook(forPage: "https://www.site.test/book/1/", siteName: "笔趣阁", userAgent: "UA/1")!
        XCTAssertTrue(source.isWebBook)
        XCTAssertEqual(source.bookSourceUrl, "https://www.site.test#网页转书")
        let chapter1 = "<h1>第一章</h1><div id='content'>巴蜀，西南重地，从古至今，便是天府之国。<br>唐门，在这片土地上有着极其特殊的地位。</div>"
        let client = StubHTTPClient(responses: [
            "https://www.site.test/book/1/": biqugeToc,
            "https://www.site.test/book/1/1.html": chapter1,
        ])
        let info = try await BookInfoService.fetchBookInfo(source: source, bookURL: "https://www.site.test/book/1/", httpClient: client)
        XCTAssertEqual(info.name, "斗罗大陆")
        let chapters = try await TocService.fetchChapterList(source: source, tocURL: info.tocUrl, httpClient: client)
        XCTAssertEqual(chapters.count, 5)
        let content = try await ContentService.fetchContent(source: source, chapter: chapters[0], httpClient: client)
        XCTAssertEqual(content.text, "巴蜀，西南重地，从古至今，便是天府之国。\n唐门，在这片土地上有着极其特殊的地位。")
    }
}
