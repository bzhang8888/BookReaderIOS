import Foundation
import RuleEngine
import BookSourceModel
import NetworkClient

/// Resolves a `BookSource.searchUrl` template into an actual request. Real book sources use two
/// shapes: a plain URL with `{{key}}`/`{{page}}` placeholders, or `url,{"method":"POST",...}`
/// (a JSON options blob appended after the URL with a comma) for sources that search via POST.
public enum SearchURLBuilder {
    public struct BuiltRequest: Equatable {
        public var url: String
        public var method: String
        public var body: String?
        public var headers: [String: String]
    }

    private struct RequestOptions: Codable {
        var method: String?
        var body: String?
        var headers: [String: String]?
        var charset: String?
    }

    public static func build(
        searchUrl: String, keyword: String, page: Int, baseHeaders: [String: String], resolveAgainst baseURL: String,
        context: RuleEvaluationContext? = nil
    ) throws -> BuiltRequest {
        let bindings = ["key": keyword, "page": String(page)]
        let jsContext = context

        guard let optionsRange = searchUrl.range(of: ",{") else {
            let url = URLResolver.resolve(try substitute(searchUrl, bindings: bindings, context: jsContext), against: baseURL)
            return BuiltRequest(url: url, method: "GET", body: nil, headers: baseHeaders)
        }

        let urlPart = String(searchUrl[..<optionsRange.lowerBound])
        let optionsPart = String(searchUrl[searchUrl.index(after: optionsRange.lowerBound)...])

        // The options are read once *before* substitution to learn the charset and body shape,
        // which decide how the keyword itself gets encoded (Legado's AnalyzeUrl does the same:
        // `URLEncoder.encode(value, charset)` for query/form values). A GBK site given a raw or
        // UTF-8-encoded keyword just returns zero results.
        let rawOptions = LenientJSON.strictText(optionsPart).data(using: .utf8).flatMap { try? JSONDecoder().decode(RequestOptions.self, from: $0) }
        let charset = rawOptions?.charset
        let legacyCharset = LegacyTextEncoding.kind(forCharset: charset) != nil
        let isFormBody = rawOptions?.body.map(Self.isFormBody) ?? false

        let urlKeyEncoder: (String) -> String = legacyCharset
            ? { LegacyTextEncoding.percentEncode($0, charset: charset) }
            : { $0 }
        let url = URLResolver.resolve(try substitute(urlPart, bindings: bindings, keyEncoder: urlKeyEncoder, context: jsContext), against: baseURL)
        // Form values are always escaped (UTF-8 when no charset is given), so a keyword containing
        // `&`/`=`/`+` can't break the form; a JSON/XML body keeps the raw keyword.
        let bodyKeyEncoder: (String) -> String = isFormBody
            ? { LegacyTextEncoding.percentEncode($0, charset: charset) }
            : { $0 }
        let resolvedOptionsJSON = try substitute(optionsPart, bindings: bindings, keyEncoder: bodyKeyEncoder, context: jsContext)

        guard let data = LenientJSON.strictText(resolvedOptionsJSON).data(using: .utf8),
              let options = try? JSONDecoder().decode(RequestOptions.self, from: data) else {
            return BuiltRequest(url: url, method: "GET", body: nil, headers: baseHeaders)
        }

        var headers = baseHeaders
        options.headers?.forEach { headers[$0.key] = $0.value }
        if let body = options.body, !headers.keys.contains(where: { $0.caseInsensitiveCompare("Content-Type") == .orderedSame }) {
            headers["Content-Type"] = Self.isFormBody(body) ? "application/x-www-form-urlencoded" : Self.structuredContentType(body)
        }
        return BuiltRequest(url: url, method: options.method?.uppercased() ?? "GET", body: options.body, headers: headers)
    }

    /// Anything that isn't JSON (`{`/`[`) or XML (`<`) is a `a=b&c=d` form, matching Legado.
    private static func isFormBody(_ body: String) -> Bool {
        guard let first = body.trimmingCharacters(in: .whitespacesAndNewlines).first else { return true }
        return first != "{" && first != "[" && first != "<"
    }

    private static func structuredContentType(_ body: String) -> String {
        body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") ? "text/xml; charset=UTF-8" : "application/json; charset=UTF-8"
    }

    /// Replaces every `{{ expression }}` segment with the JS-evaluated result of `expression`
    /// (`key`/`page` bound) — per the DSL, `{{ }}` inside a URL string is always JS, never a
    /// nested rule reference (unlike `{{ }}` inside a *rule* string, which is context-dependent).
    /// Templates with no `{{ }}` at all never touch JSRuntime, so plain literal search URLs work
    /// identically on every platform, not just where JavaScriptCore is available.
    private static func substitute(
        _ template: String, bindings: [String: String], keyEncoder: (String) -> String = { $0 },
        context: RuleEvaluationContext? = nil
    ) throws -> String {
        var result = ""
        var remainder = Substring(template)
        while let openRange = remainder.range(of: "{{") {
            result += remainder[remainder.startIndex..<openRange.lowerBound]
            let afterOpen = remainder[openRange.upperBound...]
            guard let closeRange = TemplateScanner.closingBraces(in: afterOpen) else {
                result += remainder[openRange.lowerBound...]
                remainder = Substring("")
                break
            }
            let expression = String(afterOpen[afterOpen.startIndex..<closeRange.lowerBound])
            if expression.trimmingCharacters(in: .whitespacesAndNewlines) == "key", let key = bindings["key"] {
                result += keyEncoder(key)
            } else if let native = SimpleTemplateExpression.evaluate(expression, bindings: bindings) {
                result += native
            } else if let context {
                // Real JS with the whole bridge (java.*, source, ...), key/page bound.
                result += try RuleEngine.evaluateExpression(expression, context: context)
            } else {
                result += try JSRuntime.evaluate(expression, bindings: bindings)
            }
            remainder = afterOpen[closeRange.upperBound...]
        }
        result += remainder
        return result
    }
}
