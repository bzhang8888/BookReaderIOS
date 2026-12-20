import XCTest
import BookSourceModel
import NetworkClient
@testable import WebBookOrchestrator

/// Answers by URL substring; can throw a 人机验证, stall, and count concurrent requests.
private actor ScriptedClient: HTTPClient {
    var routes: [(contains: String, body: String)]
    var challengeContaining: String?
    var delayNanoseconds: UInt64 = 0
    private(set) var inFlight = 0
    private(set) var maxInFlight = 0

    init(routes: [(contains: String, body: String)], challengeContaining: String? = nil, delayNanoseconds: UInt64 = 0) {
        self.routes = routes
        self.challengeContaining = challengeContaining
        self.delayNanoseconds = delayNanoseconds
    }

    func fetch(_ request: HTTPRequest) async throws -> HTTPResponse {
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }
        if delayNanoseconds > 0 { try await Task.sleep(nanoseconds: delayNanoseconds) }
        if let challengeContaining, request.url.contains(challengeContaining) {
            throw HTTPClientError.humanVerificationRequired(url: request.url, userAgent: nil)
        }
        // Longest match first so "/search" doesn't shadow more specific routes.
        for route in routes.sorted(by: { $0.contains.count > $1.contains.count }) where request.url.contains(route.contains) {
            return HTTPResponse(finalURL: request.url, statusCode: 200, body: route.body)
        }
        return HTTPResponse(finalURL: request.url, statusCode: 200, body: "<html></html>")
    }
}

final class SourceHealthCheckTests: XCTestCase {
    private func source(_ host: String = "example.com") -> BookSource {
        var search = SearchRule()
        search.bookList = "@css:.item"
        search.name = "@css:.name@text"
        search.bookUrl = "@css:.name@href"
        var info = BookInfoRule()
        info.name = "@css:.title@text"
        info.tocUrl = "@css:.toc-link@href"
        var toc = TocRule()
        toc.chapterList = "@css:.toc li"
        toc.chapterName = "@css:a@text"
        toc.chapterUrl = "@css:a@href"
        var content = ContentRule()
        content.content = "@css:.content p@text"
        return BookSource(
            bookSourceUrl: "https://\(host)", bookSourceName: host,
            searchUrl: "https://\(host)/search?wd={{key}}",
            ruleSearch: search, ruleBookInfo: info, ruleToc: toc, ruleContent: content
        )
    }

    private let bookPages: [(contains: String, body: String)] = [
        ("/book/1/toc", #"<div class="toc"><li><a href="/c/1">第一章</a></li></div>"#),
        ("/book/1", #"<h1 class="title">斗罗大陆</h1><a class="toc-link" href="/book/1/toc">目录</a>"#),
        ("/c/1", #"<div class="content"><p>正文内容。</p></div>"#),
    ]

    private func searchHit() -> String {
        #"<ul><li class="item"><a class="name" href="/book/1">斗罗大陆</a></li></ul>"#
    }

    func testHealthySourceWithFirstKeyword() async {
        let client = ScriptedClient(routes: bookPages + [("/search", searchHit())])
        let result = await SourceHealthCheck.check(source(), httpClient: client)
        XCTAssertTrue(result.isHealthy, "\(result.stageResults)")
        XCTAssertEqual(result.keyword, "我的")
        XCTAssertNil(result.firstFailure)
        XCTAssertNil(result.verificationURL)
    }

    func testFallsBackToSecondKeywordWhenTheFirstFindsNothing() async {
        let encoded = "斗罗大陆".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let client = ScriptedClient(routes: bookPages + [
            ("/search", "<ul></ul>"),
            ("/search?wd=\(encoded)", searchHit()),
            ("/search?wd=斗罗大陆", searchHit()),
        ])
        let result = await SourceHealthCheck.check(source(), httpClient: client)
        XCTAssertEqual(result.keyword, "斗罗大陆")
        XCTAssertTrue(result.isHealthy, "\(result.stageResults)")
    }

    func testChallengeIsReportedWithThePageToVerify() async {
        let client = ScriptedClient(routes: bookPages + [("/search", searchHit())], challengeContaining: "/search")
        let result = await SourceHealthCheck.check(source(), httpClient: client)
        XCTAssertFalse(result.isHealthy)
        XCTAssertEqual(result.firstFailure?.stage, .search)
        XCTAssertEqual(result.firstFailure?.detail, "需要人机验证")
        XCTAssertNotNil(result.verificationURL)
        XCTAssertTrue(result.verificationURL?.contains("/search") ?? false)
    }

    func testSlowSourceTimesOut() async {
        let client = ScriptedClient(routes: bookPages + [("/search", searchHit())], delayNanoseconds: 3_000_000_000)
        let result = await SourceHealthCheck.check(source(), httpClient: client, timeout: 1)
        XCTAssertTrue(result.timedOut)
        XCTAssertFalse(result.isHealthy)
        XCTAssertEqual(result.firstFailure?.detail, "超时")
    }

    func testCheckAllRespectsTheConcurrencyLimitAndReturnsEverySource() async {
        let client = ScriptedClient(routes: bookPages + [("/search", searchHit())], delayNanoseconds: 20_000_000)
        let sources = (1...7).map { source("s\($0).example.com") }
        var results: [SourceHealthResult] = []
        for await result in SourceHealthCheck.checkAll(sources, httpClient: client, concurrency: 2) {
            results.append(result)
        }
        XCTAssertEqual(Set(results.map(\.source.bookSourceUrl)), Set(sources.map(\.bookSourceUrl)))
        XCTAssertTrue(results.allSatisfy(\.isHealthy))
        let peak = await client.maxInFlight
        XCTAssertLessThanOrEqual(peak, 2)
    }

    func testReportRoundTrip() {
        let pass = SourceHealthResult(
            source: source("a.com"),
            stageResults: SourceHealthCheck.coreStages.map { SourceValidationStageResult(stage: $0, success: true, detail: "") },
            keyword: "我的", elapsedMilliseconds: 1234
        )
        let verify = SourceHealthResult(
            source: source("b.com"),
            stageResults: [
                SourceValidationStageResult(stage: .domain, success: true, detail: ""),
                SourceValidationStageResult(stage: .search, success: false, detail: "需要人机验证", verificationURL: "https://b.com/search"),
            ],
            keyword: "我的", elapsedMilliseconds: 99
        )
        let fail = SourceHealthResult(source: source("c.com"), stageResults: [], keyword: "我的", elapsedMilliseconds: 5)
        let report = CandidateCheckReport.render([fail, verify, pass], total: 10)
        XCTAssertTrue(report.hasPrefix(CandidateCheckReport.header))
        XCTAssertTrue(report.contains("已检测 3/10，通过 1，待验证 1"))
        XCTAssertTrue(report.contains("VERIFY\thttps://b.com"))
        XCTAssertFalse(report.contains("c.com"))
        let parsed = CandidateCheckReport.passing(in: report)
        XCTAssertEqual(parsed.map(\.url), ["https://a.com"])
        XCTAssertEqual(parsed.first?.milliseconds, 1234)
    }
}
