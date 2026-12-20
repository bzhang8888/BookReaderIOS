import XCTest
@testable import WebBookOrchestrator

final class ReadAloudVoiceCatalogTests: XCTestCase {
    private let voices = [
        ReadAloudVoice(id: "en.samantha", name: "Samantha", language: "en-US", quality: 1),
        ReadAloudVoice(id: "hk.sinji", name: "Sinji", language: "zh-HK", quality: 1),
        ReadAloudVoice(id: "cn.tingting", name: "Tingting", language: "zh-CN", quality: 1),
        ReadAloudVoice(id: "cn.lili", name: "Lili", language: "zh-CN", quality: 3),
        ReadAloudVoice(id: "tw.meijia", name: "Meijia", language: "zh-TW", quality: 2),
        ReadAloudVoice(id: "cn.yu", name: "Yu-shu", language: "zh-CN", quality: 2),
    ]

    func testChineseGroupsComeFirstWithBestVoicesOnTop() {
        let groups = ReadAloudVoiceCatalog.groups(voices, includeOtherLanguages: false)
        XCTAssertEqual(groups.map(\.title), ["普通话（中国大陆）", "国语（台湾）", "粤语（香港）"])
        XCTAssertEqual(groups[0].voices.map(\.id), ["cn.lili", "cn.yu", "cn.tingting"])
    }

    func testOtherLanguagesOnlyWhenAsked() {
        let groups = ReadAloudVoiceCatalog.groups(voices, includeOtherLanguages: true)
        XCTAssertEqual(groups.last?.title, "英语（en-US）")
        XCTAssertEqual(groups.count, 4)
    }

    func testLabels() {
        XCTAssertEqual(ReadAloudVoiceCatalog.languageLabel("zh_CN"), "普通话（中国大陆）")
        XCTAssertEqual(ReadAloudVoiceCatalog.languageLabel("zh-HK"), "粤语（香港）")
        XCTAssertEqual(ReadAloudVoiceCatalog.languageLabel("ja-JP"), "日语（ja-JP）")
        XCTAssertEqual(ReadAloudVoiceCatalog.languageLabel("xx-YY"), "xx-YY")
        XCTAssertEqual(ReadAloudVoiceCatalog.qualityLabel(3), "高级")
        XCTAssertEqual(ReadAloudVoiceCatalog.qualityLabel(2), "增强")
        XCTAssertNil(ReadAloudVoiceCatalog.qualityLabel(1))
    }

    func testResolvingFallsBackWhenTheVoiceIsGone() {
        XCTAssertEqual(ReadAloudVoiceCatalog.resolve(selected: "cn.lili", in: voices)?.name, "Lili")
        XCTAssertNil(ReadAloudVoiceCatalog.resolve(selected: "removed.voice", in: voices))
        XCTAssertNil(ReadAloudVoiceCatalog.resolve(selected: "", in: voices))
    }

    func testPitchIsClamped() {
        XCTAssertEqual(ReadAloudVoiceCatalog.clampedPitch(0.1), 0.5)
        XCTAssertEqual(ReadAloudVoiceCatalog.clampedPitch(1.2), 1.2)
        XCTAssertEqual(ReadAloudVoiceCatalog.clampedPitch(9), 2.0)
    }
}
