import XCTest
@testable import TesseractCore

final class IslandTimerTests: XCTestCase {
    private let t = Date(timeIntervalSince1970: 1_000)

    func testTimerStartRemainingLabel() {
        var timer = IslandTimer()
        XCTAssertNil(timer.remaining(at: t))
        XCTAssertEqual(timer.minutesLabel(at: t), "0m")
        timer.start(duration: 300, now: t)
        XCTAssertEqual(timer.minutesLabel(at: t.addingTimeInterval(1)), "5m")
        XCTAssertEqual(timer.minutesLabel(at: t.addingTimeInterval(241)), "1m")
        XCTAssertEqual(timer.progress(at: t), 1, accuracy: 1e-9)
        XCTAssertEqual(timer.progress(at: t.addingTimeInterval(150)), 0.5, accuracy: 1e-9)
        XCTAssertEqual(timer.progress(at: t.addingTimeInterval(400)), 0)
        XCTAssertFalse(timer.isFinished(at: t.addingTimeInterval(299)))
        XCTAssertTrue(timer.isFinished(at: t.addingTimeInterval(300)))
    }

    func testTimerFinishedDuringSleep() {
        var timer = IslandTimer()
        timer.start(duration: 60, now: t)
        XCTAssertTrue(timer.isFinished(at: t.addingTimeInterval(3600)))
        XCTAssertEqual(timer.minutesLabel(at: t.addingTimeInterval(3600)), "0m")
    }

    func testTimerCancel() {
        var timer = IslandTimer()
        timer.start(duration: 60, now: t)
        timer.cancel()
        XCTAssertNil(timer.endDate)
        XCTAssertNil(timer.remaining(at: t))
        XCTAssertFalse(timer.isFinished(at: t.addingTimeInterval(100)))
        XCTAssertEqual(timer.progress(at: t), 0)
    }

    func testStartReplacesRunningTimer() {
        var timer = IslandTimer()
        timer.start(duration: 60, now: t)
        timer.start(duration: 600, now: t.addingTimeInterval(30))
        XCTAssertEqual(timer.endDate, t.addingTimeInterval(630))
        XCTAssertEqual(timer.progress(at: t.addingTimeInterval(30)), 1, accuracy: 1e-9)
    }
}
