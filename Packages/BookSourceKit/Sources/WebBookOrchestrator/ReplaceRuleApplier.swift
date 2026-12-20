import Foundation
import BookSourceModel

public enum ReplaceRuleApplier {
    /// Which kind of text a call is purifying -- gates on `ReplaceRule.scopeTitle`/`scopeContent`.
    /// Chapter text uses `.content` (the default); titles go through `applyToTitles` /
    /// `displayTitles`.
    public enum TextKind {
        case title, content
    }

    /// Applies every enabled, in-scope rule, ordered by `ReplaceRule.order` -- in that order, each
    /// rule's output feeds the next. A malformed regex pattern is skipped rather than thrown, since
    /// one bad user-authored rule shouldn't break reading entirely.
    public static func apply(
        _ rules: [ReplaceRule], to text: String, bookName: String, sourceUrl: String, textKind: TextKind = .content
    ) -> String {
        applyReportingMatches(rules, to: text, bookName: bookName, sourceUrl: sourceUrl, textKind: textKind).result
    }

    /// Same transformation as `apply`, but also reports which rules actually hit something --
    /// lets the reader show "these are the purification rules that fired on this chapter" instead
    /// of just silently transforming the text. A rule counts as "matched" if it found something to
    /// replace in the text *as of that rule's turn* (i.e. against the output of prior rules in the
    /// chain, same as `apply` itself feeds each rule's output to the next).
    public static func applyReportingMatches(
        _ rules: [ReplaceRule], to text: String, bookName: String, sourceUrl: String, textKind: TextKind = .content
    ) -> (result: String, matchedRules: [ReplaceRule]) {
        var result = text
        var matched: [ReplaceRule] = []
        let ordered = rules.sorted { $0.order < $1.order }
        for rule in ordered
        where rule.enabled && appliesTo(textKind, rule: rule) && isInScope(rule, bookName: bookName, sourceUrl: sourceUrl) {
            guard !rule.pattern.isEmpty else { continue }
            if rule.isRegex {
                guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { continue }
                // A rule that blows its time limit (catastrophic backtracking) is skipped as if it
                // didn't match, leaving the text as the previous rules left it -- see
                // `TimedRegexReplace`.
                switch TimedRegexReplace.replace(regex, in: result, template: rule.replacement) {
                case let .replaced(replaced, didMatch):
                    if didMatch { matched.append(rule) }
                    result = replaced
                case .timedOut:
                    continue
                }
            } else {
                if result.contains(rule.pattern) {
                    matched.append(rule)
                }
                result = result.replacingOccurrences(of: rule.pattern, with: rule.replacement)
            }
        }
        return (result, matched)
    }

    /// Title purification for a whole TOC at once (Legado's "标题使用替换规则",
    /// `AppConfig.tocUiUseReplace`). Same rule filtering/ordering as `apply(..., textKind: .title)`,
    /// but each regex is compiled once for the whole list instead of once per title -- a TOC can
    /// have thousands of chapters.
    public static func applyToTitles(
        _ rules: [ReplaceRule], titles: [String], bookName: String, sourceUrl: String
    ) -> [String] {
        enum Step {
            case regex(NSRegularExpression, String)
            case literal(String, String)
        }
        let steps: [Step] = rules.sorted { $0.order < $1.order }.compactMap { rule in
            guard rule.enabled, rule.scopeTitle, !rule.pattern.isEmpty,
                  isInScope(rule, bookName: bookName, sourceUrl: sourceUrl) else { return nil }
            if rule.isRegex {
                return (try? NSRegularExpression(pattern: rule.pattern)).map { .regex($0, rule.replacement) }
            }
            return .literal(rule.pattern, rule.replacement)
        }
        guard !steps.isEmpty else { return titles }
        return titles.map { title in
            var result = title
            for step in steps {
                switch step {
                case let .regex(regex, template):
                    if case let .replaced(replaced, _) = TimedRegexReplace.replace(regex, in: result, template: template) {
                        result = replaced
                    }
                case let .literal(pattern, replacement):
                    result = result.replacingOccurrences(of: pattern, with: replacement)
                }
            }
            return result
        }
    }

    /// Whether any enabled rule purifies titles for this book -- lets the reader skip running a
    /// whole TOC through `applyToTitles` when nothing would change.
    public static func hasTitleRules(_ rules: [ReplaceRule], bookName: String, sourceUrl: String) -> Bool {
        rules.contains { rule in
            rule.enabled && rule.scopeTitle && !rule.pattern.isEmpty && isInScope(rule, bookName: bookName, sourceUrl: sourceUrl)
        }
    }

    /// The titles the reader shows (Legado's `getDisplayTitle`): every chapter title through the
    /// 作用于标题 rules; `[]` when there are none, meaning "show the stored titles as they are".
    /// Stored titles (bookmarks, reading progress, the TOC's own data) are never changed.
    public static func displayTitles(_ rules: [ReplaceRule], titles: [String], bookName: String, sourceUrl: String) -> [String] {
        guard hasTitleRules(rules, bookName: bookName, sourceUrl: sourceUrl) else { return [] }
        return applyToTitles(rules, titles: titles, bookName: bookName, sourceUrl: sourceUrl)
    }

    private static func appliesTo(_ textKind: TextKind, rule: ReplaceRule) -> Bool {
        switch textKind {
        case .title: return rule.scopeTitle
        case .content: return rule.scopeContent
        }
    }

    /// Confirmed against Legado's real `ReplaceRuleDao` query (`scope LIKE '%'||:name||'%' or scope
    /// LIKE '%'||:origin||'%'`) -- plain substring containment of the *whole* `scope`/`excludeScope`
    /// string, not a split-into-tokens-then-exact-match comparison (see `ReplaceRule.scope`'s own
    /// doc comment for why that's not actually needed for comma-separated scopes to work correctly).
    /// An empty `bookName`/`sourceUrl` never counts as contained in anything, even though `"x".
    /// contains("")` is trivially true in Swift -- otherwise a rule scoped to a specific book/source
    /// would wrongly fire for a caller that doesn't know its own book name (`LocalReaderView` passes
    /// `""` today).
    private static func isInScope(_ rule: ReplaceRule, bookName: String, sourceUrl: String) -> Bool {
        func matches(_ scopeText: String) -> Bool {
            (!bookName.isEmpty && scopeText.contains(bookName)) || (!sourceUrl.isEmpty && scopeText.contains(sourceUrl))
        }
        if let excludeScope = rule.excludeScope, !excludeScope.isEmpty, matches(excludeScope) {
            return false
        }
        guard let scope = rule.scope, !scope.isEmpty else { return true }
        return matches(scope)
    }
}
