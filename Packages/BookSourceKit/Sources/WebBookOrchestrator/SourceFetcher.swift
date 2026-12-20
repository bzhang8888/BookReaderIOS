import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import BookSourceModel
import RuleEngine
import NetworkClient

/// Shared plumbing for the search/detail/toc/content/explore services: Legado-style request URLs
/// (`url,{"method":"POST",...}`), source headers (including a JS-computed `header`), and the
/// `RuleEvaluationContext` each page's rules run with -- base URL, source, book/chapter info,
/// synchronous HTTP for `java.ajax`, Chinese conversion for `java.t2s`.
public enum SourceFetcher {
    /// Fetches a URL a rule produced (or a source field holds), honouring its `,{...}` options.
    /// - Parameter webJs: JS to run in the browser when the URL asks for `webView` (e.g. the
    ///   source's `ruleContent.webJs`); a `webJs` in the URL's own options wins.
    public static func fetch(
        _ rawURL: String, source: BookSource, baseURL: String? = nil, httpClient: HTTPClient, webJs: String? = nil
    ) async throws -> HTTPResponse {
        let options = RuleURLOptions.parse(rawURL)
        let url = URLResolver.resolve(options.url, against: baseURL ?? source.bookSourceUrl)
        var headers = self.headers(for: source)
        options.headers.forEach { headers[$0.key] = $0.value }
        var body: Data?
        if let text = options.body {
            if let kind = LegacyTextEncoding.kind(forCharset: options.charset), let encoded = LegacyTextEncoding.encode(text, as: kind) {
                body = encoded
            } else {
                body = Data(text.utf8)
            }
            if !headers.keys.contains(where: { $0.caseInsensitiveCompare("Content-Type") == .orderedSame }) {
                let first = text.trimmingCharacters(in: .whitespacesAndNewlines).first
                headers["Content-Type"] = (first == "{" || first == "[") ? "application/json; charset=UTF-8" : "application/x-www-form-urlencoded"
            }
        }
        return try await httpClient.fetch(HTTPRequest(
            url: url, method: options.method, headers: headers, body: body,
            useWebView: options.webView, webJs: options.webJs ?? webJs
        ))
    }

    /// The rule context for one fetched page.
    public static func context(
        source: BookSource, response: HTTPResponse?, baseURL: String? = nil,
        book: [String: String] = [:], chapter: [String: String] = [:], key: String? = nil, page: Int? = nil
    ) -> RuleEvaluationContext {
        RuleEvaluationContext(
            baseURL: response?.finalURL ?? baseURL ?? source.bookSourceUrl,
            source: source, book: book, chapter: chapter, key: key, page: page, rawBody: response?.body,
            fetchSync: { syncFetch($0) },
            convertChinese: { text, toSimplified in
                ChineseTextConverter.convert(text, direction: toSimplified ? .traditionalToSimplified : .simplifiedToTraditional)
            }
        )
    }

    /// `source.parsedHeaders()`, or for a JS `header` (`@js:`/`<js>`) the JSON object it returns,
    /// over the default User-Agent.
    public static func headers(for source: BookSource) -> [String: String] {
        guard let header = source.header, RuleSegmenter.containsJS(header) else { return source.parsedHeaders() }
        var result = ["User-Agent": BookSource.defaultUserAgent]
        let context = self.context(source: source, response: nil)
        guard let json = try? RuleEngine.extractString(header, from: .json(.null), context: context),
              let object = LenientJSON.object(json) else { return result }
        for (key, value) in object { result[key] = "\(value)" }
        return result
    }

    /// The search URL with any JS run: a whole-JS `searchUrl` (`@js:`/`<js>`) returns the URL;
    /// `{{ }}` JS inside it is evaluated with the full bridge by `SearchURLBuilder`.
    public static func resolveTemplateURL(_ template: String, source: BookSource, key: String, page: Int) throws -> String {
        guard RuleSegmenter.containsJS(template) else { return template }
        let context = self.context(source: source, response: nil, key: key, page: page)
        return try RuleEngine.extractString(template, from: .json(.null), context: context) ?? ""
    }

    /// 发现 categories, running a JS `exploreUrl` first. Accepts both of Legado's shapes: the
    /// `name::url` lines and a JSON array of `{"title": ..., "url": ...}`.
    public static func exploreKinds(for source: BookSource) -> [ExploreKind] {
        var text = source.exploreUrl ?? ""
        if RuleSegmenter.containsJS(text) {
            let context = self.context(source: source, response: nil, page: 1)
            text = (try? RuleEngine.extractString(text, from: .json(.null), context: context)) ?? ""
        }
        return ExploreKindParser.parse(text)
    }

    /// Blocking HTTP for the JS bridge. Uses URLSession's own delegate queue, not Swift's
    /// cooperative pool, so waiting here can't starve the task that would complete it.
    static func syncFetch(_ request: RuleHTTPRequest) -> RuleHTTPResponse? {
        let encoded = request.url.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(CharacterSet(charactersIn: "%#")))
        guard let url = URL(string: request.url) ?? encoded.flatMap(URL.init(string:)) else { return nil }
        var urlRequest = URLRequest(url: url, timeoutInterval: 15)
        urlRequest.httpMethod = request.method
        request.headers.forEach { urlRequest.setValue($0.value, forHTTPHeaderField: $0.key) }
        if let body = request.body {
            urlRequest.httpBody = Data(body.utf8)
            if urlRequest.value(forHTTPHeaderField: "Content-Type") == nil {
                let first = body.trimmingCharacters(in: .whitespacesAndNewlines).first
                urlRequest.setValue((first == "{" || first == "[") ? "application/json; charset=UTF-8" : "application/x-www-form-urlencoded",
                                    forHTTPHeaderField: "Content-Type")
            }
        }

        let semaphore = DispatchSemaphore(value: 0)
        let box = ResponseBox()
        let task = URLSession.shared.dataTask(with: urlRequest) { data, response, _ in
            if let http = response as? HTTPURLResponse, let data {
                var headers: [String: String] = [:]
                for (key, value) in http.allHeaderFields { headers["\(key)"] = "\(value)" }
                let charset = CharsetDetector.detect(contentTypeHeader: http.value(forHTTPHeaderField: "Content-Type"), rawBytes: data)
                box.value = RuleHTTPResponse(
                    url: http.url?.absoluteString ?? request.url, statusCode: http.statusCode,
                    body: CharsetDetector.decode(data, charset: charset), headers: headers
                )
            }
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + 20) == .timedOut {
            task.cancel()
            return nil
        }
        return box.value
    }

    private final class ResponseBox: @unchecked Sendable {
        var value: RuleHTTPResponse?
    }
}

extension BookChapter {
    /// `chapter.*` in JS.
    var jsFields: [String: String] {
        ["title": title, "url": url, "index": String(index), "isVolume": isVolume ? "true" : "false", "tag": tag ?? ""]
    }
}

extension SourceFetcher {
    /// A rule-produced URL made absolute against the page it came from, keeping any `,{...}`
    /// request options attached.
    public static func absoluteURL(_ raw: String, against base: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = RuleURLOptions.parse(trimmed)
        guard options.url != trimmed else { return URLResolver.resolve(trimmed, against: base) }
        let suffix = trimmed.dropFirst(options.url.count)
        return URLResolver.resolve(options.url, against: base) + suffix
    }
}
