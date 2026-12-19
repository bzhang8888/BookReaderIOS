import XCTest
@testable import WebBookOrchestrator

final class ScrollDecelerationTests: XCTestCase {
    func testDistanceDoesNotDependOnFrameRate() {
        func run(fps: Double) -> Double {
            var v = 3000.0, total = 0.0
            for _ in 0..<Int(fps * 3) {
                let step = ScrollDeceleration.advance(velocity: v, dt: 1 / fps)
                total += step.displacement
                v = step.velocity
            }
            return total
        }
        XCTAssertEqual(run(fps: 60), run(fps: 120), accuracy: 0.001)
        XCTAssertEqual(run(fps: 120), run(fps: 37), accuracy: 0.001)
    }

    func testFlingApproachesProjectedDistanceAndSlowsDown() {
        var v = -2000.0, total = 0.0
        var previousSpeed = abs(v)
        for _ in 0..<600 {
            let step = ScrollDeceleration.advance(velocity: v, dt: 1.0 / 120)
            total += step.displacement
            v = step.velocity
            XCTAssertLessThan(abs(v), previousSpeed)
            previousSpeed = abs(v)
        }
        XCTAssertEqual(total, ScrollDeceleration.projectedDistance(velocity: -2000), accuracy: 1)
        // UIScrollView-like feel: a 2000 pt/s flick travels roughly 1000 pt.
        XCTAssertEqual(ScrollDeceleration.projectedDistance(velocity: 2000), 999, accuracy: 2)
    }

    func testZeroOrInvalidInputsDoNothing() {
        XCTAssertEqual(ScrollDeceleration.advance(velocity: 500, dt: 0).displacement, 0)
        XCTAssertEqual(ScrollDeceleration.advance(velocity: 500, dt: 0.1, rate: 1).displacement, 0)
        XCTAssertEqual(ScrollDeceleration.advance(velocity: 0, dt: 0.1).displacement, 0)
    }
}
