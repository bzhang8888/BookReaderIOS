#if canImport(JavaScriptCore)
import XCTest
import SwiftSoup
import BookSourceModel
@testable import RuleEngine

/// Real JavaScriptCore runs of the shapes book sources actually use. Apple platforms only (CI's
/// macOS runner); the Windows build compiles these out.
final class JSEvaluatorTests: XCTestCase {
    private func html(_ markup: String, base: String = "https://site.test/") throws -> RuleContent {
        try RuleContent.parse(body: markup, baseURL: base)
    }

    private func context(rawBody: String? = nil, store: RuleVariableStore = RuleVariableStore()) -> RuleEvaluationContext {
        RuleEvaluationContext(
            baseURL: "https://site.test/page",
            source: BookSource(bookSourceUrl: "https://site.test", bookSourceName: "测试源"),
            book: ["name": "斗罗大陆", "bookUrl": "https://site.test/b/1"],
            key: "斗罗", page: 2, rawBody: rawBody, variables: store
        )
    }

    func testJSAfterRuleTransformsResult() throws {
        let content = try html("<div class='t'>  Title  </div>")
        XCTAssertEqual(try RuleEngine.extractString("class.t@text<js>result.trim().toUpperCase()</js>", from: content, context: context()), "TITLE")
    }

    func testTrailingRegexAfterJS() throws {
        let content = try html("<p id='c'>正文广告</p>")
        XCTAssertEqual(try RuleEngine.extractString("id.c@text<js>result + '!'</js>##广告", from: content, context: context()), "正文!")
    }

    func testPageLevelJSGetsRawTextAndCanParseJSON() throws {
        let raw = #"{"data":{"list":[{"n":"a"},{"n":"b"}]}}"#
        let content = try RuleContent.parse(body: raw, baseURL: "https://site.test/")
        let ctx = context(rawBody: raw)
        XCTAssertEqual(
            try RuleEngine.extractString("@js:JSON.parse(result).data.list.map(x => x.n).join(',')", from: content, context: ctx),
            "a,b"
        )
    }

    func testListRuleFromJSArray() throws {
        let raw = #"{"data":[{"name":"一"},{"name":"二"}]}"#
        let content = try RuleContent.parse(body: raw, baseURL: "https://site.test/")
        let ctx = context(rawBody: raw)
        let items = try RuleEngine.extractItems("@js:JSON.parse(result).data", from: content, context: ctx)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(try RuleEngine.extractString("$.name", from: items[1], context: ctx), "二")
    }

    func testListRuleJSThenRule() throws {
        let content = try html("<ul><li>1</li><li>2</li></ul>")
        let items = try RuleEngine.extractItems("<js>'<ul><li>x</li><li>y</li><li>z</li></ul>'</js>tag.li", from: content, context: context())
        XCTAssertEqual(items.count, 3)
    }

    func testJSONItemIsAnObject() throws {
        let item = RuleContent.json(.object(["id": .number(5), "title": .string("t")]))
        XCTAssertEqual(try RuleEngine.extractString("@js:result.title + result.id", from: item, context: context()), "t5")
    }

    func testJavaGetStringAndTemplates() throws {
        let item = RuleContent.json(.object(["id": .number(5)]))
        XCTAssertEqual(try RuleEngine.extractString("@js:'https://site.test/b/' + java.getString('$.id')", from: item, context: context()), "https://site.test/b/5")
        XCTAssertEqual(try RuleEngine.extractString("/b/{{java.getString('$.id') * 2}}.html", from: item, context: context()), "/b/10.html")
        XCTAssertEqual(try RuleEngine.extractString("{{key}}-{{page}}-{{baseUrl}}", from: item, context: context()), "斗罗-2-https://site.test/page")
    }

    func testPutGetSharedBetweenRulesAndJS() throws {
        let store = RuleVariableStore()
        let ctx = context(store: store)
        let item = RuleContent.json(.object(["id": .string("77")]))
        _ = try RuleEngine.extractString("@js:java.put('bid', java.getString('$.id'))", from: item, context: ctx)
        XCTAssertEqual(try RuleEngine.extractString("/toc/{{@get:{bid}}}", from: item, context: ctx), "/toc/77")
        XCTAssertEqual(try RuleEngine.extractString("@js:java.get('bid')", from: item, context: ctx), "77")
    }

