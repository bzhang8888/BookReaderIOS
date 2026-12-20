import XCTest
import BookSourceModel
@testable import WebBookOrchestrator

final class ReplaceRuleApplierTests: XCTestCase {
    func testGlobalRuleAppliesRegardlessOfSource() {
        let rule = ReplaceRule(name: "Strip ad", pattern: "广告文字", replacement: "")
        let result = ReplaceRuleApplier.apply([rule], to: "正文广告文字结尾", bookName: "任意书名", sourceUrl: "https://any.example.com")
        XCTAssertEqual(result, "正文结尾")
    }

    func testSourceScopedRuleOnlyAppliesToThatSource() {
        let rule = ReplaceRule(name: "Site-specific", pattern: "junk", replacement: "", scope: "https://a.example.com")
        let matching = ReplaceRuleApplier.apply([rule], to: "text junk here", bookName: "任意书名", sourceUrl: "https://a.example.com")
        let nonMatching = ReplaceRuleApplier.apply([rule], to: "text junk here", bookName: "任意书名", sourceUrl: "https://b.example.com")

        XCTAssertEqual(matching, "text  here")
        XCTAssertEqual(nonMatching, "text junk here", "a rule scoped to a different source must not apply")
    }

    /// Confirmed against Legado's real `ReplaceRuleDao` query: `scope` is matched by plain substring
    /// containment against the book name too, not just the source URL.
    func testScopeAlsoMatchesByBookNameContainment() {
        let rule = ReplaceRule(name: "Book-specific", pattern: "junk", replacement: "", scope: "斗破苍穹")
        let matching = ReplaceRuleApplier.apply([rule], to: "text junk here", bookName: "斗破苍穹", sourceUrl: "https://any.example.com")
        let nonMatching = ReplaceRuleApplier.apply([rule], to: "text junk here", bookName: "完全不同的书", sourceUrl: "https://any.example.com")

        XCTAssertEqual(matching, "text  here")
        XCTAssertEqual(nonMatching, "text junk here")
    }

    /// The whole `scope` string just needs to *contain* the book name/source URL as a substring --
    /// a comma-separated list of several scopes works without any splitting/tokenizing, since the
    /// book name being a substring of the whole joined string is exactly what Legado's own `LIKE
    /// '%name%'` query checks.
    func testCommaSeparatedScopeMatchesAnyListedBookOrSource() {
        let rule = ReplaceRule(name: "Multi-scope", pattern: "junk", replacement: "", scope: "书名A,书名B,https://c.example.com")
        XCTAssertEqual(
            ReplaceRuleApplier.apply([rule], to: "junk", bookName: "书名A", sourceUrl: "https://any.example.com"), ""
        )
        XCTAssertEqual(
            ReplaceRuleApplier.apply([rule], to: "junk", bookName: "书名B", sourceUrl: "https://any.example.com"), ""
        )
        XCTAssertEqual(
            ReplaceRuleApplier.apply([rule], to: "junk", bookName: "不相关书名", sourceUrl: "https://c.example.com"), ""
        )
        XCTAssertEqual(
            ReplaceRuleApplier.apply([rule], to: "junk", bookName: "不相关书名", sourceUrl: "https://d.example.com"), "junk",
            "neither the book name nor the source URL appears anywhere in scope"
        )
    }

    func testExcludeScopeVetoesEvenAnUnscopedRule() {
        let rule = ReplaceRule(name: "Excluded", pattern: "junk", replacement: "", excludeScope: "斗破苍穹")
        let excluded = ReplaceRuleApplier.apply([rule], to: "junk", bookName: "斗破苍穹", sourceUrl: "https://any.example.com")
        let notExcluded = ReplaceRuleApplier.apply([rule], to: "junk", bookName: "其他书", sourceUrl: "https://any.example.com")

        XCTAssertEqual(excluded, "junk", "excludeScope should veto this book even though scope itself is empty (applies everywhere)")
        XCTAssertEqual(notExcluded, "")
    }

    /// An empty `bookName`/`sourceUrl` (e.g. `LocalReaderView`'s `sourceUrl: ""`) must never count
    /// as "contained" in a scope string, even though `"x".contains("")` is trivially true in Swift
    /// -- otherwise a rule scoped to a specific book/source would wrongly fire for a caller that
    /// doesn't know its own book name.
    func testEmptyBookNameOrSourceUrlNeverMatchesANonEmptyScope() {
        let rule = ReplaceRule(name: "Scoped", pattern: "junk", replacement: "", scope: "某本书")
        let result = ReplaceRuleApplier.apply([rule], to: "junk", bookName: "", sourceUrl: "")
        XCTAssertEqual(result, "junk")
    }

