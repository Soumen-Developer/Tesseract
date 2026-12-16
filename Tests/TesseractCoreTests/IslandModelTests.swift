import XCTest
@testable import TesseractCore

final class IslandModelTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private let a1 = IslandAlert.wifiConnected
    private let a2 = IslandAlert.wifiDisconnected
    private func batt(_ p: Int) -> IslandAlert { .lowBattery(percent: p) }

    private func playing() -> IslandModel {
        var m = IslandModel()
        m.setExpandable(true)
        m.setNowPlaying(hasTrack: true, isPlaying: true, now: t0)
        return m
    }

    func testHiddenByDefault() {
        XCTAssertEqual(IslandModel().presentation, .hidden)
    }

    func testPlayingShowsCompactNowPlaying() {
        XCTAssertEqual(playing().presentation, .compact(.nowPlaying))
    }

    func testPausedStaysForGraceThenHides() {
        var m = playing()
        m.setNowPlaying(hasTrack: true, isPlaying: false, now: t0)
        XCTAssertEqual(m.pausedGraceDeadline, t0.addingTimeInterval(10))
        XCTAssertEqual(m.presentation, .compact(.nowPlaying))
        m.pausedGraceEnded(now: t0.addingTimeInterval(5)) // stale call
        XCTAssertEqual(m.presentation, .compact(.nowPlaying))
        XCTAssertNotNil(m.pausedGraceDeadline)
        m.pausedGraceEnded(now: t0.addingTimeInterval(10))
        XCTAssertEqual(m.presentation, .hidden)
        XCTAssertNil(m.pausedGraceDeadline)
    }

    func testResumeClearsDeadline() {
        var m = playing()
        m.setNowPlaying(hasTrack: true, isPlaying: false, now: t0)
        m.setNowPlaying(hasTrack: true, isPlaying: true, now: t0.addingTimeInterval(3))
        XCTAssertNil(m.pausedGraceDeadline)
        XCTAssertEqual(m.presentation, .compact(.nowPlaying))
    }

    func testNoTrackDropsImmediately() {
        var m = playing()
        m.setNowPlaying(hasTrack: true, isPlaying: false, now: t0)
        m.setNowPlaying(hasTrack: false, isPlaying: false, now: t0.addingTimeInterval(1))
        XCTAssertNil(m.pausedGraceDeadline)
        XCTAssertEqual(m.presentation, .hidden)
    }

    func testTimerShowsWhenNothingPlays() {
        var m = IslandModel()
        m.setTimerRunning(true)
        XCTAssertEqual(m.presentation, .compact(.timer))
    }

    func testNowPlayingBeatsTimer() {
        var m = playing()
        m.setTimerRunning(true)
        XCTAssertEqual(m.presentation, .compact(.nowPlaying))
        m.setNowPlaying(hasTrack: false, isPlaying: false, now: t0)
        XCTAssertEqual(m.presentation, .compact(.timer))
    }

    func testPopupPreemptsCompactThenReturns() {
        var m = playing()
        m.enqueue(a1)
        XCTAssertEqual(m.presentation, .popup(a1))
        m.popupFinished()
        XCTAssertEqual(m.presentation, .compact(.nowPlaying))
    }

    func testPopupShownFromHidden() {
        var m = IslandModel()
        m.enqueue(a1)
        XCTAssertEqual(m.presentation, .popup(a1))
        m.popupFinished()
        XCTAssertEqual(m.presentation, .hidden)
    }

    func testPopupWaitsWhileExpanded() {
        var m = playing()
        m.setExpanded(true)
        XCTAssertEqual(m.presentation, .expanded)
        m.enqueue(a1)
        XCTAssertEqual(m.presentation, .expanded)
        m.setExpanded(false)
        XCTAssertEqual(m.presentation, .popup(a1))
    }

    func testQueueDropsOldestBeyondThree() {
        var m = playing()
        m.setExpanded(true)
        for p in 1...5 { m.enqueue(batt(p)) }
        m.setExpanded(false)
        XCTAssertEqual(m.presentation, .popup(batt(3)))
        m.popupFinished()
        XCTAssertEqual(m.presentation, .popup(batt(4)))
        m.popupFinished()
        XCTAssertEqual(m.presentation, .popup(batt(5)))
        m.popupFinished()
        XCTAssertEqual(m.presentation, .compact(.nowPlaying))
    }

    func testQueueLimitExcludesShownPopup() {
        var m = IslandModel()
        for p in 1...4 { m.enqueue(batt(p)) } // 1 shown, 2,3,4 waiting
        var seen: [IslandAlert] = []
        while case .popup(let a) = m.presentation { seen.append(a); m.popupFinished() }
        XCTAssertEqual(seen, [batt(1), batt(2), batt(3), batt(4)])
    }

    func testDisablingKindDropsQueuedAlerts() {
        var m = playing()
        m.setExpanded(true)
        m.enqueue(a1)
        m.enqueue(.timerDone)
        m.dropAlerts(of: .wifi)
        m.setExpanded(false)
        XCTAssertEqual(m.presentation, .popup(.timerDone))
        m.popupFinished()
        XCTAssertEqual(m.presentation, .compact(.nowPlaying))
    }

    func testDropAlertsFinishesShownPopupOfThatKind() {
        var m = playing()
        m.enqueue(a1)
        m.enqueue(.timerDone)
        m.dropAlerts(of: .wifi)
        XCTAssertEqual(m.presentation, .popup(.timerDone))
        m.dropAlerts(of: .timer)
        XCTAssertEqual(m.presentation, .compact(.nowPlaying))
    }

    func testNotExpandableIgnoresHover() {
        var m = IslandModel()
        m.setExpanded(true)
        XCTAssertEqual(m.presentation, .hidden)
        m.setExpandable(true)
        m.setExpanded(true)
        XCTAssertEqual(m.presentation, .expanded)
    }

    func testExpandedFromHiddenAndCollapseToResting() {
        var m = IslandModel()
        m.setExpandable(true)
        m.setExpanded(true)
        XCTAssertEqual(m.presentation, .expanded)
        m.setExpanded(false)
        XCTAssertEqual(m.presentation, .hidden)
    }

    func testExpandWhilePopupShowingRequeuesAtFront() {
        var m = playing()
        m.enqueue(a1)
        m.enqueue(a2)
        m.setExpanded(true)
        XCTAssertEqual(m.presentation, .expanded)
        m.setExpanded(false)
        XCTAssertEqual(m.presentation, .popup(a1))
        m.popupFinished()
        XCTAssertEqual(m.presentation, .popup(a2))
    }

    func testBecomingNotExpandableCollapses() {
        var m = playing()
        m.setExpanded(true)
        m.setExpandable(false)
        XCTAssertEqual(m.presentation, .compact(.nowPlaying))
    }

    func testTimerDoneDurationIs30() {
        XCTAssertEqual(IslandAlert.timerDone.duration, 30)
        XCTAssertEqual(IslandAlert.wifiConnected.duration, 3)
        XCTAssertEqual(IslandAlert.fullyCharged.duration, 3)
        XCTAssertEqual(IslandAlert.timerDone.kind, .timer)
        XCTAssertEqual(IslandAlert.bluetoothConnected(name: "x", kind: .mouse).kind, .bluetooth)
        XCTAssertEqual(IslandAlert.pluggedIn(percent: 1).kind, .battery)
    }

    func testBecomingNotExpandableReleasesWaitingPopups() {
        var m = IslandModel()
        m.setExpandable(true)
        m.setExpanded(true)
        m.enqueue(a1)
        m.setExpandable(false)
        XCTAssertEqual(m.presentation, .popup(a1))
        m.popupFinished()
        XCTAssertEqual(m.presentation, .hidden)
    }

    func testPopupFinishedWithNothingShownIsNoOp() {
        var m = playing()
        m.popupFinished()
        XCTAssertEqual(m.presentation, .compact(.nowPlaying))
        m.setExpanded(true)
        m.popupFinished()
        XCTAssertEqual(m.presentation, .expanded)
    }

    func testRepeatedPausedUpdateKeepsDeadline() {
        var m = playing()
        m.setNowPlaying(hasTrack: true, isPlaying: false, now: t0)
        m.setNowPlaying(hasTrack: true, isPlaying: false, now: t0.addingTimeInterval(4))
        XCTAssertEqual(m.pausedGraceDeadline, t0.addingTimeInterval(10))
    }
}
