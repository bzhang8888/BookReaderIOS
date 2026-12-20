import XCTest
import BookSourceModel
import NetworkClient
@testable import WebBookOrchestrator

private actor RecordingClient: HTTPClient {
    private(set) var requests: [HTTPRequest] = []
    func fetch(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        return HTTPResponse(finalURL: request.url, statusCode: 200, body: "<p>x</p>")
    }
}

/// `webView` / `webJs` from a rule URL's options reach the HTTP client, which decides whether
/// to load the page in a browser.
final class WebViewRequestOptionTests: XCTestCase {
    func testWebViewOptionsAreForwarded() async throws {
        let client = RecordingClient()
        let source = BookSource(bookSourceUrl: "https://site.test", bookSourceName: "测试")
        _ = try await SourceFetcher.fetch("/c/1.html,{'webView': true, 'webJs': 'document.title'}", source: source, httpClient: client)
        _ = try await SourceFetcher.fetch("/c/2.html,{\"webView\": true}", source: source, httpClient: client, webJs: "getContent()")
        _ = try await SourceFetcher.fetch("/c/3.html", source: source, httpClient: client, webJs: "unused")
        let requests = await client.requests
        XCTAssertEqual(requests.map(\.url), ["https://site.test/c/1.html", "https://site.test/c/2.html", "https://site.test/c/3.html"])
        XCTAssertEqual(requests.map(\.useWebView), [true, true, false])
        XCTAssertEqual(requests[0].webJs, "document.title")
        XCTAssertEqual(requests[1].webJs, "getContent()")
    }
}