    func testDisabledRuleDoesNotApply() {
        let rule = ReplaceRule(name: "Off", pattern: "x", replacement: "y", enabled: false)
        let result = ReplaceRuleApplier.apply([rule], to: "xxx", bookName: "任意书名", sourceUrl: "https://any.example.com")
        XCTAssertEqual(result, "xxx")
    }

    /// `scopeContent` defaults `true` (every existing call site only ever purifies content), but an
    /// explicit `scopeContent: false` must still gate `.content` calls off.
    func testScopeContentFalseSkipsContentPurification() {
        let rule = ReplaceRule(name: "Title only", pattern: "x", replacement: "y", scopeTitle: true, scopeContent: false)
        let result = ReplaceRuleApplier.apply([rule], to: "xxx", bookName: "任意书名", sourceUrl: "https://any.example.com", textKind: .content)
        XCTAssertEqual(result, "xxx")
    }

    func testScopeTitleTrueAppliesToTitleTextKind() {
        let rule = ReplaceRule(name: "Title only", pattern: "x", replacement: "y", scopeTitle: true, scopeContent: false)
        let result = ReplaceRuleApplier.apply([rule], to: "xxx", bookName: "任意书名", sourceUrl: "https://any.example.com", textKind: .title)
        XCTAssertEqual(result, "yyy")
    }

    func testPlainTextModeDoesNotTreatPatternAsRegex() {
        let rule = ReplaceRule(name: "Literal", pattern: "a.b", replacement: "Z", isRegex: false)
        // If this were treated as regex, "." would match any character and also hit "axb".
        let result = ReplaceRuleApplier.apply([rule], to: "a.b axb", bookName: "任意书名", sourceUrl: "https://any.example.com")
        XCTAssertEqual(result, "Z axb")
    }

