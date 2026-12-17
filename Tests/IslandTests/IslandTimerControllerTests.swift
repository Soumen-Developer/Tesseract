import XCTest
import AppKit
import QuartzCore
import TesseractCore
@testable import Island

/// A clock the tests move by hand. It starts at the real time, so a one-shot timer the controller
/// schedules from it never fires during a test.
private final class TestClock {
    var now = Date()
    func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

@MainActor
final class IslandTimerControllerTests: XCTestCase {
    private let ownerMac = IslandScreen(
        id: "built-in",
        frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
        visibleFrame: CGRect(x: 0, y: 51, width: 1470, height: 872),
        leftArea: CGRect(x: 0, y: 924, width: 645.5, height: 32),
        rightArea: CGRect(x: 824.5, y: 924, width: 645.5, height: 32),
        safeTop: 32, isBuiltIn: true, isMain: true)

    private func makeController(_ clock: TestClock, settings: IslandSettings = IslandSettings()) -> IslandController {
        let screen = ownerMac
        let c = IslandController(helperLocation: nil, screens: { [screen] }, monitors: .inert,
                                 clock: { clock.now })
        c.ordersPanelsFront = false
        c.playsSound = false
        c.apply(settings)
        addTeardownBlock { @MainActor in
            var off = IslandSettings()
            off.enabled = false
            c.apply(off)
        }
        return c
    }

    func testStartSetsRunningAndCompact() {
        let clock = TestClock()
        let c = makeController(clock)
        XCTAssertTrue(c.timerAvailable)
        c.startTimer(300)
        XCTAssertEqual(c.timer.endDate, clock.now.addingTimeInterval(300))
        XCTAssertEqual(c.model.presentation, .compact(.timer))
        XCTAssertEqual(c.endTimerDeadlineForTesting, clock.now.addingTimeInterval(300))
        XCTAssertEqual(c.viewState.timerState.minutes, "5m")
        // Compact shows the minutes, so one one-shot waits for the next minute boundary.
        XCTAssertEqual(c.minuteTimerDeadlineForTesting, clock.now.addingTimeInterval(60))

        clock.advance(30)
        c.startTimer(60)   // starting another replaces it
        XCTAssertEqual(c.timer.endDate, clock.now.addingTimeInterval(60))
        XCTAssertEqual(c.endTimerDeadlineForTesting, clock.now.addingTimeInterval(60))
        XCTAssertEqual(c.viewState.timerState.minutes, "1m")
        XCTAssertNil(c.minuteTimerDeadlineForTesting, "the label doesn't change again before the end")
    }

    func testCancelReturnsHidden() {
        let clock = TestClock()
        let c = makeController(clock)
        c.startTimer(60)
        c.cancelTimer()
        XCTAssertNil(c.timer.endDate)
        XCTAssertEqual(c.model.presentation, .hidden)
        XCTAssertNil(c.endTimerDeadlineForTesting)
        XCTAssertNil(c.minuteTimerDeadlineForTesting)
    }

    func testDisablingTimerCancels() {
        let clock = TestClock()
        var s = IslandSettings()
        let c = makeController(clock, settings: s)
        c.startTimer(60)
        s.timer = false
        c.apply(s)
        XCTAssertFalse(c.timerAvailable)
        XCTAssertNil(c.timer.endDate)
        XCTAssertEqual(c.model.presentation, .hidden)
        XCTAssertNil(c.endTimerDeadlineForTesting)

        c.startTimer(60)   // not available: ignored
        XCTAssertNil(c.timer.endDate)

        // A shown "Timer done" goes too.
        s.timer = true
        c.apply(s)
        c.startTimer(60)
        clock.advance(61)
        c.timerFired()
        XCTAssertEqual(c.model.presentation, .popup(.timerDone))
        s.timer = false
        c.apply(s)
        XCTAssertEqual(c.model.presentation, .hidden)

        // Turning the island off cancels it as well.
        s.timer = true
        c.apply(s)
        c.startTimer(60)
        s.enabled = false
        c.apply(s)
        XCTAssertFalse(c.timerAvailable)
        XCTAssertNil(c.timer.endDate)
        XCTAssertNil(c.endTimerDeadlineForTesting)
    }

    func testFinishEnqueuesTimerDone() {
        let clock = TestClock()
        let c = makeController(clock)
        c.startTimer(60)
        clock.advance(30)
        c.timerFired()   // early (a clock change): nothing yet, and the end timer is set again
        XCTAssertEqual(c.model.presentation, .compact(.timer))
        XCTAssertNotNil(c.endTimerDeadlineForTesting)

        clock.advance(30)
        c.timerFired()
        XCTAssertEqual(c.model.presentation, .popup(.timerDone))
        XCTAssertNil(c.timer.endDate, "the timer is cancelled once it has finished")
        XCTAssertNil(c.endTimerDeadlineForTesting)
        c.timerFired()   // again: nothing more
        c.islandClicked()   // a click dismisses it
        XCTAssertEqual(c.model.presentation, .hidden, "exactly one Timer done")
    }

