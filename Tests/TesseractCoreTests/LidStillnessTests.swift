import XCTest
@testable import TesseractCore

final class LidStillnessTests: XCTestCase {
    func testBecomesStillAfterDelay() {
        var s = LidStillness()
        for i in 0...21 { _ = s.observe(angle: 50, at: Double(i) * 0.1, delay: 2) }
        XCTAssertTrue(s.isStill)
    }

    func testNotStillBeforeDelay() {
        var s = LidStillness()
        for i in 0...15 { _ = s.observe(angle: 50, at: Double(i) * 0.1, delay: 2) }
        XCTAssertFalse(s.isStill)
    }

    func testSlowMotionAccumulates() {
        var s = LidStillness()
        for i in 0...12 {
            let still = s.observe(angle: 50 + Double(i), at: Double(i) * 0.5, delay: 2)
            XCTAssertFalse(still)
        }
        XCTAssertFalse(s.isStill)
    }

    func testGapResets() {
        var s = LidStillness()
        for i in 0...21 { _ = s.observe(angle: 50, at: Double(i) * 0.1, delay: 2) }
        XCTAssertTrue(s.isStill)
        let t0 = 2.1 + 1.2
        XCTAssertFalse(s.observe(angle: 50, at: t0, delay: 2))
        XCTAssertFalse(s.observe(angle: 50, at: t0 + 1.0, delay: 2))
        XCTAssertFalse(s.observe(angle: 50, at: t0 + 1.9, delay: 2))
        XCTAssertTrue(s.observe(angle: 50, at: t0 + 2.05, delay: 2))
    }

    func testNilAndBackwardsTimeReset() {
        var s = LidStillness()
        for i in 0...21 { _ = s.observe(angle: 50, at: Double(i) * 0.1, delay: 2) }
        XCTAssertFalse(s.observe(angle: nil, at: 2.2, delay: 2))
        XCTAssertFalse(s.isStill)
        for i in 0...21 { _ = s.observe(angle: 50, at: 3 + Double(i) * 0.1, delay: 2) }
        XCTAssertTrue(s.isStill)
        XCTAssertFalse(s.observe(angle: 50, at: 1, delay: 2))
    }

    func testDelayClamped() {
        var s = LidStillness()
        for i in 0...45 { _ = s.observe(angle: 50, at: Double(i) * 0.1, delay: 10) }
        XCTAssertFalse(s.isStill)
        for i in 46...52 { _ = s.observe(angle: 50, at: Double(i) * 0.1, delay: 10) }
        XCTAssertTrue(s.isStill)
    }

    func testLowerDelayClamped() {
        var s = LidStillness()
        for i in 0...9 { _ = s.observe(angle: 50, at: Double(i) * 0.1, delay: 0.2) }
        XCTAssertFalse(s.isStill)
        for i in 10...11 { _ = s.observe(angle: 50, at: Double(i) * 0.1, delay: 0.2) }
        XCTAssertTrue(s.isStill)
    }

    func testOutOfRangeAngleResets() {
        var s = LidStillness()
        for i in 0...21 { _ = s.observe(angle: 50, at: Double(i) * 0.1, delay: 2) }
        XCTAssertTrue(s.isStill)
        XCTAssertFalse(s.observe(angle: 181, at: 2.2, delay: 2))
        XCTAssertFalse(s.observe(angle: 50, at: 2.3, delay: 2))
    }
}
