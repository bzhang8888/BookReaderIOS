import Foundation

/// Which selector language a (mode-prefix-stripped) rule string should be evaluated as.
public enum RuleMode: Equatable {
    /// Plain jsoup dot-chain (no prefix, or `@@` escape into it explicitly).
    case defaultChain
    /// `@css:selector@keyword` — one selector, not a multi-step chain.
    case cssSingle
    /// `@Json:`/`$.`/`$[` prefix.
    case json
    /// `@XPath:` prefix or leading `/`.
    case xpath
    /// A `:`-prefixed rule on `bookList`/`chapterList`/`ruleBookInfo.init` — regex-matched
    /// against the raw content, one row (`[wholeMatch, group1, group2, ...]`) per match.
    case allInOneRegex
    /// A rule string containing a bare `$1`/`$2`-style reference, evaluated against a
    /// `.regexRow` content (an AllInOne match's capture groups) rather than HTML/JSON — e.g.
    /// `chapterName: "$2"` reading capture group 2 of the sibling `chapterList` match.
    case regexTemplate
}

/// Tokenizes a single rule-string field (e.g. one `SearchRule.bookList` value) into its mode and
/// bare selector, with the mode prefix and trailing `##` regex suffix stripped off.
///
/// Deliberately out of scope for v1 (see the project plan): `{{ }}` embedded JS, and
/// `<js>`/`@js:`/`@webjs:` pipeline segments. Rules using any of these throw rather than
/// silently mis-parsing, so the app can report "unsupported" instead of producing a confidently
/// wrong result.
public enum RuleStringParser {
    public struct ParsedRule: Equatable {
        public var mode: RuleMode
        public var selector: String
        public var regexSuffix: RegexSuffix?
    }

    private static let regexRowReferencePattern = try! NSRegularExpression(pattern: #"\$\d{1,2}"#)

    /// - Parameter contentIsJSON: whether the current page's fetched body was sniffed as JSON
    ///   (see `JSONContentSniffer`). Per Legado's real behavior this is page-level and sticky: an
    ///   otherwise-unprefixed rule falls back to JSON mode instead of the Default jsoup chain
    ///   when true, even if the rule text looks like a CSS selector.
    /// - Parameter allowRegexTemplate: `false` re-reads a `$N`-looking rule as an ordinary rule
    ///   (used when the content isn't an AllInOne row, so the `$N` can't have meant a group).
    public static func parse(_ rule: String, contentIsJSON: Bool = false, allowRegexTemplate: Bool = true) throws -> ParsedRule {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.range(of: "@webjs:", options: [.caseInsensitive]) != nil {
            throw RuleEngineError.unsupportedFeature(.webJs)
        }
        if trimmed.contains("<js>") || trimmed.range(of: "@js:", options: [.caseInsensitive]) != nil {
            throw RuleEngineError.notYetImplemented("<js>/@js: pipeline segments (planned for Phase 2)")
        }
        if trimmed.contains("{{") {
            throw RuleEngineError.notYetImplemented("Embedded {{ }} JS (planned for Phase 2)")
        }
        if trimmed.contains("{$.") || trimmed.contains("{$[") {
            throw RuleEngineError.notYetImplemented(
                "Embedded {$.path} JSONPath substitution (planned alongside Phase 2 JS work)"
            )
        }

        if trimmed.hasPrefix(":") {
            return ParsedRule(mode: .allInOneRegex, selector: String(trimmed.dropFirst()), regexSuffix: nil)
        }

        let (withoutSuffix, suffix) = RegexSuffixParser.extract(from: trimmed)

        // A bare "$1"/"$2" reference means this rule reads an AllInOne sibling's capture groups.
        // Looked for only in the selector part: a "$1" in the "##pattern##$1" suffix is just a
        // regex replacement (checking the whole string used to misread ~180 real sources).
        if allowRegexTemplate,
           regexRowReferencePattern.firstMatch(in: withoutSuffix, range: NSRange(location: 0, length: (withoutSuffix as NSString).length)) != nil {
            return ParsedRule(mode: .regexTemplate, selector: withoutSuffix, regexSuffix: suffix)
        }

        let (mode, selector) = detectMode(withoutSuffix, contentIsJSON: contentIsJSON)
        return ParsedRule(mode: mode, selector: selector, regexSuffix: suffix)
    }

    private static func detectMode(_ rule: String, contentIsJSON: Bool) -> (RuleMode, String) {
        if let range = prefixRange(rule, prefix: "@css:") {
            return (.cssSingle, String(rule[range.upperBound...]))
        }
        if rule.hasPrefix("@@") {
            return (.defaultChain, String(rule.dropFirst(2)))
        }
        if let range = prefixRange(rule, prefix: "@xpath:") {
            return (.xpath, String(rule[range.upperBound...]))
        }
        if let range = prefixRange(rule, prefix: "@json:") {
            return (.json, String(rule[range.upperBound...]))
        }
        if rule.hasPrefix("$.") || rule.hasPrefix("$[") {
            return (.json, rule)
        }
        if rule.hasPrefix("/") {
            return (.xpath, rule)
        }
        return (contentIsJSON ? .json : .defaultChain, rule)
    }

    private static func prefixRange(_ rule: String, prefix: String) -> Range<String.Index>? {
        guard let range = rule.range(of: prefix, options: [.caseInsensitive]),
              range.lowerBound == rule.startIndex else { return nil }
        return range
    }
}
