import XCTest
import SwiftSoup
import BookSourceModel
@testable import RuleEngine

/// The JS-free parts of the rule pipeline: segment splitting, templates, @put/@get, URL options.
final class RulePipelineTests: XCTestCase {
    func testSegmenterSplitsJSBlocksAndTrailingAtJS() {
        XCTAssertEqual(RuleSegmenter.split("class.title@text"), [.rule("class.title@text")])
        XCTAssertEqual(
            RuleSegmenter.split("class.title@text<js>result.trim()</js>##广告"),
            [.rule("class.title@text"), .js("result.trim()"), .rule("##广告")]
        )
        XCTAssertEqual(RuleSegmenter.split("$.data@js:JSON.stringify(result)"), [.rule("$.data"), .js("JSON.stringify(result)")])
        XCTAssertEqual(RuleSegmenter.split("<JS>a</JS><js>b</js>"), [.js("a"), .js("b")])
        XCTAssertEqual(RuleSegmenter.split("@js:\nvar a = 1;\na"), [.js("\nvar a = 1;\na")])
        XCTAssertTrue(RuleSegmenter.containsJS("x<js>1</js>"))
        XCTAssertFalse(RuleSegmenter.containsJS("{{$.id}}"))
    }

    func testRuleOnlyDoubleBraceTemplate() throws {
        let item = RuleContent.json(.object(["id": .number(7), "name": .string("斗罗")]))
        XCTAssertEqual(try RuleEngine.extractString("https://x.com/book/{{$.id}}.html", from: item), "https://x.com/book/7.html")
        XCTAssertEqual(try RuleEngine.extractString("{{$.name}}-{{$.id}}", from: item), "斗罗-7")
    }

    func testTemplateBindingsWithoutJS() throws {
        let context = RuleEvaluationContext(baseURL: "https://x.com/s", key: "abc", page: 2)
        let item = RuleContent.json(.object([:]))
        XCTAssertEqual(try RuleEngine.extractString("/s?q={{key}}&p={{page}}", from: item, context: context), "/s?q=abc&p=2")
    }