    func testRegexModeSupportsCaptureGroupsInReplacement() {
        let rule = ReplaceRule(name: "Reorder", pattern: #"(\d+)-(\d+)"#, replacement: "$2-$1")
        let result = ReplaceRuleApplier.apply([rule], to: "chapter 3-5", bookName: "任意书名", sourceUrl: "https://any.example.com")
        XCTAssertEqual(result, "chapter 5-3")
    }

    func testMalformedRegexIsSkippedRatherThanThrowing() {
        let rule = ReplaceRule(name: "Broken", pattern: "(unclosed", replacement: "x")
        let result = ReplaceRuleApplier.apply([rule], to: "unchanged", bookName: "任意书名", sourceUrl: "https://any.example.com")
        XCTAssertEqual(result, "unchanged")
    }

    func testMultipleRulesApplyInOrderEachFeedingTheNext() {
        let rules = [
            ReplaceRule(name: "First", pattern: "a", replacement: "b"),
            ReplaceRule(name: "Second", pattern: "b", replacement: "c")
        ]
        let result = ReplaceRuleApplier.apply(rules, to: "a", bookName: "任意书名", sourceUrl: "https://any.example.com")
        XCTAssertEqual(result, "c")
    }

    /// `order` (not list order) decides the actual apply sequence -- listed here deliberately
    /// out of the order they need to run in, to prove `order` (not array position) wins.
    func testRulesApplyByOrderFieldNotArrayPosition() {
        let rules = [
            ReplaceRule(name: "Second", pattern: "b", replacement: "c", order: 2),
            ReplaceRule(name: "First", pattern: "a", replacement: "b", order: 1)
        ]
        let result = ReplaceRuleApplier.apply(rules, to: "a", bookName: "任意书名", sourceUrl: "https://any.example.com")
        XCTAssertEqual(result, "c", "order:1 (a->b) must run before order:2 (b->c) regardless of array position")
    }

    func testApplyReportingMatchesOnlyListsRulesThatActuallyHit() {
        let hit = ReplaceRule(name: "Strip ad", pattern: "广告", replacement: "")
        let miss = ReplaceRule(name: "No hit", pattern: "不存在的文字", replacement: "")
        let outcome = ReplaceRuleApplier.applyReportingMatches(
            [hit, miss], to: "正文广告结尾", bookName: "任意书名", sourceUrl: "https://any.example.com"
        )
        XCTAssertEqual(outcome.result, "正文结尾")
        XCTAssertEqual(outcome.matchedRules.map(\.name), ["Strip ad"])
    }

    func testApplyReportingMatchesSkipsDisabledAndOutOfScopeRules() {
        let disabled = ReplaceRule(name: "Off", pattern: "x", replacement: "y", enabled: false)
        let wrongScope = ReplaceRule(name: "Other source", pattern: "x", replacement: "y", scope: "https://b.example.com")
        let outcome = ReplaceRuleApplier.applyReportingMatches(
            [disabled, wrongScope], to: "xxx", bookName: "任意书名", sourceUrl: "https://a.example.com"
        )
        XCTAssertEqual(outcome.result, "xxx")
        XCTAssertTrue(outcome.matchedRules.isEmpty)
    }

    func testApplyReportingMatchesEvaluatesEachRuleAgainstPriorRulesOutput() {
        let rules = [
            ReplaceRule(name: "First", pattern: "a", replacement: "b"),
            ReplaceRule(name: "Second", pattern: "b", replacement: "c")
        ]
        let outcome = ReplaceRuleApplier.applyReportingMatches(rules, to: "a", bookName: "任意书名", sourceUrl: "https://any.example.com")
        XCTAssertEqual(outcome.result, "c")
        XCTAssertEqual(outcome.matchedRules.map(\.name), ["First", "Second"], "Second's own pattern 'b' only appears after First already ran")
    }
}

final class ReplaceRuleApplierTitleTests: XCTestCase {
    func testApplyToTitlesUsesOnlyTitleScopedRulesInOrder() {
        let rules = [
            ReplaceRule(name: "去括号", pattern: #"[（(].*?[）)]"#, scopeTitle: true, scopeContent: false, order: 2),
            ReplaceRule(name: "去前缀", pattern: "正文 ", isRegex: false, scopeTitle: true, order: 1),
            ReplaceRule(name: "只管正文", pattern: "第", isRegex: false, scopeTitle: false, scopeContent: true),
            ReplaceRule(name: "停用", pattern: "章", isRegex: false, scopeTitle: true, enabled: false)
        ]
        let titles = ["正文 第一章 开始（求月票）", "第二章 继续"]
        XCTAssertEqual(
            ReplaceRuleApplier.applyToTitles(rules, titles: titles, bookName: "书", sourceUrl: ""),
            ["第一章 开始", "第二章 继续"]
        )
    }

    func testDisplayTitlesOnlyWhenATitleRuleApplies() {
        let contentOnly = ReplaceRule(name: "c", pattern: "广告", replacement: "", isRegex: false, scopeTitle: false, scopeContent: true)
        let titleRule = ReplaceRule(name: "t", pattern: "（求月票）", replacement: "", isRegex: false, scopeTitle: true, scopeContent: false)
        let otherBook = ReplaceRule(name: "o", pattern: "第", replacement: "", isRegex: false, scope: "别的书", scopeTitle: true)
        let titles = ["第一章 开始（求月票）", "第二章 风起"]
        XCTAssertFalse(ReplaceRuleApplier.hasTitleRules([contentOnly, otherBook], bookName: "这本书", sourceUrl: "https://s.com"))
        XCTAssertEqual(ReplaceRuleApplier.displayTitles([contentOnly], titles: titles, bookName: "这本书", sourceUrl: "https://s.com"), [])
        XCTAssertTrue(ReplaceRuleApplier.hasTitleRules([contentOnly, titleRule], bookName: "这本书", sourceUrl: "https://s.com"))
        XCTAssertEqual(
            ReplaceRuleApplier.displayTitles([contentOnly, titleRule, otherBook], titles: titles, bookName: "这本书", sourceUrl: "https://s.com"),
            ["第一章 开始", "第二章 风起"]
        )
        var disabled = titleRule
        disabled.enabled = false
        XCTAssertFalse(ReplaceRuleApplier.hasTitleRules([disabled], bookName: "这本书", sourceUrl: "https://s.com"))
    }

    func testApplyToTitlesMatchesSingleTitleApply() {
        let rules = [ReplaceRule(name: "a", pattern: #"\s+"#, replacement: " ", scope: "书甲", scopeTitle: true)]
        let titles = ["第一章   开始", "第二章\t继续"]
        for bookName in ["书甲", "书乙"] {
            XCTAssertEqual(
                ReplaceRuleApplier.applyToTitles(rules, titles: titles, bookName: bookName, sourceUrl: ""),
                titles.map { ReplaceRuleApplier.apply(rules, to: $0, bookName: bookName, sourceUrl: "", textKind: .title) }
            )
        }
    }

    func testBadRegexIsSkipped() {
        let rules = [ReplaceRule(name: "bad", pattern: "(", scopeTitle: true)]
        XCTAssertEqual(ReplaceRuleApplier.applyToTitles(rules, titles: ["x"], bookName: "", sourceUrl: ""), ["x"])
    }
}

final class TimedRegexReplaceTests: XCTestCase {
    func testMatchesStringByReplacingMatchesForNormalPatterns() throws {
        let cases: [(String, String, String)] = [
            (#"(\d+)"#, "第12章 和 第3节", "[$1]"),
            (#"\s+"#, "a  b\t\tc", " "),
            ("x", "no match here", "y"),
            (#"^"#, "line1\nline2", ">")
        ]
        for (pattern, text, template) in cases {
            let regex = try NSRegularExpression(pattern: pattern)
            let expected = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
            guard case let .replaced(result, _) = TimedRegexReplace.replace(regex, in: text, template: template) else {
                return XCTFail("timed out on \(pattern)")
            }
            XCTAssertEqual(result, expected, pattern)
        }
    }

    func testCatastrophicBacktrackingTimesOutInsteadOfHanging() throws {
        let regex = try NSRegularExpression(pattern: "(a+)+$")
        let text = String(repeating: "a", count: 40) + "b"
        let start = Date()
        XCTAssertEqual(TimedRegexReplace.replace(regex, in: text, template: "", limit: 0.3), .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testTimedOutRuleIsSkippedAndLaterRulesStillRun() {
        let rules = [
            ReplaceRule(name: "炸", pattern: "(a+)+$", order: 1),
            ReplaceRule(name: "正常", pattern: "b", replacement: "B", order: 2)
        ]
        let text = String(repeating: "a", count: 40) + "b"
        let output = ReplaceRuleApplier.applyReportingMatches(rules, to: text, bookName: "", sourceUrl: "")
        XCTAssertEqual(output.result, String(repeating: "a", count: 40) + "B")
        XCTAssertEqual(output.matchedRules.map(\.name), ["正常"])
    }
}

/// The other user-regex call sites get the same runaway-pattern protection as purification rules.
final class UserRegexTimeoutTests: XCTestCase {
    private let evilPattern = "(a+)+$"
    private let evilText = String(repeating: "a", count: 40) + "b"

    func testRunawayHighlightRuleIsSkippedOthersStillApply() {
        let rules = [
            HighlightRule(name: "炸", pattern: evilPattern),
            HighlightRule(name: "正常", pattern: "b")
        ]
        let segments = HighlightRuleApplier.segments(rules, in: evilText)
        XCTAssertEqual(segments.map(\.text).joined(), evilText)
        XCTAssertEqual(segments.last?.text, "b")
        XCTAssertEqual(segments.last?.rule?.name, "正常")
    }

    func testRunawaySearchStopsInsteadOfTimingOutOncePerChapter() {
        let chapters = (0..<50).map { (index: $0, title: "第\($0)章", text: evilText) }
        let start = Date()
        let results = ChapterContentSearch.search(chapters: chapters, keyword: evilPattern, isRegex: true)
        XCTAssertTrue(results.isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)  // one limit, not fifty
    }

    func testRunawaySplitRuleFallsBackToTheNextRule() {
        let text = "第一章 开始\n" + evilText + "\n第二章 继续\n内容"
        let chapters = TxtChapterSplitter.splitTryingRules(text, rules: ["^(a+)+$"], fallbackTitle: "书")
        XCTAssertEqual(chapters.map(\.title), ["第一章 开始", "第二章 继续"])
    }

    func testRunawayTagRuleIsSkipped() {
        let rules = [TagGroupRule(groupName: "炸", pattern: evilPattern), TagGroupRule(groupName: "玄幻", pattern: "b$")]
        XCTAssertEqual(TagGroupRuleApplier.matchGroup(rules, name: evilText, author: nil, intro: nil), "玄幻")
    }
}
