import Foundation
import BookSourceModel

/// A request the JS bridge (`java.ajax`, `java.connect`, `java.post`, ...) wants made. JS calls
/// are synchronous, so the bridge hands this to `RuleEvaluationContext.fetchSync`, which the
/// orchestrator layer implements on top of its real HTTP stack.
public struct RuleHTTPRequest: Equatable, Sendable {
    public var url: String
    public var method: String
    public var headers: [String: String]
    public var body: String?

    public init(url: String, method: String = "GET", headers: [String: String] = [:], body: String? = nil) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
    }
}

public struct RuleHTTPResponse: Equatable, Sendable {
    public var url: String
    public var statusCode: Int
    public var body: String
    public var headers: [String: String]

    public init(url: String, statusCode: Int, body: String, headers: [String: String] = [:]) {
        self.url = url
        self.statusCode = statusCode
        self.body = body
        self.headers = headers
    }
}

/// Values rules and JS stash for later (`@put:{k:rule}` / `@get:{k}`, `java.put`/`java.get`,
/// `source.setVariable`, `book.putVariable`, `cache.put`, ...). Process-wide and in memory,
/// keyed by scope, so a value a search page puts is still there when the detail/toc/content
/// pages of the same source read it -- the way Legado keeps them on its book/source objects.
public final class RuleVariableStore: @unchecked Sendable {
    public static let shared = RuleVariableStore()

    private var values: [String: [String: String]] = [:]
    private let lock = NSLock()

    public init() {}

    public func get(_ key: String, scope: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[scope]?[key]
    }

    public func put(_ key: String, _ value: String?, scope: String) {
        lock.lock(); defer { lock.unlock() }
        values[scope, default: [:]][key] = value
    }
}

/// Everything a rule evaluation can see beyond the content it's applied to: where the page came
/// from, which source/book/chapter it's for, and the hooks JS needs (synchronous HTTP, Chinese
/// conversion). One context lives for one page's worth of extraction and is used from a single
/// task at a time; it also owns that page's JavaScriptCore context, created lazily on first use.
public final class RuleEvaluationContext {
    public var baseURL: String
    public var source: BookSource?
    /// `book.*` in JS: name, author, bookUrl, tocUrl, kind, intro, coverUrl, ...
    public var book: [String: String]
    /// `chapter.*` in JS: title, url, index, ...
    public var chapter: [String: String]
    public var key: String?
    public var page: Int?
    /// The page's raw body, `src`/top-level `result` in JS.
    public var rawBody: String? {
        didSet { cachedPageJSON = nil }
    }
    var cachedPageJSON: JSONValue?
    public var variables: RuleVariableStore
    /// Synchronous HTTP for the JS bridge. `nil` makes every bridge request fail (returns "").
    public var fetchSync: ((RuleHTTPRequest) -> RuleHTTPResponse?)?
    /// `java.t2s`/`java.s2t`: (text, toSimplified) -> converted text.
    public var convertChinese: ((String, Bool) -> String)?
    /// Messages from `java.log`/`toast`, for debugging views.
    public var logHandler: ((String) -> Void)?

    /// The content `java.getString(...)` evaluates against -- the item or page currently being
    /// extracted, replaceable from JS with `java.setContent(...)`.
    var currentContent: RuleContent?

    #if canImport(JavaScriptCore)
    lazy var jsEvaluator = JSEvaluator(context: self)
    #endif

    public init(
        baseURL: String, source: BookSource? = nil, book: [String: String] = [:], chapter: [String: String] = [:],
        key: String? = nil, page: Int? = nil, rawBody: String? = nil, variables: RuleVariableStore = .shared,
        fetchSync: ((RuleHTTPRequest) -> RuleHTTPResponse?)? = nil, convertChinese: ((String, Bool) -> String)? = nil
    ) {
        self.baseURL = baseURL
        self.source = source
        self.book = book
        self.chapter = chapter
        self.key = key
        self.page = page
        self.rawBody = rawBody
        self.variables = variables
        self.fetchSync = fetchSync
        self.convertChinese = convertChinese
    }

    /// Scope for `@put`/`@get`/`java.put`/`java.get`: per source, matching Legado where they
    /// end up on the book/source being read.
    var variableScope: String { "rule:" + (source?.bookSourceUrl ?? "") }
    var sourceScope: String { "source:" + (source?.bookSourceUrl ?? "") }
    var bookScope: String { "book:" + (book["bookUrl"] ?? "") }
    var chapterScope: String { "chapter:" + (chapter["url"] ?? "") }

    public func log(_ message: String) {
        logHandler?(message)
    }
}