    func testWakeAfterEndEnqueuesOnce() {
        let clock = TestClock()
        let c = makeController(clock)
        c.startTimer(300)
        clock.advance(3600)   // asleep past the end
        c.systemDidWake()
        XCTAssertEqual(c.model.presentation, .popup(.timerDone))
        XCTAssertNil(c.timer.endDate)
        c.systemDidWake()
        c.timerFired()
        c.islandClicked()
        XCTAssertEqual(c.model.presentation, .hidden, "exactly one Timer done")
    }

    func testWakeBeforeEndRestartsTimersAndRing() {
        let clock = TestClock()
        let c = makeController(clock)
        c.startTimer(600)
        let end = clock.now.addingTimeInterval(600)
        let epoch = c.viewState.timerState.ringEpoch
        clock.advance(250)   // asleep for a while, not past the end
        c.systemDidWake()
        XCTAssertEqual(c.model.presentation, .compact(.timer))
        XCTAssertEqual(c.endTimerDeadlineForTesting, end)
        XCTAssertEqual(c.viewState.timerState.minutes, "6m")
        XCTAssertEqual(c.minuteTimerDeadlineForTesting, end.addingTimeInterval(-300))
        XCTAssertNotEqual(c.viewState.timerState.ringEpoch, epoch, "the ring restarts from the end date")
    }

    func testMinuteTimerOnlyWhileCompactTimerShown() {
        let clock = TestClock()
        let c = makeController(clock)
        c.startTimer(300)
        XCTAssertNotNil(c.minuteTimerDeadlineForTesting)
        c.islandClicked()   // opens the island
        XCTAssertEqual(c.model.presentation, .expanded)
        XCTAssertNil(c.minuteTimerDeadlineForTesting, "none while open")
        c.hoverChanged(false)   // the mouse leaves: closes after 0.3 s
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        XCTAssertEqual(c.model.presentation, .compact(.timer))
        XCTAssertNotNil(c.minuteTimerDeadlineForTesting)

        clock.advance(60)
        c.minuteTimerFired()
        XCTAssertEqual(c.viewState.timerState.minutes, "4m")
        XCTAssertEqual(c.minuteTimerDeadlineForTesting, clock.now.addingTimeInterval(60))
    }

    func testPresetFromOpenIslandKeepsItOpen() {
        let clock = TestClock()
        let c = makeController(clock)
        c.islandClicked()
        XCTAssertEqual(c.model.presentation, .expanded)
        XCTAssertTrue(c.viewState.timerState.presetsShown)
        c.viewState.onStartTimer(60)
        XCTAssertEqual(c.model.presentation, .expanded)
        XCTAssertNotNil(c.timer.endDate)
        c.viewState.onCancelTimer()
        XCTAssertNil(c.timer.endDate)
        XCTAssertEqual(c.model.presentation, .expanded)
    }

    func testRingAnimatesFromWallClock() {
        let clock = TestClock()
        var timer = IslandTimer()
        timer.start(duration: 300, now: clock.now)
        clock.advance(60)
        let view = TimerRingNSView(frame: CGRect(x: 0, y: 0, width: 18, height: 18))
        view.clock = { clock.now }
        view.update(timer: timer, epoch: 0)
        let animation = view.ringLayer.animation(forKey: TimerRingNSView.animationKey) as? CABasicAnimation
        XCTAssertEqual(animation?.fromValue as? Double ?? -1, 0.8, accuracy: 1e-6)
        XCTAssertEqual(animation?.toValue as? Double, 0)
        XCTAssertEqual(animation?.duration ?? 0, 240, accuracy: 1e-6)
        XCTAssertEqual(animation?.isRemovedOnCompletion, false)
        XCTAssertEqual(animation?.fillMode, .forwards)

        clock.advance(120)
        view.update(timer: timer, epoch: 0)   // nothing changed: the running animation stays
        let same = view.ringLayer.animation(forKey: TimerRingNSView.animationKey) as? CABasicAnimation
        XCTAssertEqual(same?.duration ?? 0, 240, accuracy: 1e-6)

        view.update(timer: timer, epoch: 1)   // woke up: start again from the end date
        let restarted = view.ringLayer.animation(forKey: TimerRingNSView.animationKey) as? CABasicAnimation
        XCTAssertEqual(restarted?.fromValue as? Double ?? -1, 0.4, accuracy: 1e-6)
        XCTAssertEqual(restarted?.duration ?? 0, 120, accuracy: 1e-6)

        timer.cancel()
        view.update(timer: timer, epoch: 1)
        XCTAssertNil(view.ringLayer.animation(forKey: TimerRingNSView.animationKey))
    }

    func testRingLayersFollowTheWindowScale() {
        let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 40, height: 40),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = TimerRingNSView(frame: CGRect(x: 0, y: 0, width: 18, height: 18))
        window.contentView?.addSubview(view)
        XCTAssertEqual(view.ringLayer.contentsScale, window.backingScaleFactor,
                       "hand-added layers take the window's scale, or the ring is blurry on Retina")
    }