    func testPutAndGet() throws {
        let store = RuleVariableStore()
        let source = BookSource(bookSourceUrl: "https://put.test", bookSourceName: "t")
        let context = RuleEvaluationContext(baseURL: "https://put.test", source: source, variables: store)
        let page = RuleContent.json(.object(["bid": .string("99"), "title": .string("书名")]))
        XCTAssertEqual(try RuleEngine.extractString(#"$.title@put:{bid:"$.bid"}"#, from: page, context: context), "书名")
        XCTAssertEqual(store.get("bid", scope: context.variableScope), "99")
        XCTAssertEqual(try RuleEngine.extractString("https://put.test/toc/{{@get:{bid}}}", from: page, context: context), "https://put.test/toc/99")
        XCTAssertEqual(try RuleEngine.extractString("@get:{bid}", from: page, context: context), "99")
    }

    func testPutMapParsing() {
        let pairs = RuleEngine.parsePutMap(#"{a:"$.x", 'b':"class.y@text"}"#)
        XCTAssertEqual(pairs.map(\.0), ["a", "b"])
        XCTAssertEqual(pairs.map(\.1), ["$.x", "class.y@text"])
        XCTAssertEqual(RuleEngine.parsePutMap(#"{"k":"$.v"}"#).first?.1, "$.v")
    }

    func testURLOptions() {
        let parsed = RuleURLOptions.parse(#"/search,{"method":"post","body":"wd=1","headers":{"Referer":"https://a"},"charset":"gbk"}"#)
        XCTAssertEqual(parsed.url, "/search")
        XCTAssertEqual(parsed.method, "POST")
        XCTAssertEqual(parsed.body, "wd=1")
        XCTAssertEqual(parsed.headers["Referer"], "https://a")
        XCTAssertEqual(parsed.charset, "gbk")

        XCTAssertEqual(RuleURLOptions.parse("https://a.com/x?y=1").url, "https://a.com/x?y=1")
        XCTAssertEqual(RuleURLOptions.parse("https://a.com/x,{bad").url, "https://a.com/x,{bad")
        let jsonBody = RuleURLOptions.parse(#"https://a.com/api,{"method":"POST","body":{"q":"x"},"webView":true}"#)
        XCTAssertEqual(jsonBody.body, #"{"q":"x"}"#)
        XCTAssertTrue(jsonBody.webView)
    }

    func testChineseChapterNumbers() {
        XCTAssertEqual(ChineseNumber.toInt("一百二十三"), 123)
        XCTAssertEqual(ChineseNumber.toInt("十二"), 12)
        XCTAssertEqual(ChineseNumber.toInt("一百零五"), 105)
        XCTAssertEqual(ChineseNumber.toInt("两千零一十"), 2010)
        XCTAssertEqual(ChineseNumber.toInt("一二三"), 123)
        XCTAssertEqual(ChineseNumber.toInt("三万五千"), 35000)
        XCTAssertEqual(ChineseNumber.numberingChapter("第一百二十三章 风起"), "第123章 风起")
        XCTAssertEqual(ChineseNumber.numberingChapter("序章"), "序章")
    }

    func testSyntaxIssueMatchesPlatformJSSupport() {
        XCTAssertNil(RuleEngine.syntaxIssue("class.title@text"))
        XCTAssertNil(RuleEngine.syntaxIssue("https://x/{{$.id}}"))
        XCTAssertNil(RuleEngine.syntaxIssue("/b/{$.id}"))
        XCTAssertNil(RuleEngine.syntaxIssue(#"$.t@put:{a:"$.b"}"#))
        if JSRuntime.isAvailable {
            XCTAssertNil(RuleEngine.syntaxIssue("class.a@text<js>result</js>"))
            XCTAssertNil(RuleEngine.syntaxIssue("{{java.md5Encode(key)}}"))
        } else {
            XCTAssertNotNil(RuleEngine.syntaxIssue("class.a@text<js>result</js>"))
            XCTAssertNotNil(RuleEngine.syntaxIssue("{{java.md5Encode(key)}}"))
        }
    }

    func testJSPiecesThrowWithoutJavaScriptCore() throws {
        guard !JSRuntime.isAvailable else { return }
        XCTAssertThrowsError(try RuleEngine.extractString("@js:1+1", from: .json(.null)))
    }

    func testDollarGroupInRegexSuffixIsNotAnAllInOneTemplate() throws {
        let content = try RuleContent.parse(body: "<p class='n'>12章</p>", baseURL: "https://a.test/")
        XCTAssertEqual(try RuleEngine.extractString(#"class.n@text##(\d+)章##第$1章"#, from: content), "第12章")
        XCTAssertEqual(try RuleEngine.extractString("$2", from: .regexRow(["all", "a", "b"])), "b")
    }

    func testJSONRuleReadsJSONTheSniffMissed() throws {
        let content = try RuleContent.parse(body: #"callback({"data":{"name":"书"}})"#, baseURL: "https://a.test/")
        XCTAssertEqual(try RuleEngine.extractString("$.data.name", from: content), "书")
        let items = try RuleEngine.extractItems("$.data", from: content)
        XCTAssertEqual(items.count, 1)
    }

    func testJSPieceThatIsOnlyARegexSuffix() throws {
        let content = try RuleContent.parse(body: "<p class='k'>玄幻、仙侠</p>", baseURL: "https://a.test/")
        XCTAssertEqual(try RuleEngine.extractString("class.k@text<js>##、##,</js>", from: content), "玄幻,仙侠")
    }

    func testXPathPredicateWithSpaces() throws {
        let content = try RuleContent.parse(body: "<ul><li>1</li><li>2</li><li>3</li></ul>", baseURL: "https://a.test/")
        XCTAssertEqual(try RuleEngine.extractStringList("//li[position() > 1]/text()", from: content), ["2", "3"])
    }
}
