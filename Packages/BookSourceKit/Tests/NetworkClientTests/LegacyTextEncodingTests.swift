import XCTest
@testable import NetworkClient

final class LegacyTextEncodingTests: XCTestCase {
    func testCharsetNames() {
        XCTAssertEqual(LegacyTextEncoding.kind(forCharset: " GBK "), .gb18030)
        XCTAssertEqual(LegacyTextEncoding.kind(forCharset: "gb2312"), .gb18030)
        XCTAssertEqual(LegacyTextEncoding.kind(forCharset: "Big5"), .big5)
        XCTAssertNil(LegacyTextEncoding.kind(forCharset: "utf-8"))
        XCTAssertNil(LegacyTextEncoding.kind(forCharset: nil))
    }

    func testUTF8PercentEncoding() {
        XCTAssertEqual(LegacyTextEncoding.percentEncode("a-b_c.d~ 斗", charset: nil), "a-b_c.d~%20%E6%96%97")
    }

    #if os(Windows) || canImport(Darwin)
    func testGBKRoundTrip() throws {
        let data = try XCTUnwrap(LegacyTextEncoding.encode("斗罗大陆", as: .gb18030))
        XCTAssertEqual(Array(data), [0xB6, 0xB7, 0xC2, 0xDE, 0xB4, 0xF3, 0xC2, 0xBD])
        XCTAssertEqual(LegacyTextEncoding.decode(data, as: .gb18030), "斗罗大陆")
        XCTAssertEqual(LegacyTextEncoding.percentEncode("斗罗", charset: "gbk"), "%B6%B7%C2%DE")
    }

    func testBig5RoundTrip() throws {
        let data = try XCTUnwrap(LegacyTextEncoding.encode("鬥羅", as: .big5))
        XCTAssertEqual(LegacyTextEncoding.decode(data, as: .big5), "鬥羅")
    }

    func testInvalidBytesFailStrictDecode() {
        XCTAssertNil(LegacyTextEncoding.decode(Data([0x81]), as: .gb18030))
    }
    #endif
}
