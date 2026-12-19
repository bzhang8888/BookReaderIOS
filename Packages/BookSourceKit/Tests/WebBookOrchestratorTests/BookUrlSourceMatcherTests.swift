import XCTest
import BookSourceModel
@testable import WebBookOrchestrator

final class BookUrlSourceMatcherTests: XCTestCase {
    private func source(_ url: String, pattern: String? = nil, enabled: Bool = true, type: Int = 0) -> BookSource {
        BookSource(bookSourceUrl: url, bookSourceName: url, bookSourceType: type, enabled: enabled, bookUrlPattern: pattern)
    }

    func testBaseUrl() {
        XCTAssertEqual(BookUrlSourceMatcher.baseUrl(of: "https://www.example.com/book/1.html"), "https://www.example.com")
        XCTAssertEqual(BookUrlSourceMatcher.baseUrl(of: "http://example.com:8080/a"), "http://example.com:8080")
        XCTAssertEqual(BookUrlSourceMatcher.baseUrl(of: "https://example.com"), "https://example.com")
        XCTAssertNil(BookUrlSourceMatcher.baseUrl(of: "example.com/book/1"))
        XCTAssertNil(BookUrlSourceMatcher.baseUrl(of: "ftp://example.com/x"))
    }

    func testExactDomainMatchWinsAndIgnoresCaseAndTrailingSlash() {
        let sources = [source("https://other.com"), source("https://WWW.Example.com/")]
        XCTAssertEqual(
            BookUrlSourceMatcher.source(for: "https://www.example.com/book/42", in: sources)?.bookSourceUrl,
            "https://WWW.Example.com/"
        )
    }

    func testFallsBackToBookUrlPatternFullMatch() {
        let sources = [
            source("https://www.example.com", pattern: #"https?://m\.other\.com/book/\d+/"#),
            source("https://second.com", pattern: #"https://m\.other\.com/.*"#)
        ]
        // First pattern requires a trailing slash; full-match semantics means it must not match.
        XCTAssertEqual(
            BookUrlSourceMatcher.source(for: "https://m.other.com/book/7", in: sources)?.bookSourceUrl,
            "https://second.com"
        )
        XCTAssertEqual(
            BookUrlSourceMatcher.source(for: "https://m.other.com/book/7/", in: sources)?.bookSourceUrl,
            "https://www.example.com"
        )
    }

    func testSkipsDisabledNonTextAndNonePatterns() {
        let sources = [
            source("https://www.example.com", enabled: false),
            source("https://audio.com", pattern: ".*", type: 1),
            source("https://none.com", pattern: "NONE")
        ]
        XCTAssertNil(BookUrlSourceMatcher.source(for: "https://www.example.com/book/1", in: sources))
    }

    func testInvalidPatternIsIgnoredNotFatal() {
        let sources = [source("https://bad.com", pattern: "(unclosed"), source("https://good.com", pattern: "https://x\\.com/.*")]
        XCTAssertEqual(BookUrlSourceMatcher.source(for: "https://x.com/b", in: sources)?.bookSourceUrl, "https://good.com")
    }

    func testUrlsSplitsLinesTrimsAndDedups() {
        let pasted = "  https://a.com/1  \n\nhttps://b.com/2\r\nhttps://a.com/1\n"
        XCTAssertEqual(BookUrlSourceMatcher.urls(in: pasted), ["https://a.com/1", "https://b.com/2"])
    }

    func testBookUrlPatternDecodesFromLegadoJson() throws {
        let json = #"{"bookSourceUrl":"https://a.com","bookSourceName":"A","bookUrlPattern":"https://a\\.com/book/.*"}"#
        let decoded = try JSONDecoder().decode(BookSource.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.bookUrlPattern, #"https://a\.com/book/.*"#)
        let roundTripped = try JSONDecoder().decode(BookSource.self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(roundTripped.bookUrlPattern, decoded.bookUrlPattern)
    }
}
