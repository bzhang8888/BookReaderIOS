import Foundation
import NetworkClient
import RuleEngine

/// 正文插图. Like Legado, an image in chapter text is kept as a line of its own -- `<img src="…">`
/// -- which the reader draws as a picture (and read-aloud skips). Pagination reserves a fixed
/// height for such a line, the same height the reader then draws it at.
public enum ChapterImage {
    /// The line stored in chapter text for one image.
    /// An address with `,{"headers":…}` options can contain double quotes, so those get single ones.
    public static func line(url: String) -> String {
        guard url.contains("\"") else { return "<img src=\"\(url)\">" }
        guard url.contains("'") else { return "<img src='\(url)'>" }
        return "<img src=\"\(url.replacingOccurrences(of: "\"", with: "&quot;"))\">"
    }

    /// The image address when this paragraph is an image line.
    public static func url(in paragraph: String) -> String? {
        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<img"), trimmed.hasSuffix(">"),
              trimmed.firstIndex(of: ">") == trimmed.index(before: trimmed.endIndex) else { return nil }
        return source(fromTag: trimmed)?.replacingOccurrences(of: "&quot;", with: "\"")
    }

    public static func isImageLine(_ paragraph: String) -> Bool { url(in: paragraph) != nil }

    /// The real picture of an `<img>` tag: lazy-load attributes first (`data-original`, `data-src`,
    /// ...) since many sites put a placeholder in `src`; `data:` URIs and empty values don't count.
    public static func source(fromTag tag: String) -> String? {
        for attribute in ["data-original", "data-src", "data-lazy-src", "data-echo", "src"] {
            if let value = attributeValue(attribute, in: tag), isUsable(value) { return value }
        }
        return nil
    }

    /// A relative address resolved against the chapter page. Legado lets an image address carry
    /// request options the same way any rule URL can (`url,{"headers":{...}}`); those stay as they
    /// are and only the URL part is resolved.
    public static func resolve(_ address: String, against base: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = RuleURLOptions.parse(trimmed).url
        guard url != trimmed, trimmed.hasPrefix(url) else { return URLResolver.resolve(trimmed, against: base) }
        return URLResolver.resolve(url, against: base) + trimmed.dropFirst(url.count)
    }

    /// How to download one picture: the book source's own headers (many sites refuse hotlinked
    /// images without their User-Agent / Referer), the chapter page as Referer when the source sets
    /// none, and whatever the address's own `,{"headers":…}` options add on top.
    public static func request(for address: String, sourceHeaders: [String: String], referer: String?) -> HTTPRequest {
        let options = RuleURLOptions.parse(address)
        var headers = sourceHeaders
        if let referer, !referer.isEmpty, value(of: "Referer", in: headers) == nil {
            headers["Referer"] = referer
        }
        for (key, value) in options.headers {
            for existing in headers.keys where existing.caseInsensitiveCompare(key) == .orderedSame {
                headers[existing] = nil
            }
            headers[key] = value
        }
        return HTTPRequest(
            url: options.url, method: options.method, headers: headers, body: options.body.map { Data($0.utf8) }, timeout: 30
        )
    }

    private static func value(of header: String, in headers: [String: String]) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(header) == .orderedSame }?.value
    }

    /// How tall an image is drawn (and measured for pagination): 62% of the page width, at most
    /// 80% of the page height, at least 80 points.
    public static func displayHeight(width: Double, pageHeight: Double) -> Double {
        guard width > 0 else { return 0 }
        let wanted = width * 0.62
        let cap = pageHeight > 0 ? pageHeight * 0.8 : wanted
        return max(min(wanted, cap), 80)
    }

    private static func isUsable(_ value: String) -> Bool {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard !v.isEmpty, !v.lowercased().hasPrefix("data:"), !v.lowercased().hasPrefix("javascript:") else { return false }
        return true
    }

    private static func attributeValue(_ name: String, in tag: String) -> String? {
        let pattern = "\\s\(NSRegularExpression.escapedPattern(for: name))\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = tag as NSString
        guard let match = regex.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)) else { return nil }
        for group in 1...3 {
            let range = match.range(at: group)
            if range.location != NSNotFound { return ns.substring(with: range) }
        }
        return nil
    }
}
