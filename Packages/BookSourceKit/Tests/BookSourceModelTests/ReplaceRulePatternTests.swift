import XCTest
@testable import BookSourceModel

final class ReplaceRulePatternTests: XCTestCase {
    func testExactTrimsOnly() {
        XCTAssertEqual(ReplaceRulePattern.exact("  去读书 www.qudushu.la \n"), "去读书 www.qudushu.la")
    }

    func testFuzzyMatchesWithSpacesInBetween() throws {
        let pattern = ReplaceRulePattern.fuzzy("请记住本站")
        let regex = try NSRegularExpression(pattern: pattern)
        for sample in ["请记住本站", "请 记住 本站", "请\n记\t住本 站"] {
            let range = NSRange(sample.startIndex..., in: sample)
            XCTAssertNotNil(regex.firstMatch(in: sample, range: range), sample)
        }
        let other = "请记得本站"
        XCTAssertNil(regex.firstMatch(in: other, range: NSRange(other.startIndex..., in: other)))
    }

    func testFuzzyEscapesRegexCharacters() throws {
        let pattern = ReplaceRulePattern.fuzzy("(www.a.la)")
        let regex = try NSRegularExpression(pattern: pattern)
        let hit = "（前）(www.a.la)"
        XCTAssertNotNil(regex.firstMatch(in: hit, range: NSRange(hit.startIndex..., in: hit)))
        let miss = "wwwXaXla"
        XCTAssertNil(regex.firstMatch(in: miss, range: NSRange(miss.startIndex..., in: miss)))
    }
}
