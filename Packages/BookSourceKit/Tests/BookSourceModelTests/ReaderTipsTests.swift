import XCTest
@testable import BookSourceModel

final class ReaderTipsTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func context(page: Int? = 3, pages: Int? = 10, battery: Double? = 0.654) -> ReaderTipContext {
        // 2026-12-20 20:51 Beijing time.
        ReaderTipContext(
            chapterTitle: "第88章 在自己坟头上蹦迪", bookTitle: "西游之从加入诸天聊天群开始",
            page: page, pageCount: pages, chapterNumber: 88, chapterCount: 467, progressText: "18.8%",
            now: Date(timeIntervalSince1970: 1_797_771_060), batteryLevel: battery
        )
    }

    func testSlotTexts() {
        let c = context()
        XCTAssertEqual(ReaderTipText.text(.chapterTitle, c, calendar: calendar), "第88章 在自己坟头上蹦迪")
        XCTAssertEqual(ReaderTipText.text(.bookTitle, c, calendar: calendar), "西游之从加入诸天聊天群开始")
        XCTAssertEqual(ReaderTipText.text(.time, c, calendar: calendar), "20:51")
        XCTAssertEqual(ReaderTipText.text(.battery, c, calendar: calendar), "65")
        XCTAssertEqual(ReaderTipText.text(.timeAndBattery, c, calendar: calendar), "20:51 65")
        XCTAssertEqual(ReaderTipText.text(.pageInChapter, c, calendar: calendar), "3/10")
        XCTAssertEqual(ReaderTipText.text(.pageAndProgress, c, calendar: calendar), "3/10 18.8%")
        XCTAssertEqual(ReaderTipText.text(.chapterProgress, c, calendar: calendar), "第 88/467 章")
        XCTAssertEqual(ReaderTipText.text(.fullProgress, c, calendar: calendar), "第 88/467 章 · 第 3/10 页 · 18.8%")
        XCTAssertEqual(ReaderTipText.text(.none, c, calendar: calendar), "")
    }

    func testUnknownPagesAndBattery() {
        let c = context(page: nil, pages: nil, battery: nil)
        XCTAssertEqual(ReaderTipText.text(.pageInChapter, c, calendar: calendar), "")
        XCTAssertEqual(ReaderTipText.text(.pageAndProgress, c, calendar: calendar), "18.8%")
        XCTAssertEqual(ReaderTipText.text(.timeAndBattery, c, calendar: calendar), "20:51")
        XCTAssertEqual(ReaderTipText.text(.fullProgress, c, calendar: calendar), "第 88/467 章 · 18.8%")
        XCTAssertEqual(ReaderTipText.battery(-1), "")
    }

    func testBatterySymbols() {
        XCTAssertEqual(ReaderTipText.batterySymbol(0.05), "battery.0")
        XCTAssertEqual(ReaderTipText.batterySymbol(0.3), "battery.25")
        XCTAssertEqual(ReaderTipText.batterySymbol(0.55), "battery.50")
        XCTAssertEqual(ReaderTipText.batterySymbol(0.8), "battery.75")
        XCTAssertEqual(ReaderTipText.batterySymbol(1), "battery.100")
        XCTAssertEqual(ReaderTipText.batterySymbol(nil), "battery.100")
    }

    func testLayoutDefaultsAndStorage() {
        let standard = ReaderTipLayout.standard
        XCTAssertEqual(standard.headerLeft, .chapterTitle)
        XCTAssertEqual(standard.headerRight, .bookTitle)
        XCTAssertEqual(standard.footerLeft, .pageAndProgress)
        XCTAssertEqual(standard.footerRight, .timeAndBattery)
        var custom = standard
        custom.showHeader = false
        custom.footerCenter = .chapterProgress
        XCTAssertEqual(ReaderTipLayout.decode(custom.encoded()), custom)
        XCTAssertEqual(ReaderTipLayout.decode(""), .standard)
        XCTAssertTrue(ReaderTipSlot.timeAndBattery.showsBattery)
        XCTAssertFalse(ReaderTipSlot.time.showsBattery)
    }

    func testTextWeightAndLetterSpacing() {
        XCTAssertEqual(ReaderTextWeight(stored: "bold"), .bold)
        XCTAssertEqual(ReaderTextWeight(stored: nil), .regular)
        XCTAssertEqual(ReaderTextWeight(stored: "heavy"), .regular)
        XCTAssertEqual(ReaderTextWeight.medium.displayName, "中粗")
        XCTAssertEqual(ReaderLetterSpacing.clamped(-2), 0)
        XCTAssertEqual(ReaderLetterSpacing.clamped(2.5), 2.5)
        XCTAssertEqual(ReaderLetterSpacing.clamped(99), 6)
    }
}
