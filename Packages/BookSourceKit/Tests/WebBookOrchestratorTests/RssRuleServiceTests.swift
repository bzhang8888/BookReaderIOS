import XCTest
import BookSourceModel
import NetworkClient
@testable import WebBookOrchestrator

final class RssRuleServiceTests: XCTestCase {
    private let listPage = """
    <html><body>
      <div class="post"><a class="t" href="/a/1">第一篇</a><span class="d">2026-12-01</span>
        <p class="s"><b>摘要</b>一</p><img src="/img/1.jpg"></div>
      <div class="post"><a class="t" href="/a/2">第二篇</a><span class="d">2026-12-02</span>
        <p class="s">摘要二</p></div>
      <div class="post"><a class="t" href="/a/1">重复</a></div>
      <a class="next" href="/list?p=2">下一页</a>
    </body></html>
    """

    private func ruleSource(next: String? = "@css:a.next@href", articles: String = "@css:.post") -> RssSource {
        var source = RssSource(sourceUrl: "https://news.example.com/list", sourceName: "示例订阅")
        source.ruleArticles = articles
        source.ruleTitle = "@css:a.t@text"
        source.ruleLink = "@css:a.t@href"
        source.rulePubDate = "@css:.d@text"
        source.ruleDescription = "@css:.s@html"
        source.ruleImage = "@css:img@src"
        source.ruleNextPage = next
        source.ruleContent = "@css:.article@html"
        return source
    }

    func testRuleSourceDetectionUsesRuleArticles() {
        XCTAssertTrue(ruleSource().usesRules)
        XCTAssertFalse(RssSource(sourceUrl: "https://x.com/feed.xml", sourceName: "feed").usesRules)
    }

    func testListPageArticlesWithAbsoluteLinksImagesAndNoDuplicates() async throws {
        let client = StubHTTPClient(responses: ["https://news.example.com/list": listPage])
        let page = try await RssRuleService.fetchArticles(source: ruleSource(), httpClient: client)
        XCTAssertEqual(page.articles.map(\.title), ["第一篇", "第二篇"])
        XCTAssertEqual(page.articles.map(\.link), ["https://news.example.com/a/1", "https://news.example.com/a/2"])
        XCTAssertEqual(page.articles[0].pubDate, "2026-12-01")
        XCTAssertEqual(page.articles[0].summary, "摘要一")
        XCTAssertEqual(page.articles[0].image, "https://news.example.com/img/1.jpg")
        XCTAssertNil(page.articles[1].image)
        XCTAssertEqual(page.nextPageURL, "https://news.example.com/list?p=2")
    }

    func testMinusPrefixReversesTheList() async throws {
        let client = StubHTTPClient(responses: ["https://news.example.com/list": listPage])
        let page = try await RssRuleService.fetchArticles(source: ruleSource(articles: "-@css:.post"), httpClient: client)
        XCTAssertEqual(page.articles.map(\.title), ["第二篇", "第一篇"])
    }

    func testPageKeywordPagesThroughTheTemplate() async throws {
        var source = ruleSource(next: "PAGE")
        source.sourceUrl = "https://news.example.com/list?p={{page}}"
        let client = StubHTTPClient(responses: [
            "https://news.example.com/list?p=1": listPage,
            "https://news.example.com/list?p=2": #"<div class="post"><a class="t" href="/a/3">第三篇</a></div>"#,
        ])
        let first = try await RssRuleService.fetchArticles(source: source, httpClient: client)
        XCTAssertEqual(first.nextPageURL, "page:2")
        let second = try await RssRuleService.fetchNextPage(source: source, listURL: nil, nextPageURL: "page:2", httpClient: client)
        XCTAssertEqual(second.articles.map(\.title), ["第三篇"])
    }

    func testContentRuleExtractsTheArticleBody() async throws {
        let client = StubHTTPClient(responses: [
            "https://news.example.com/a/1": #"<html><div class="nav">导航</div><div class="article"><p>正文</p></div></html>"#,
        ])
        let html = try await RssRuleService.fetchContent(source: ruleSource(), link: "https://news.example.com/a/1", httpClient: client)
        XCTAssertEqual(html?.contains("正文"), true)
        XCTAssertEqual(html?.contains("导航"), false)
        var noRule = ruleSource()
        noRule.ruleContent = nil
        let none = try await RssRuleService.fetchContent(source: noRule, link: "https://news.example.com/a/1", httpClient: client)
        XCTAssertNil(none)
    }

    func testFeedServiceDispatchesRuleSources() async throws {
        let client = StubHTTPClient(responses: ["https://news.example.com/list": listPage])
        let articles = try await RssFeedService.fetchArticles(source: ruleSource(), httpClient: client)
        XCTAssertEqual(articles.count, 2)
    }

    func testLegadoJSONKeepsTheRules() throws {
        let json = """
        {"sourceUrl":"https://news.example.com","sourceName":"示例","enabled":true,
         "ruleArticles":"@css:.post","ruleTitle":"@css:a@text","ruleLink":"@css:a@href","ruleNextPage":"PAGE",
         "ruleContent":"@css:.article@html","singleUrl":false,"articleStyle":2,"customOrder":3}
        """
        let source = try JSONDecoder().decode(RssSource.self, from: Data(json.utf8))
        XCTAssertTrue(source.usesRules)
        XCTAssertEqual(source.ruleNextPage, "PAGE")
        XCTAssertEqual(source.customOrder, 3)
    }
}
