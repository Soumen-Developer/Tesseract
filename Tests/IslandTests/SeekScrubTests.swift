import XCTest
import TesseractCore
@testable import Island

/// The seek bar's drag and "keep the released spot until the player reports back" logic.
final class SeekScrubTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private let before = SeekScrub.Reading(elapsed: 10, timestamp: Date(timeIntervalSince1970: 990))

    func testDragShowsTheDraggedSpot() {
        var s = SeekScrub()
        XCTAssertEqual(s.shown(0.2), 0.2)
        s.drag(to: 0.7)
        XCTAssertEqual(s.shown(0.2), 0.7)
        s.drag(to: 1.4)
        XCTAssertEqual(s.shown(0.2), 1, "clamped")
        XCTAssertTrue(s.isActive)
    }

    func testReleasedSpotSurvivesTicksUntilANewReading() {
        var s = SeekScrub()
        s.drag(to: 0.7)
        let f = s.release(at: 0.7, reading: before, now: t0)
        XCTAssertEqual(f, 0.7)
        // The 1 Hz timeline moves the player's fraction on from the old reading; the bar stays put.
        XCTAssertEqual(s.shown(0.21), 0.7)
        s.readingChanged(before)
        XCTAssertEqual(s.shown(0.22), 0.7, "the same reading again changes nothing")
        s.readingChanged(SeekScrub.Reading(elapsed: 140, timestamp: t0))
        XCTAssertEqual(s.shown(0.70), 0.70, "the player reported back: follow it")
        XCTAssertFalse(s.isActive)
    }

    func testReleasedSpotExpiresWhenThePlayerNeverReports() {
        var s = SeekScrub()
        _ = s.release(at: 0.7, reading: before, now: t0)
        s.expire(now: t0.addingTimeInterval(SeekScrub.pendingLimit - 0.5))
        XCTAssertEqual(s.shown(0.2), 0.7)
        s.expire(now: t0.addingTimeInterval(SeekScrub.pendingLimit))
        XCTAssertEqual(s.shown(0.2), 0.2)
    }

    func testResetDropsDragAndPending() {
        var s = SeekScrub()
        s.drag(to: 0.5)
        s.reset()
        XCTAssertEqual(s.shown(0.1), 0.1)
        _ = s.release(at: 0.5, reading: before, now: t0)
        s.reset()   // seeking was hidden meanwhile
        XCTAssertEqual(s.shown(0.1), 0.1)
    }

    func testReadingFromInfo() {
        let info = NowPlayingInfo(title: "T", elapsed: 12, timestamp: t0)
        XCTAssertEqual(SeekScrub.Reading(info), SeekScrub.Reading(elapsed: 12, timestamp: t0))
    }
}
