import XCTest
@testable import RuleEngine

/// Rule syntaxes found in real collections that the engine used to get wrong (each one made a
/// source's toc come back empty): open-ended index ranges, repeated ids, and JSONPath filters,
/// slices and unions.
final class LegadoSyntaxCoverageTests: XCTestCase {
    private let html = "<div id='list'><dl>" + (1...12).map { "<dd><a href='/c\($0)'>c\($0)</a></dd>" }.joined()
        + "</dl></div><div id='dl'>x</div><div id='dl'><a href='/t'>t</a></div>"
    private let json = #"{"data":{"data":[{"id":1,"volume":true,"name":"v"},{"id":2,"volume":false,"name":"c"},{"id":3,"volume":false,"name":"d"}]}}"#

    private func strings(_ rule: String, _ body: String) throws -> [String] {
        try RuleEngine.extractStringList(rule, from: RuleContent.parse(body: body, baseURL: "https://x.com/"))
    }

    func testOpenEndedBracketRange() throws {
        XCTAssertEqual(try strings("dd[9:]@a@text", html), ["c10", "c11", "c12"])
        XCTAssertEqual(try strings("dd[:1]@a@text", html), ["c1", "c2"])
        XCTAssertEqual(try strings("div#list > dl > dd[10:]@a@href", html), ["/c11", "/c12"])
        let items = try RuleEngine.extractItems("div#list > dl > dd[9:]", from: RuleContent.parse(body: html, baseURL: "https://x.com/"))
        XCTAssertEqual(items.count, 3)
    }

    func testIdSelectorIndexesIntoRepeatedIds() throws {
        XCTAssertEqual(try strings("id.dl.1@tag.a@href", html), ["/t"])
        XCTAssertEqual(try strings("id.dl@text", html), ["x", "t"])
    }

    func testJSONPathFilters() throws {
        XCTAssertEqual(try strings("$.data.data[?(@.volume==false)].name", json), ["c", "d"])
        XCTAssertEqual(try strings("data.data[?(@.volume == true)].name", json), ["v"])
        XCTAssertEqual(try strings("$.data.data[?(@.id > 1 && @.name != 'd')].name", json), ["c"])
        XCTAssertEqual(try strings("$.data.data[?(@.id < 2 || @.id >= 3)].id", json), ["1", "3"])
        XCTAssertEqual(try strings("$.data.data[?(@.name =~ /^[cd]$/)].id", json), ["2", "3"])
        XCTAssertEqual(try strings("$.data.data[?(!@.volume)].id", json), ["2", "3"])
        let items = try RuleEngine.extractItems("data.data[?(@.volume==false)]", from: RuleContent.parse(body: json, baseURL: "https://x.com/"))
        XCTAssertEqual(items.count, 2)
    }

    func testJSONPathSlicesAndUnions() throws {
        XCTAssertEqual(try strings("$.data.data[1:].id", json), ["2", "3"])
        XCTAssertEqual(try strings("$.data.data[:-1].id", json), ["1", "2"])
        XCTAssertEqual(try strings("$.data.data[-1:].id", json), ["3"])
        XCTAssertEqual(try strings("$.data.data[::2].id", json), ["1", "3"])
        XCTAssertEqual(try strings("$.data.data[0,2].id", json), ["1", "3"])
        XCTAssertEqual(try strings("$.data.data[0]['id','name']", json), ["1", "v"])
    }

    /// `$.data.bookList` (no `[*]`) lists the array's elements, even when there is only one.
    func testJSONListRuleWithoutWildcardListsTheArrayElements() throws {
        let one = #"{"data":{"bookList":[{"sourceId":"hy_1","tags":["a","b"]}]}}"#
        let items = try RuleEngine.extractItems("$.data.bookList", from: RuleContent.parse(body: one, baseURL: "https://x.com/"))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(try RuleEngine.extractString("sourceId", from: items[0]), "hy_1")
        XCTAssertEqual(try RuleEngine.extractStringList("$.tags", from: items[0]), ["a", "b"])
        let two = #"{"list":[{"n":1},{"n":2}]}"#
        XCTAssertEqual(try RuleEngine.extractItems("$.list", from: RuleContent.parse(body: two, baseURL: "https://x.com/")).count, 2)
        XCTAssertEqual(try RuleEngine.extractItems("list", from: RuleContent.parse(body: two, baseURL: "https://x.com/")).count, 2)
    }

    /// URL options as Legado's lenient GSON reads them.
    func testLenientURLOptions() {
        XCTAssertEqual(RuleURLOptions.parse("72332417.html,{webView:\u{201C}true\u{201D}}").url, "72332417.html")
        XCTAssertTrue(RuleURLOptions.parse("72332417.html,{webView:\u{201C}true\u{201D}}").webView)
        let post = RuleURLOptions.parse("/s.php,{'method':'POST','body':'k=it\\'s&t=1'}")
        XCTAssertEqual(post.url, "/s.php")
        XCTAssertEqual(post.method, "POST")
        XCTAssertEqual(post.body, "k=it's&t=1")
        XCTAssertEqual(RuleURLOptions.parse("https://h5.17k.com/chapter/1.html?hmsr=smss,{'webView': true}").url, "https://h5.17k.com/chapter/1.html?hmsr=smss")
        XCTAssertEqual(RuleURLOptions.parse(#"/a,{method:"POST",headers:{"X-A":"1"}}"#).headers["X-A"], "1")
        XCTAssertEqual(RuleURLOptions.parse("/a?x={b}").url, "/a?x={b}")
    }
}
