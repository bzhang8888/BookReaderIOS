import XCTest
import SwiftSoup
@testable import RuleEngine

/// XPath predicate expressions and axes that real sources use (each was a "not yet
/// implemented" failure in the survey).
final class XPathExpressionTests: XCTestCase {
    private let html = """
    <div class='info'><p>作者：张三</p><p>简介：一本书</p><p>其他</p></div>
    <ul id='l'><li><span>1</span><a href='/1'>一</a></li><li><a href='/2'>二</a></li><li><span>3</span><a href='/3'>三</a></li></ul>
    <select><option selected value='a'>A</option><option value='b'>B</option><option value='c'>C</option></select>
    <div class='panel-body content-body content-ext'>正文</div><div class='panel-body'>别的</div>
    <a href='/x'><b>粗</b></a>
    """

    private func strings(_ path: String) throws -> [String] {
        try XPathEvaluator.extractStrings(path, root: Elements([try SwiftSoup.parse(html)]))
    }

    func testContainsText() throws {
        XCTAssertEqual(try strings("//div[@class='info']/p[contains(text(),'作者：')]/text()"), ["作者：张三"])
        XCTAssertEqual(try strings("//p[contains(text(), '简介')]"), ["简介：一本书"])
        XCTAssertEqual(try strings("//p[starts-with(text(),'其')]"), ["其他"])
    }

    func testChildExistenceAndNot() throws {
        XCTAssertEqual(try strings("//ul[@id='l']/li[span]/a/@href"), ["/1", "/3"])
        XCTAssertEqual(try strings("//ul/li[not(span)]/a/text()"), ["二"])
        XCTAssertEqual(try strings("//option[not(@selected)]/@value"), ["b", "c"])
    }

    func testBooleanOperatorsAndComparisons() throws {
        XCTAssertEqual(try strings("//div[contains(@class, 'panel-body') and contains(@class, 'content-body') and contains(@class, 'content-ext')]"), ["正文"])
        XCTAssertEqual(try strings("//option[@value='a' or @value='c']/text()"), ["A", "C"])
        XCTAssertEqual(try strings("//option[@value!='a']/text()"), ["B", "C"])
        XCTAssertEqual(try strings("//ul/li[position()>=2]/a/text()"), ["二", "三"])
        XCTAssertEqual(try strings("//ul/li[position()=last()]/a/text()"), ["三"])
        XCTAssertEqual(try strings("//ul/li[count(span)=0]/a/text()"), ["二"])
    }

    func testAxes() throws {
        XCTAssertEqual(try strings("//b/parent::a/@href"), ["/x"])
        XCTAssertEqual(try strings("//b/../@href"), ["/x"])
        XCTAssertEqual(try strings("//a[@href='/3']/preceding-sibling::span/text()"), ["3"])
        XCTAssertEqual(try strings("//span/ancestor::ul/@id"), ["l"])
    }
}
