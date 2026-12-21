import Foundation
import RuleEngine

/// Converts an HTML fragment (as returned by a content rule using the `html` keyword, e.g.
/// `@css:#content@html`) into readable plain text with paragraph breaks preserved.
///
/// Deliberately does NOT use SwiftSoup's `Element.text()` for the final step — jsoup-family
/// `.text()` normalizes whitespace (collapsing newlines into spaces), which would destroy the
/// paragraph breaks this formatter exists to preserve. Block-boundary tags are converted to `\n`
/// markers *before* stripping tags, so they survive.
public enum HTMLTextFormatter {
    /// `baseURL` (the chapter page) resolves relative image addresses. Each `<img>` becomes its own
    /// `ChapterImage` line instead of disappearing with the other tags.
    public static func plainText(from html: String, baseURL: String? = nil) -> String {
        var normalized = unifiedLineBreaks(html)
        // Images are swapped for a marker the tag stripper below doesn't touch, then restored as
        // image lines once the text is clean.
        var images: [String] = []
        normalized = replace(#"<img\b[^>]*>"#, in: normalized, options: [.caseInsensitive]) { tag in
            guard let source = ChapterImage.source(fromTag: tag) else { return "" }
            let unescaped = unescapeEntities(source)
            let resolved = baseURL.map { ChapterImage.resolve(unescaped, against: $0) } ?? unescaped
            images.append(resolved)
            return "\n\u{1}\(images.count - 1)\u{1}\n"
        }
        for pattern in blockBreakPatterns {
            normalized = replace(pattern, in: normalized, with: "\n")
        }
        normalized = replace(#"<[^>]*>"#, in: normalized, with: "")
        normalized = unescapeEntities(normalized)

        let lines = normalized
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { line -> String in
                guard line.hasPrefix("\u{1}"), line.hasSuffix("\u{1}"), line.count > 2,
                      let index = Int(line.dropFirst().dropLast()), images.indices.contains(index) else { return line }
                return ChapterImage.line(url: images[index])
            }

        return lines.joined(separator: "\n")
    }

    /// Replaces every whole match with `transform(match)`.
    private static func replace(
        _ pattern: String, in text: String, options: NSRegularExpression.Options, transform: (String) -> String
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        let ns = text as NSString
        var result = ""
        var lastEnd = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: lastEnd, length: match.range.location - lastEnd))
            result += transform(ns.substring(with: match.range))
            lastEnd = match.range.location + match.range.length
        }
        result += ns.substring(from: lastEnd)
        return result
    }

    /// Legado's `HtmlFormatter` line-break tags -- opening *and* closing, with any attributes, any
    /// case: `<br class="x">`, `</br>`, an unclosed `<p>一<p>二`, `<dd>` lists all start a new line
    /// (before, only a bare `<br>` and closing `</p></div></li></hN>` did, so such paragraphs ran
    /// together on one line).
    private static let blockBreakPatterns = [
        #"</?(?:div|p|br|hr|h[1-6]|article|dd|dl|dt|li|section|tr)\b[^>]*>"#
    ]

    /// `\r\n`, a lone `\r`, and the Unicode line / paragraph separators all as `\n`.
    public static func unifiedLineBreaks(_ text: String) -> String {
        guard text.contains("\r") || text.contains("\u{2028}") || text.contains("\u{2029}") else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
    }

    /// Chapter text whose line breaks were already lost upstream (a rule that flattens the page
    /// with `@text`) still shows where paragraphs started: a 首行缩进 of two full-width spaces, or
    /// four or more ordinary / non-breaking spaces, in the middle of a line. Each one starts a new
    /// line; indents at the start of a line are left for the reader's own 首行缩进.
    public static func splittingMergedParagraphs(_ text: String) -> String {
        let unified = unifiedLineBreaks(text)
        guard unified.contains("\u{3000}\u{3000}") || unified.contains("    ") || unified.contains("\u{00A0}") else { return unified }
        return replace(#"(?<=\S)[ \t\u00A0]*(?:\u3000{2,}|[ \u00A0]{4,})[ \t\u00A0\u3000]*(?=\S)"#, in: unified, with: "\n")
    }

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return text
        }
        let ns = text as NSString
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: template)
    }

    private static let namedEntities: [String: String] = [
        "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'",
        "&nbsp;": " ", "&ensp;": " ", "&emsp;": "\u{3000}", "&thinsp;": "", "&zwnj;": "", "&zwj;": ""
    ]

    private static func unescapeEntities(_ text: String) -> String {
        var result = text
        for (entity, replacement) in namedEntities {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        // Numeric entities: &#123; and &#x7B;
        result = replace(#"&#x([0-9A-Fa-f]+);"#, in: result) { hex in
            UInt32(hex, radix: 16).flatMap { Unicode.Scalar($0) }.map { String($0) } ?? ""
        }
        result = replace(#"&#([0-9]+);"#, in: result) { dec in
            UInt32(dec).flatMap { Unicode.Scalar($0) }.map { String($0) } ?? ""
        }
        return result
    }

    private static func replace(_ pattern: String, in text: String, transform: (String) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = ""
        var lastEnd = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: lastEnd, length: match.range.location - lastEnd))
            let captured = ns.substring(with: match.range(at: 1))
            result += transform(captured)
            lastEnd = match.range.location + match.range.length
        }
        result += ns.substring(from: lastEnd)
        return result
    }
}
