import XCTest
import BookSourceModel
@testable import WebBookOrchestrator

final class SourceCheckSummaryTests: XCTestCase {
    private func outcome(_ host: String, _ stages: [SourceValidationStageResult]) -> SourceValidationOutcome {
        SourceValidationOutcome(source: BookSource(bookSourceUrl: "https://\(host)", bookSourceName: host), stageResults: stages)
    }

    func testSortsPassedFailedAndVerification() {
        let ok = SourceValidationStageResult(stage: .search, success: true, detail: "")
        let summary = SourceCheckSummary([
            outcome("pass.com", [ok]),
            outcome("broken.com", [SourceValidationStageResult(stage: .search, success: false, detail: "0 个结果")]),
            outcome("guarded.com", [SourceValidationStageResult(stage: .search, success: false, detail: "需要人机验证", verificationURL: "https://guarded.com/s")]),
            outcome("empty.com", []),
        ])
        XCTAssertEqual(summary.passed, ["https://pass.com"])
        XCTAssertEqual(summary.needsVerification, ["https://guarded.com"])
        XCTAssertEqual(summary.failed, ["https://broken.com", "https://empty.com"])
    }

    func testFailureMarker() {
        var source = BookSource(bookSourceUrl: "https://a.com", bookSourceName: "a")
        XCTAssertFalse(SourceCheckSummary.isMarkedFailed(source))
        source.bookSourceComment = SourceCheckSummary.failureCommentPrefix + "搜索 - 0 个结果"
        XCTAssertTrue(SourceCheckSummary.isMarkedFailed(source))
        source.bookSourceComment = "作者写的说明"
        XCTAssertFalse(SourceCheckSummary.isMarkedFailed(source))
    }
}
