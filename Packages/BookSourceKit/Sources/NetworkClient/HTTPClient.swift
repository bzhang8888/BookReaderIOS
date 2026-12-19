import Foundation

public struct HTTPRequest {
    public var url: String
    public var method: String
    public var headers: [String: String]
    public var body: Data?
    /// Real book sources are frequently slow or dead; a generous-but-finite default keeps a
    /// single bad source from hanging a whole search/TOC fetch indefinitely.
    public var timeout: TimeInterval

    public init(
        url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
        timeout: TimeInterval = 15
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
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

public enum HTTPClientError: Error, Equatable {
    case invalidURL(String)
    case nonTextResponse
}

public protocol HTTPClient: Sendable {
    func fetch(_ request: HTTPRequest) async throws -> HTTPResponse
}
