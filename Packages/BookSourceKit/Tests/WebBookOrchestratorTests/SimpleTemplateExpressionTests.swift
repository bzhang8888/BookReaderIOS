import XCTest
@testable import WebBookOrchestrator

final class SimpleTemplateExpressionTests: XCTestCase {
    private let bindings = ["key": "斗罗大陆", "page": "3"]

    func testBareBindings() {
        XCTAssertEqual(SimpleTemplateExpression.evaluate("key", bindings: bindings), "斗罗大陆")
        XCTAssertEqual(SimpleTemplateExpression.evaluate(" page ", bindings: bindings), "3")
    }

    func testPageArithmetic() {
        XCTAssertEqual(SimpleTemplateExpression.evaluate("(page-1)*20", bindings: bindings), "40")
        XCTAssertEqual(SimpleTemplateExpression.evaluate("page*10-10", bindings: bindings), "20")
        XCTAssertEqual(SimpleTemplateExpression.evaluate("page+1", bindings: bindings), "4")
        XCTAssertEqual(SimpleTemplateExpression.evaluate("-page + 5", bindings: bindings), "2")
        XCTAssertEqual(SimpleTemplateExpression.evaluate("page*30/3", bindings: bindings), "30")
    }

    func testLeavesEverythingElseToJS() {
        XCTAssertNil(SimpleTemplateExpression.evaluate("java.encodeURI(key)", bindings: bindings))
        XCTAssertNil(SimpleTemplateExpression.evaluate("key+1", bindings: bindings))
        XCTAssertNil(SimpleTemplateExpression.evaluate("page/2", bindings: bindings), "3/2 is fractional in JS")
        XCTAssertNil(SimpleTemplateExpression.evaluate("page/0", bindings: bindings))
        XCTAssertNil(SimpleTemplateExpression.evaluate("(page-1", bindings: bindings))
        XCTAssertNil(SimpleTemplateExpression.evaluate("page page", bindings: bindings))
        XCTAssertNil(SimpleTemplateExpression.evaluate("unknown", bindings: bindings))
        XCTAssertNil(SimpleTemplateExpression.evaluate("", bindings: bindings))
    }

    func testSearchURLBuilderUsesNativePathWithoutJS() throws {
        let built = try SearchURLBuilder.build(
            searchUrl: "/search?q={{key}}&p={{(page-1)*10}}", keyword: "我的", page: 2,
            baseHeaders: [:], resolveAgainst: "https://example.com"
        )
        XCTAssertTrue(built.url.hasPrefix("https://example.com/search?q="))
        XCTAssertTrue(built.url.hasSuffix("&p=10"))
    }
}

final class SearchURLBuilderCharsetTests: XCTestCase {
    func testGBKCharsetEncodesKeywordInURL() throws {
        let built = try SearchURLBuilder.build(
            searchUrl: #"/r/0/1.html?t=1&k={{key}},{"charset": "gb2312"}"#, keyword: "斗罗", page: 1,
            baseHeaders: [:], resolveAgainst: "https://b.faloo.com"
        )
        #if os(Windows) || canImport(Darwin)
        // 斗 = B6B7, 罗 = C2DE in GBK.
        XCTAssertEqual(built.url, "https://b.faloo.com/r/0/1.html?t=1&k=%B6%B7%C2%DE")
        #endif
        XCTAssertEqual(built.method, "GET")
    }

    func testGBKFormBodyIsEncodedAndGetsFormContentType() throws {
        let built = try SearchURLBuilder.build(
            searchUrl: #"/e/search/index.php,{ "charset": "gbk", "method": "post", "body": "keyboard={{key}}&show=title" }"#,
            keyword: "斗罗", page: 1, baseHeaders: ["User-Agent": "x"], resolveAgainst: "https://trxs.cc"
        )
        XCTAssertEqual(built.method, "POST")
        #if os(Windows) || canImport(Darwin)
        XCTAssertEqual(built.body, "keyboard=%B6%B7%C2%DE&show=title")
        #endif
        XCTAssertEqual(built.headers["Content-Type"], "application/x-www-form-urlencoded")
        XCTAssertEqual(built.headers["User-Agent"], "x")
    }

    func testUTF8FormBodyEscapesReservedCharacters() throws {
        let built = try SearchURLBuilder.build(
            searchUrl: #"/s,{"method":"POST","body":"wd={{key}}"}"#, keyword: "A&B 斗", page: 1,
            baseHeaders: [:], resolveAgainst: "https://example.com"
        )
        XCTAssertEqual(built.body, "wd=A%26B%20%E6%96%97")
    }

    func testJSONBodyKeepsRawKeywordAndExistingContentType() throws {
        let json = try SearchURLBuilder.build(
            searchUrl: #"/api,{"method":"POST","body":"{\"q\":\"{{key}}\"}"}"#, keyword: "斗罗", page: 1,
            baseHeaders: [:], resolveAgainst: "https://example.com"
        )
        XCTAssertEqual(json.body, #"{"q":"斗罗"}"#)
        XCTAssertEqual(json.headers["Content-Type"], "application/json; charset=UTF-8")

        let custom = try SearchURLBuilder.build(
            searchUrl: #"/s,{"method":"POST","body":"wd={{key}}","headers":{"content-type":"text/plain"}}"#, keyword: "x", page: 1,
            baseHeaders: [:], resolveAgainst: "https://example.com"
        )
        XCTAssertEqual(custom.headers["content-type"], "text/plain")
        XCTAssertNil(custom.headers["Content-Type"])
    }

    func testUTF8CharsetLeavesURLKeywordRaw() throws {
        let built = try SearchURLBuilder.build(
            searchUrl: #"/search?q={{key}},{"charset":"utf-8"}"#, keyword: "斗罗", page: 1,
            baseHeaders: [:], resolveAgainst: "https://example.com"
        )
        // Not GBK-escaped; URL resolution itself may still UTF-8-escape it.
        XCTAssertEqual(built.url.removingPercentEncoding, "https://example.com/search?q=斗罗")
    }
}
