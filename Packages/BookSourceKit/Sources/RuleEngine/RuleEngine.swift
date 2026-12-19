import Foundation
import SwiftSoup

/// Top-level façade. A rule is first split into its rule and JS pieces (`RuleSegmenter`, see
/// `RulePipeline.swift`); each plain piece goes through mode-detect (JSON-content-aware) →
/// combinator-split → per-branch evaluate → combine → trailing regex suffix, with `{{ }}`/
/// `{$.path}` templates and `@put`/`@get` handled first. JS pieces run in JavaScriptCore on Apple
/// platforms (`JSEvaluator`) and throw `.notYetImplemented` elsewhere.
public enum RuleEngine {
    /// Extracts a list of strings from `content` for a single rule field. `context` carries what
    /// JS and templates can see (base URL, source, book, HTTP for `java.ajax`, ...).
    public static func extractStringList(
        _ rule: String, from content: RuleContent, context: RuleEvaluationContext? = nil
    ) throws -> [String] {
        try runStringPipeline(rule, content: content, context: context, asList: true)
    }

    /// Convenience for fields that only ever want a single value: the first extracted string.
    public static func extractString(
        _ rule: String, from content: RuleContent, context: RuleEvaluationContext? = nil
    ) throws -> String? {
        try runStringPipeline(rule, content: content, context: context, asList: false).first
    }

    /// Extracts a list of *items* for a `bookList`/`chapterList`-style rule, preserving each
    /// item's content type (HTML element or JSON value) so per-item sub-field rules can be
    /// evaluated against it in turn without re-sniffing.
    public static func extractItems(
        _ rule: String, from content: RuleContent, context: RuleEvaluationContext? = nil
    ) throws -> [RuleContent] {
        try runItemPipeline(rule, content: content, context: context)
    }

    /// A plain (JS-free, template-free) rule against `content`.
    static func plainExtractStringList(_ rule: String, from content: RuleContent) throws -> [String] {
        var parsed = try RuleStringParser.parse(rule, contentIsJSON: content.isJSON)
        if parsed.mode == .regexTemplate, !content.isRegexRow {
            parsed = try RuleStringParser.parse(rule, contentIsJSON: content.isJSON, allowRegexTemplate: false)
        }
        if parsed.mode == .json, !content.isJSON, let json = content.embeddedJSON() {
            return try plainExtractStringList(rule, from: .json(json))
        }
        let (combinator, parts) = CombinatorSplitter.split(parsed.selector)

        let branches: [[String]] = try parts.map { part in
            try evaluateBranch(mode: parsed.mode, selector: part, content: content)
        }
        let combined = combine(branches, combinator: combinator)

        guard let suffix = parsed.regexSuffix else { return combined }
        return combined.map { RegexSuffixParser.apply(suffix, to: $0) }
    }

    static func plainExtractItems(_ rule: String, from content: RuleContent) throws -> [RuleContent] {
        let parsed = try RuleStringParser.parse(rule, contentIsJSON: content.isJSON, allowRegexTemplate: false)
        if parsed.mode == .json, !content.isJSON, let json = content.embeddedJSON() {
            return try plainExtractItems(rule, from: .json(json))
        }

        switch parsed.mode {
        case .defaultChain, .cssSingle, .xpath:
            guard case .html(let root) = content else {
                throw RuleEngineError.invalidRule("Default/CSS/XPath rule applied to non-HTML content")
            }
            let (combinator, parts) = CombinatorSplitter.split(parsed.selector)
            var branches: [Elements] = []
            for part in parts {
                let matched: Elements
                if parsed.mode == .xpath {
                    matched = try XPathEvaluator.extractElements(part, root: root)
                } else {
                    let selectorText = elementsSelector(for: parsed.mode, rawPart: part)
                    matched = try CSSChainEvaluator.evaluateElements(selectorText, root: root)
                }
                branches.append(matched)
                if combinator == .firstNonEmpty && !matched.array().isEmpty { break }
            }
            return mergeElements(branches, combinator: combinator).array().map { RuleContent.html(rootElement: $0) }

        case .json:
            guard case .json(let root) = content else {
                throw RuleEngineError.invalidRule("JSON rule applied to non-JSON content")
            }
            let values = JSONPathEvaluator.extractValues(parsed.selector, from: root)
            // Legado's JsonPath read of `$.data.list` returns the List itself, whose elements are
            // the items -- the same as `$.data.list[*]`.
            if values.count == 1, case .array(let elements) = values[0] {
                return elements.map { RuleContent.json($0) }
            }
            return values.map { RuleContent.json($0) }

        case .allInOneRegex:
            let rows = try AllInOneRegex.extractRows(pattern: parsed.selector, from: try content.rawText())
            return rows.map { RuleContent.regexRow($0) }

        case .regexTemplate:
            throw RuleEngineError.invalidRule(
                "A bare \"$N\" rule reads a sibling AllInOne match's capture groups -- it doesn't produce a list of items itself"
            )
        }
    }