    func testEncodingHelpers() throws {
        let item = RuleContent.json(.null)
        let ctx = context()
        XCTAssertEqual(try RuleEngine.extractString("@js:java.md5Encode('abc')", from: item, context: ctx), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(try RuleEngine.extractString("@js:java.md5Encode16('abc')", from: item, context: ctx), "3cd24fb0d6963f7d")
        XCTAssertEqual(try RuleEngine.extractString("@js:java.base64Encode('拾光')", from: item, context: ctx), "5ou+5YWJ")
        XCTAssertEqual(try RuleEngine.extractString("@js:java.base64Decode('5ou+5YWJ')", from: item, context: ctx), "拾光")
        XCTAssertEqual(try RuleEngine.extractString("@js:java.hexDecodeToString(java.hexEncodeToString('ab'))", from: item, context: ctx), "ab")
        XCTAssertEqual(try RuleEngine.extractString("@js:java.encodeURI('a b&斗')", from: item, context: ctx), "a+b%26%E6%96%97")
        XCTAssertEqual(try RuleEngine.extractString("@js:java.encodeURI('斗', 'gbk')", from: item, context: ctx), "%B6%B7")
        XCTAssertEqual(try RuleEngine.extractString("@js:java.toNumChapter('第十二章')", from: item, context: ctx), "第12章")
        XCTAssertEqual(
            try RuleEngine.extractString("@js:java.HMacHex('data', 'HmacSHA256', 'key')", from: item, context: ctx),
            "5031fe3d989c6d1537a013fa6e739da23463fdaec3b70137d828e36ace221bd0"
        )
        XCTAssertEqual(
            try RuleEngine.extractString("@js:java.timeFormatUTC(0, 'yyyy-MM-dd HH:mm', 8)", from: item, context: ctx),
            "1970-01-01 08:00"
        )
    }

    func testSymmetricCryptoRoundTrip() throws {
        let item = RuleContent.json(.null)
        let ctx = context()
        let script = """
        @js:
        var c = java.createSymmetricCrypto('AES/CBC/PKCS5Padding', '1234567890abcdef', 'abcdef1234567890');
        var enc = c.encryptBase64('第一章 内容');
        java.aesBase64DecodeToString(enc, '1234567890abcdef', 'AES/CBC/PKCS5Padding', 'abcdef1234567890') + '|' + c.decryptStr(enc)
        """
        XCTAssertEqual(try RuleEngine.extractString(script, from: item, context: ctx), "第一章 内容|第一章 内容")
    }

    func testBookSourceAndCacheObjects() throws {
        let item = RuleContent.json(.null)
        let ctx = context()
        XCTAssertEqual(try RuleEngine.extractString("@js:book.name + '|' + source.getKey() + '|' + source.bookSourceName", from: item, context: ctx),
                       "斗罗大陆|https://site.test|测试源")
        _ = try RuleEngine.extractString("@js:source.setVariable('v1'); cache.put('k', 'cv'); book.putVariable('bk', 'bv'); ''", from: item, context: ctx)
        XCTAssertEqual(try RuleEngine.extractString("@js:source.getVariable() + cache.get('k') + book.getVariable('bk')", from: item, context: ctx), "v1cvbv")
    }

    func testAjaxUsesInjectedFetch() throws {
        let ctx = context()
        var seen: [RuleHTTPRequest] = []
        ctx.fetchSync = { request in
            seen.append(request)
            return RuleHTTPResponse(url: request.url, statusCode: 200, body: "BODY:" + (request.body ?? ""), headers: ["X-A": "1"])
        }
        let item = RuleContent.json(.null)
        XCTAssertEqual(try RuleEngine.extractString("@js:java.ajax('/api?x=1')", from: item, context: ctx), "BODY:")
        XCTAssertEqual(seen.last?.url, "https://site.test/api?x=1")
        XCTAssertNotNil(seen.last?.headers["User-Agent"], "source headers are merged in")

        XCTAssertEqual(try RuleEngine.extractString(#"@js:java.ajax('https://site.test/p,{"method":"POST","body":"a=1"}')"#, from: item, context: ctx), "BODY:a=1")
        XCTAssertEqual(seen.last?.method, "POST")

        XCTAssertEqual(try RuleEngine.extractString("@js:var r = java.connect('https://site.test/c'); r.body() + r.code() + r.header('x-a')", from: item, context: ctx), "BODY:2001")
        XCTAssertEqual(try RuleEngine.extractString("@js:java.post('https://site.test/p', 'q=2', {}).body()", from: item, context: ctx), "BODY:q=2")
    }

    func testElementsWrapper() throws {
        let content = try html("<div class='b'><a href='/1'>一</a></div><div class='b'><a href='/2'>二</a></div>")
        let ctx = context()
        ctx.rawBody = nil
        XCTAssertEqual(
            try RuleEngine.extractString("@js:java.getElements('class.b').map(e => e.select('a')[0].text()).join(',')", from: content, context: ctx),
            "一,二"
        )
    }

    func testJSErrorsThrow() {
        XCTAssertThrowsError(try RuleEngine.extractString("@js:undefinedFunction()", from: .json(.null), context: context()))
    }

    func testJsLibFunctionsAvailable() throws {
        let source = BookSource(bookSourceUrl: "https://lib.test", bookSourceName: "lib", jsLib: "function twice(x) { return x + x; }")
        let ctx = RuleEvaluationContext(baseURL: "https://lib.test", source: source)
        XCTAssertEqual(try RuleEngine.extractString("@js:twice('ab')", from: .json(.null), context: ctx), "abab")
    }

    func testTemplatesInsideJSCodeAreFilledFirst() throws {
        let item = RuleContent.json(.object(["id": .number(42)]))
        XCTAssertEqual(try RuleEngine.extractString("@js:var p = {'id':{{$.id}}}; p.id + 1", from: item, context: context()), "43")
        XCTAssertEqual(try RuleEngine.extractString("@js:'{{key}}:' + page", from: item, context: context()), "斗罗:2")
    }

    func testRhinoCompatibilityShims() throws {
        let content = try html("<ul><li>a</li><li>b</li></ul>")
        let ctx = context()
        XCTAssertEqual(try RuleEngine.extractStringList("tag.li@text<js>result.toArray().size()</js>", from: content, context: ctx), ["2"])
        XCTAssertEqual(try RuleEngine.extractString("@js:'a1b22'.replaceAll('\\\\d+', '#')", from: content, context: ctx), "a#b#")
        XCTAssertEqual(try RuleEngine.extractString("@js:'abc'.equals('abc') && 'abc'.contains('b')", from: content, context: ctx), "true")
        XCTAssertEqual(
            try RuleEngine.extractString("@js:org.jsoup.Jsoup.parse('<div><a href=\"/x\">链</a></div>').select('a').text()", from: content, context: ctx),
            "链"
        )
        XCTAssertEqual(try RuleEngine.extractString("@js:Packages.java.net.URLEncoder.encode('a b', 'UTF-8')", from: content, context: ctx), "a+b")
        XCTAssertEqual(try RuleEngine.extractString("@js:java.net.URLDecoder.decode('a+b%E6%96%97')", from: content, context: ctx), "a b斗")
    }

    func testSingleValueJoinsMultipleResultsForJS() throws {
        let content = try html("<p>x</p><p>y</p>")
        XCTAssertEqual(try RuleEngine.extractString("tag.p@text<js>result.replace('\\n', '|')</js>", from: content, context: context()), "x|y")
    }

    func testResponseHeaderList() throws {
        let ctx = context()
        ctx.fetchSync = { RuleHTTPResponse(url: $0.url, statusCode: 302, body: "", headers: ["Location": "https://b.test/"]) }
        XCTAssertEqual(try RuleEngine.extractString("@js:java.get('https://site.test', {}).headers('Location')[0]", from: .json(.null), context: ctx), "https://b.test/")
    }

    func testArgsCipherVariants() throws {
        let script = """
        @js:
        var enc = java.tripleDESEncodeBase64Str('数据', '123456789012345678901234', 'ECB', 'PKCS5Padding', '');
        java.tripleDESDecodeStr(enc, '123456789012345678901234', 'ECB', 'PKCS5Padding', '')
        """
        XCTAssertEqual(try RuleEngine.extractString(script, from: .json(.null), context: context()), "数据")
    }

    /// The shuffled-catalog template several sites share: the list rule's `class...@li` hands the
    /// *elements* to JS (`result.toArray()`, `a.attr(num)`), the joined HTML goes on to `tag.a`,
    /// and per item `src` is that item's HTML (the real name/url sit in data attributes).
    func testListRulePassesElementsToJSAndSrcIsTheItem() throws {
        let page = """
        <ol class="BCsectionTwo-top">
          <li class="BCsectionTwo-top-chapter" data-id="0" data-coeb8b84="1"><a href="/book/5/" class="g" data-co4a3ecd="第二章" data-co4cb913="L2Jvb2svNS8yLmh0bWw=">章节 01</a></li>
          <li class="BCsectionTwo-top-chapter" data-id="1" data-coeb8b84="0"><a href="/book/5/" class="g" data-co4a3ecd="第一章" data-co4cb913="L2Jvb2svNS8xLmh0bWw=">章节 02</a></li>
        </ol>
        """
        let listRule = """
        class.BCsectionTwo-top-chapter@li
        <js>
        list = result.toArray();
        s = /originalOrder = .*?;/.test(src)?eval(src.match(/originalOrder = (.*?);/)[1]):result;
        l = [];
        if(/<li.*?"\\d+" .*?-[^"]+="\\d+">/.test(result)){
        \tnum = String(result).match(/<li.*?"\\d+" (.*?-[^"]+)="\\d+">/)[1];
        \tl = list.sort((a,b)=>a.attr(num)-b.attr(num));
        \t}else{
        for(i in list){ l[s[i]] = list[i]};
        }
        l.join("")
        </js>
        tag.a
        """
        let nameRule = """
        <js>
        try{
        result = String(result);
        !/\\.html/.test(result)?result.match(/class="g".*?="L2[a-zA-Z\\d\\+=\\/]+?".*?="(.*?)"/)[1]:java.getString("@@data-real||text");
        }catch(e){
        \tresult = result.match(/class="g".*?="(.*?)".*?="L2[A-Za-z\\d\\+=\\/]+?"/)[1]
        \t}
        </js>
        """
        let urlRule = """
        @href
        <js>
        try{
        let re = /class="g".*?="(L2[A-Za-z\\d\\+=\\/]+)/;
        result = /\\.html/.test(result)?result:java.base64Decode(String(src).match(re)[1])
        }catch(e){}
        </js>
        """
        let content = try html(page)
        let ctx = context(rawBody: page)
        let items = try RuleEngine.extractItems(listRule, from: content, context: ctx)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(try items.map { try RuleEngine.extractString(nameRule, from: $0, context: ctx) }, ["第一章", "第二章"])
        XCTAssertEqual(try items.map { try RuleEngine.extractString(urlRule, from: $0, context: ctx) }, ["/book/5/1.html", "/book/5/2.html"])
    }

    func testElementHelpers() throws {
        let markup = "<div id='c'><p>a</p><script>var x=1;</script><p class='ad'>广告</p><span>s</span></div>"
        let content = try html(markup)
        let ctx = context(rawBody: markup)
        let firsts = try RuleEngine.extractItems("id.c<js>result.map(function (d) { return d.selectFirst('p'); })</js>", from: content, context: ctx)
        XCTAssertEqual(try RuleEngine.extractString("text", from: firsts[0], context: ctx), "a")
        let cleaned = try RuleEngine.extractItems("id.c<js>var d = result[0]; d.select('.ad').remove(); [d]</js>", from: content, context: ctx)
        XCTAssertEqual(try RuleEngine.extractString("text", from: cleaned[0], context: ctx), "a s")
        XCTAssertEqual(try RuleEngine.extractString("@js:org.jsoup.Jsoup.parse(src).select('script').first().data()", from: content, context: ctx), "var x=1;")
    }

    /// Legado splits `##` off JS pieces too: the code runs, then the regex purifies its result.
    func testJSPieceKeepsTrailingRegexSuffix() throws {
        let content = try html("<div><meta property='og:chapter_name' content='1、第一章 开始'></div>")
        let rule = "{{@@[property$=chapter_name]@content}}\n@js:result\n.replace(/^(\\d+)、/,'')\n##(章)\\s(\\S+)##$1·$2"
        XCTAssertEqual(try RuleEngine.extractString(rule, from: content, context: context()), "第一章·开始")
    }

    func testTopLevelLetCanRunTwice() throws {
        let content = try html("<p>x</p>")
        let ctx = context()
        XCTAssertEqual(try RuleEngine.extractString("@js:let path = 'a'; path + 1", from: content, context: ctx), "a1")
        XCTAssertEqual(try RuleEngine.extractString("@js:let path = 'b'; path + 2", from: content, context: ctx), "b2")
    }

    func testJavaUtilShims() throws {
        let content = try html("<p>x</p>")
        let ctx = context()
        XCTAssertEqual(try RuleEngine.extractString("@js:var l = new Packages.java.util.ArrayList(); l.add('a'); l.add('b'); l.size() + ':' + l.get(1)", from: content, context: ctx), "2:b")
        XCTAssertEqual(try RuleEngine.extractString("@js:var m = new java.util.HashMap(); m.put('k', 'v'); m.get('k') + m.containsKey('z') + m.size()", from: content, context: ctx), "vfalse1")
        XCTAssertEqual(try RuleEngine.extractString("@js:var sb = new java.lang.StringBuilder('a'); sb.append('b').append(1).toString()", from: content, context: ctx), "ab1")
        XCTAssertEqual(try RuleEngine.extractString("@js:String(java.util.UUID.randomUUID().toString()).length", from: content, context: ctx), "36")
    }
}
#endif
