import Foundation

public struct HTTPRequest {
    public var url: String
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    /// Real book sources are frequently slow or dead; a generous-but-finite default keeps a
    /// single bad source from hanging a whole search/TOC fetch indefinitely.
    public var timeout: TimeInterval
    /// Legado's `"webView": true`: the page should be loaded in a browser (it needs JS to render,
    /// or sits behind a challenge). Clients without a browser treat it as a plain request.
    public var useWebView: Bool
    /// JS to run in that browser once the page has loaded; its result becomes the body (Legado's
    /// `webJs`). Ignored without `useWebView`.
    public var webJs: String?

    public init(
        url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
        timeout: TimeInterval = 15, useWebView: Bool = false, webJs: String? = nil
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
        self.useWebView = useWebView
        self.webJs = webJs
    }

    /// The User-Agent this request is sent with (header names are case-insensitive).
    public var userAgent: String? {
        headers.first { $0.key.caseInsensitiveCompare("User-Agent") == .orderedSame }?.value
    }
}

public struct HTTPResponse {
    /// The final URL after any redirects — chapter/TOC/content rules resolve relative URLs
    /// against this, not the originally-requested URL.
    public var finalURL: String
    public var statusCode: Int
    public var body: String
    /// Response headers, keyed by field name as returned by `HTTPURLResponse` -- not consumed by
    /// any rule-engine code (book source rules only ever look at `body`), but useful for the
    /// developer toolbox's HTTP debugger. Defaults to empty so every existing call site (stub
    /// clients in tests, `WebDAVClient` fixtures) keeps compiling unchanged.
    public var headers: [String: String]
    /// The undecoded response bytes, for callers that need binary content (an .epub from WebDAV)
    /// or want to run their own charset detection. `nil` from clients that only produce text
    /// (test stubs); `URLSessionHTTPClient` always fills it.
    public var rawBody: Data?

    public init(finalURL: String, statusCode: Int, body: String, headers: [String: String] = [:], rawBody: Data? = nil) {
        self.finalURL = finalURL
        self.statusCode = statusCode
        self.body = body
        self.headers = headers
        self.rawBody = rawBody
    }
}

public enum HTTPClientError: Error, Equatable, CustomStringConvertible {
    case invalidURL(String)
    case nonTextResponse
    /// The site answered with a Cloudflare (or similar) "are you human" page. Passing it once in
    /// a browser with the same User-Agent stores a clearance cookie that later requests reuse.
    case humanVerificationRequired(url: String, userAgent: String?)

    public var description: String {
        switch self {
        case .invalidURL(let url): return "invalidURL(\(url))"
        case .nonTextResponse: return "nonTextResponse"
        case .humanVerificationRequired(let url, _): return "网站开启了人机验证（Cloudflare），需要在浏览器里验证一次：\(url)"
        }
    }
}

public protocol HTTPClient: Sendable {
    func fetch(_ request: HTTPRequest) async throws -> HTTPResponse
}