    // MARK: - Branch evaluation

    private static func evaluateBranch(mode: RuleMode, selector: String, content: RuleContent) throws -> [String] {
        switch mode {
        case .defaultChain, .cssSingle, .xpath:
            guard case .html(let root) = content else {
                throw RuleEngineError.invalidRule("Default/CSS/XPath rule applied to non-HTML content")
            }
            switch mode {
            case .cssSingle: return try CSSChainEvaluator.extractStrings(cssSingle: selector, root: root)
            case .xpath: return try XPathEvaluator.extractStrings(selector, root: root)
            default: return try CSSChainEvaluator.extractStrings(chain: selector, root: root)
            }
        case .json:
            guard case .json(let root) = content else {
                throw RuleEngineError.invalidRule("JSON rule applied to non-JSON content")
            }
            return JSONPathEvaluator.extractStrings(selector, from: root)
        case .regexTemplate:
            guard case .regexRow(let row) = content else {
                throw RuleEngineError.invalidRule("\"$N\" rule applied to content that isn't an AllInOne regex match row")
            }
            return [RegexRowTemplate.substitute(selector, row: row)]
        case .allInOneRegex:
            throw RuleEngineError.invalidRule(
                "AllInOne (':'-prefixed) rules only apply to bookList/chapterList/init -- use extractItems, not a single-value extraction"
            )
        }
    }

    /// `@css:` mode's elements-selection ignores a trailing `@keyword`, if present — rare for
    /// `bookList`-style rules, but harmless to tolerate.
    private static func elementsSelector(for mode: RuleMode, rawPart: String) -> String {
        let trimmed = rawPart.trimmingCharacters(in: .whitespaces)
        guard mode == .cssSingle, let atIndex = trimmed.lastIndex(of: "@") else { return trimmed }
        return String(trimmed[trimmed.startIndex..<atIndex])
    }

    // MARK: - Combining

    private static func combine(_ branches: [[String]], combinator: Combinator?) -> [String] {
        guard let combinator else { return branches.first ?? [] }
        switch combinator {
        case .concat:
            return branches.flatMap { $0 }.filter { !$0.isEmpty }
        case .firstNonEmpty:
            for branch in branches {
                let nonEmpty = branch.filter { !$0.isEmpty }
                if !nonEmpty.isEmpty { return nonEmpty }
            }
            return []
        case .zip:
            let count = branches.map(\.count).min() ?? 0
            var zipped: [String] = []
            for i in 0..<count {
                for branch in branches { zipped.append(branch[i]) }
            }
            return zipped
        }
    }

    private static func mergeElements(_ branches: [Elements], combinator: Combinator?) -> Elements {
        guard let combinator else { return branches.first ?? Elements() }
        let result = Elements()
        switch combinator {
        case .firstNonEmpty:
            for branch in branches where !branch.array().isEmpty {
                for el in branch.array() { result.add(el) }
                break
            }
        case .concat, .zip:
            // Zip has no well-defined meaning for raw element/value lists in real-world sources;
            // v1 treats it the same as concat rather than guessing.
            for branch in branches {
                for el in branch.array() { result.add(el) }
            }
        }
        return result
    }
}