    func testTallerOpenIslandOnlyWithTrackAndTimer() {
        let layout = IslandLayout(placement: .notch(screenID: "s", rect: CGRect(x: 0, y: 0, width: 179, height: 32)))
        XCTAssertEqual(IslandShapeState.drawn(.expanded, isPill: false, fullScreen: false, timerRow: true),
                       .expandedWithTimer)
        XCTAssertEqual(IslandShapeState.drawn(.expanded, isPill: false, fullScreen: false, timerRow: false),
                       .expanded)
        XCTAssertEqual(IslandShapeState.drawn(.compact(.timer), isPill: false, fullScreen: false, timerRow: true),
                       .compact)
        XCTAssertEqual(layout.size(for: .expandedWithTimer).height,
                       layout.size(for: .expanded).height + IslandLayout.timerRowHeight)
        XCTAssertEqual(layout.size(for: .expandedWithTimer).width, layout.size(for: .expanded).width)
    }

    // MARK: - Views

    private let ownerNotch = CGRect(x: 645.5, y: 924, width: 179, height: 32)

    private func region(of view: NSView, _ rect: CGRect) -> CGFloat {
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        var best: CGFloat = 0
        for y in stride(from: rect.minY, to: rect.maxY, by: 1) {
            for x in stride(from: rect.minX, to: rect.maxX, by: 1) {
                if let c = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB) {
                    best = max(best, c.redComponent, c.greenComponent, c.blueComponent)
                }
            }
        }
        return best
    }

    private func rings(in view: NSView) -> [TimerRingNSView] {
        view.subviews.flatMap { sub -> [TimerRingNSView] in
            (sub as? TimerRingNSView).map { [$0] } ?? rings(in: sub)
        }
    }

    func testCompactTimerShowsMinutesAndRing() {
        let state = IslandViewState()
        var timer = IslandTimer()
        timer.start(duration: 300, now: Date())
        state.timerState.timer = timer
        state.timerState.minutes = "5m"
        state.presentation = .compact(.timer)
        let wc = IslandWindowController(placement: .notch(screenID: "1", rect: ownerNotch),
                                        actions: state, orderFront: false)
        wc.show(.compact, presentation: state.presentation, animated: false)
        let h = wc.host.bounds.height, w = wc.host.bounds.width
        XCTAssertGreaterThan(region(of: wc.host, CGRect(x: 6, y: 8, width: 30, height: h - 16)), 0.5,
                             "the minutes left of the notch")
        XCTAssertEqual(region(of: wc.host, CGRect(x: 45, y: 2, width: w - 90, height: h - 4)), 0,
                       "nothing under the notch")
        let ring = rings(in: wc.host)
        XCTAssertEqual(ring.count, 1, "one ring")
        XCTAssertNotNil(ring.first?.ringLayer.animation(forKey: TimerRingNSView.animationKey))
        if let ring = ring.first {
            let frame = ring.convert(ring.bounds, to: wc.host)
            XCTAssertGreaterThan(frame.minX, w - IslandLayout.compactSide, "the ring is right of the notch")
        }
        wc.close()
    }

    func testOpenIslandWithTrackAndTimerHasTimerRow() {
        let state = IslandViewState()
        state.presentation = .expanded
        state.player.track = NowPlayingInfo(title: "Song", artist: "Band", duration: 200, elapsed: 50,
                                            isPlaying: false, commands: [.play])
        var timer = IslandTimer()
        timer.start(duration: 300, now: Date())
        state.timerState.timer = timer
        let wc = IslandWindowController(placement: .notch(screenID: "1", rect: ownerNotch),
                                        actions: state, orderFront: false)
        wc.show(.expandedWithTimer, animated: false)
        let size = wc.host.bounds.size
        XCTAssertEqual(size, CGSize(width: 360, height: 152 + IslandLayout.timerRowHeight))
        XCTAssertGreaterThan(region(of: wc.host, CGRect(x: 20, y: 156, width: 320, height: 24)), 0.5,
                             "the timer row below Now Playing")
        wc.close()
    }

    func testOpenIslandWithoutTrackOffersPresets() {
        let state = IslandViewState()
        state.presentation = .expanded
        let wc = IslandWindowController(placement: .notch(screenID: "1", rect: ownerNotch),
                                        actions: state, orderFront: false)
        wc.show(.expanded, animated: false)
        let presetsArea = CGRect(x: 40, y: 118, width: 280, height: 12)
        XCTAssertEqual(region(of: wc.host, presetsArea), 0, "no presets with the timer switch off")
        state.timerState.presetsShown = true
        XCTAssertGreaterThan(region(of: wc.host, presetsArea), 0.3, "the presets under Nothing playing")
        XCTAssertEqual(IslandTimer.presets.map(TimerPresetsView.title), ["1 min", "5 min", "10 min", "25 min"])
        wc.close()
    }
}
