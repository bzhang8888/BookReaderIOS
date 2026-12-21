import Foundation
import RuleEngine

/// How a chapter's own pages are told apart while following 下一页 links: the same page written a
/// little differently (http / https, a trailing "/", a "#..." fragment, upper-case host, request
/// options after ",{", or the URL before a redirect) is still the same page, so its text isn't
/// added to the chapter a second time.
enum ContentPageKey {
    static func key(_ url: String) -> String {
        var text = RuleURLOptions.parse(url).url.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = text.firstIndex(of: "#") { text = String(text[..<hash]) }
        guard var parts = URLComponents(string: text), let host = parts.host else { return text }
        parts.scheme = nil
        parts.host = host.lowercased()
        if parts.port == 80 || parts.port == 443 { parts.port = nil }
        while parts.path.count > 1, parts.path.hasSuffix("/") { parts.path.removeLast() }
        if parts.query?.isEmpty == true { parts.query = nil }
        return parts.string ?? text
    }

    /// A page's text, for spotting the same page served at a different address.
    static func signature(_ texts: [String]) -> String? {
        let joined = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }
}
