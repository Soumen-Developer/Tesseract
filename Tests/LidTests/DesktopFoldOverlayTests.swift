import AppKit
import LidRender
import Metal
import QuartzCore
import XCTest
@testable import Lid
import TesseractCore

/// A display clock that ticks about 60 times a second on its own thread until stopped (or never,
/// when `stalled`). `stop()` waits for a tick in flight, like the real clocks.
final class TestClock: LidDisplayClock, @unchecked Sendable {
    private let lock = NSLock()
    private let tickLock = NSRecursiveLock()
    private var handler: ((CFTimeInterval) -> Void)?
    private let stalled: Bool

    init(stalled: Bool = false) { self.stalled = stalled }

    func start(on display: CGDirectDisplayID, _ tick: @escaping (CFTimeInterval) -> Void) {
        lock.lock()
        handler = tick
        lock.unlock()
        guard !stalled else { return }
        Thread { [weak self] in
            while let self, self.fire() { usleep(16_000) }
        }.start()
    }

    private func fire() -> Bool {
        tickLock.lock()
        defer { tickLock.unlock() }
        lock.lock()
        let handler = self.handler
        lock.unlock()
        guard let handler else { return false }
        handler(CACurrentMediaTime() + 1.0 / 60)
        return true
    }

    func stop() {
        lock.lock()
        handler = nil
        lock.unlock()
        tickLock.lock()
        tickLock.unlock()
    }
}

/// The `DesktopFoldOverlay` state machine with a fake capture and a test display clock: no Screen
/// Recording permission and no real stream. The overlay window is real, but its layer is made
/// fully transparent, so nothing shows on screen. Every wait has a deadline of 10 s or less.
@MainActor
final class DesktopFoldOverlayTests: XCTestCase {
    /// Records every capture's calls, in order, across captures.
    private final class Recorder {
        var events: [String] = []
        var excludedWindowIDs: [CGWindowID] = []
        var captures = 0
    }

    private final class FakeCapture: DesktopCapturing {
        var onUnexpectedStop: ((Error) -> Void)?
        let recorder: Recorder
        /// The picture the capture "delivers" (nil: none ever arrives).
        nonisolated let source: LidTextureFrameSource?
        var startDelay: UInt64 = 0
        var stopDelay: UInt64 = 0
        var failDuringStart: Error?

        init(recorder: Recorder, source: LidTextureFrameSource?) {
            self.recorder = recorder
            self.source = source
        }

        nonisolated var framesReceived: Int { source == nil ? 0 : 1 }
        nonisolated var hasNewFrame: Bool { source?.hasNewFrame ?? false }
        nonisolated func frame(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> LidSourceFrame? {
            source?.frame(forHostTime: t, cache: cache)
        }

        func start(displayID: CGDirectDisplayID, excludingWindowID: CGWindowID) async throws {
            recorder.events.append("start")
            recorder.excludedWindowIDs.append(excludingWindowID)
            if startDelay > 0 { try? await Task.sleep(nanoseconds: startDelay) }
            if let failDuringStart { onUnexpectedStop?(failDuringStart) }
            recorder.events.append("started")
        }

        func stop() async {
            recorder.events.append("stop")
            if stopDelay > 0 { try? await Task.sleep(nanoseconds: stopDelay) }
            recorder.events.append("stopped")
        }
    }

    private struct TestError: Error {}

    private var recorder = Recorder()
    /// The fake environment's built-in screen is there while this is true.
    private var builtInPresent = true

    /// A snapshot provider at a fixed progress.
    private func motion(_ p: Double, effect: LidEffect = .fade, active: Bool = true) -> @Sendable () -> LidMotionSnapshot {
        { LidMotionSnapshot(effect: effect, progressAt: { _ in p }, blur: false, active: active) }
    }

    /// An overlay on the first screen, with captures configured by `configure`; `frames` makes
    /// each capture deliver a small grey picture.
    private func makeOverlay(frames: Bool = false, stalledClock: Bool = false,
                             _ configure: @escaping (FakeCapture) -> Void = { _ in }) throws -> DesktopFoldOverlay {
        _ = NSApplication.shared
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        guard let screen = NSScreen.screens.first,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { throw XCTSkip("no screen") }
        let recorder = Recorder()
        self.recorder = recorder
        var environment = DesktopFoldEnvironment(
            screenCaptureAllowed: { true },
            builtInScreen: { [unowned self] in
                self.builtInPresent ? (screen, CGDirectDisplayID(number.uint32Value)) : nil
            },
            makeCapture: {
                recorder.captures += 1
                let source = frames ? LidTextureFrameSource.solid(device: device, width: 8, height: 8) : nil
                let capture = FakeCapture(recorder: recorder, source: source)
                configure(capture)
                return capture
            }
        )
        environment.makeSurface = { renderer in
            let surface = LidSurface(renderer: renderer, makeClock: { _ in TestClock(stalled: stalledClock) })
            surface.layer.opacity = 0   // drawn and presented, never seen
            return surface
        }
        return DesktopFoldOverlay(environment: environment)
    }

    func testBeginShowsTheWindowFirstAndExcludesIt() async throws {
        let overlay = try makeOverlay()
        try await overlay.begin(motion: motion(0))
        XCTAssertEqual(recorder.events, ["start", "started"])
        XCTAssertEqual(overlay.status.windowLevel, NSWindow.Level.screenSaver.rawValue)
        XCTAssertTrue(overlay.status.streamRunning)
        let excluded = try XCTUnwrap(recorder.excludedWindowIDs.first)
        XCTAssertGreaterThan(excluded, 0, "the window exists before the stream starts")

        XCTAssertTrue(overlay.status.clockRunning, "the surface's display clock runs during the session")
        overlay.end()
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
        XCTAssertNil(overlay.status.windowLevel)
        XCTAssertFalse(overlay.status.streamRunning)
        try await waitUntil(timeout: 5) { !overlay.status.clockRunning }
    }

    func testBeginDuringClearingReusesStreamAndWindow() async throws {
        let overlay = try makeOverlay(frames: true)
        try await overlay.begin(motion: motion(0.8))
        try await waitUntil(timeout: 5) { overlay.currentSurface?.stats.lastProgress == 0.8 }
        overlay.end()   // the surface clears from 0.8: about 0.2 s
        XCTAssertNotNil(overlay.status.windowLevel, "the window stays up while clearing")

        try await overlay.begin(motion: motion(0.8))
        XCTAssertEqual(recorder.events, ["start", "started"], "no stop, no second stream")
        XCTAssertEqual(recorder.captures, 1)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(recorder.events, ["start", "started"], "the cancelled clear never tears down")
        XCTAssertNotNil(overlay.status.windowLevel)
        XCTAssertTrue(overlay.status.clockRunning)
        XCTAssertEqual(overlay.currentSurface?.stats.lastProgress, 0.8, "back at the session's progress")

        overlay.end()
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
        XCTAssertEqual(recorder.events, ["start", "started", "stop", "stopped"])
        XCTAssertNil(overlay.status.windowLevel)
        XCTAssertFalse(overlay.status.clockRunning, "the clock stopped with the clear")
    }

    func testEndWhileStartingTearsDownOnceStarted() async throws {
        let overlay = try makeOverlay { $0.startDelay = 300_000_000 }
        let begin = Task { try await overlay.begin(motion: motion(0)) }
        try await waitUntil(timeout: 5) { self.recorder.events.contains("start") }
        overlay.end()
        try await begin.value
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
        XCTAssertEqual(recorder.events, ["start", "started", "stop", "stopped"])
        XCTAssertNil(overlay.status.windowLevel, "the window is torn down")
        XCTAssertFalse(overlay.status.streamRunning)
    }

    func testBeginWaitsForThePreviousStop() async throws {
        let overlay = try makeOverlay { $0.stopDelay = 300_000_000 }
        try await overlay.begin(motion: motion(0))
        overlay.end()   // at progress 0: torn down at once, the stream stops in the background
        XCTAssertTrue(overlay.status.streamRunning, "still stopping")
        XCTAssertNil(overlay.status.windowLevel)

        try await overlay.begin(motion: motion(0))
        XCTAssertEqual(recorder.events, ["start", "started", "stop", "stopped", "start", "started"],
                       "the new stream starts only after the old one stopped")
        XCTAssertEqual(recorder.captures, 2)

        overlay.end()
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
    }

    func testStreamFailureWhileStartingIsReportedOnceByBegin() async throws {
        let overlay = try makeOverlay { $0.failDuringStart = TestError() }
        var failures = 0
        overlay.onFailure = { _ in failures += 1 }
        do {
            try await overlay.begin(motion: motion(0))
            XCTFail("begin should throw")
        } catch is TestError {}
        XCTAssertEqual(failures, 0, "reported by begin, not also through onFailure")
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
        XCTAssertNil(overlay.status.windowLevel, "the window is torn down")
    }

    func testStreamFailureWhileRunningReportsOnFailure() async throws {
        var captures: [FakeCapture] = []
        let overlay = try makeOverlay { captures.append($0) }
        var failures = 0
        var ended = 0
        overlay.onFailure = { _ in failures += 1 }
        overlay.onEnded = { ended += 1 }
        try await overlay.begin(motion: motion(0))
        captures.first?.onUnexpectedStop?(TestError())
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(ended, 0, "a failure is not a self-end")
        XCTAssertNil(overlay.status.windowLevel)
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
    }

    func testWindowStaysOpaqueAndTheLayerStartsTransparent() async throws {
        let overlay = try makeOverlay()
        try await overlay.begin(motion: motion(0.025))
        XCTAssertEqual(overlay.windowAlpha ?? -1, 1, accuracy: 1e-6, "the fade-in is in the shader, not the window")
        XCTAssertEqual(overlay.currentSurface?.layer.isOpaque, false,
                       "transparent until the first frame: the window is up before the stream")
        overlay.end()
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
    }

    func testDrawsAtTheCapturesResolution() async throws {
        let overlay = try makeOverlay()
        try await overlay.begin(motion: motion(0.3))
        let surface = try XCTUnwrap(overlay.currentSurface)
        let screen = try XCTUnwrap(NSScreen.screens.first)
        // The capture is half the display's pixels: drawing more pixels than it has adds GPU work
        // and no detail; Core Animation scales the drawable to the window.
        XCTAssertEqual(surface.layer.drawableSize.width,
                       (screen.frame.width * screen.backingScaleFactor * DesktopCapture.scale).rounded(), accuracy: 1)
        XCTAssertEqual(surface.layer.drawableSize.height,
                       (screen.frame.height * screen.backingScaleFactor * DesktopCapture.scale).rounded(), accuracy: 1)
        overlay.end()
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
    }

    func testDrawsOffMainOnlyWhenSomethingChanges() async throws {
        let overlay = try makeOverlay(frames: true)
        try await overlay.begin(motion: motion(0.4))
        let surface = try XCTUnwrap(overlay.currentSurface)
        try await waitUntil(timeout: 5) { surface.stats.ticks > 10 }
        XCTAssertEqual(surface.stats.drawnFrames, 1, "one picture, one progress: one frame")
        XCTAssertEqual(overlay.status.framesDrawn, 1)
        try await overlay.begin(motion: motion(0.5))   // a running overlay only swaps the motion
        try await waitUntil(timeout: 5) { surface.stats.lastProgress == 0.5 }
        XCTAssertEqual(surface.stats.drawnFrames, 2)
        XCTAssertEqual(recorder.captures, 1)
        overlay.end()
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" && !overlay.status.clockRunning }
    }

    func testWatchdogEndsTheOverlayWhenTheSessionIsNoLongerActive() async throws {
        let overlay = try makeOverlay()
        overlay.watchdogInterval = 0.1
        var ended = 0
        overlay.onEnded = { ended += 1 }
        try await overlay.begin(motion: motion(0.3, active: false))
        try await waitUntil(timeout: 5) { ended == 1 }
        XCTAssertNil(overlay.status.windowLevel)
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" && !overlay.status.clockRunning }
    }

    func testWatchdogEndsTheOverlayWhenTheClockStalls() async throws {
        let overlay = try makeOverlay(stalledClock: true)
        overlay.watchdogInterval = 0.1
        var ended = 0
        overlay.onEnded = { ended += 1 }
        try await overlay.begin(motion: motion(0.3))
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(ended, 0, "one check without a tick is not enough")
        try await waitUntil(timeout: 5) { ended == 1 }
        XCTAssertNil(overlay.status.windowLevel)
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" && !overlay.status.clockRunning }
    }

    func testActiveSessionKeepsTheOverlayUp() async throws {
        let overlay = try makeOverlay()
        overlay.watchdogInterval = 0.1
        var ended = 0
        overlay.onEnded = { ended += 1 }
        try await overlay.begin(motion: motion(0.3))
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(ended, 0, "a ticking clock and an active snapshot: no watchdog end")
        XCTAssertNotNil(overlay.status.windowLevel)
        overlay.end()
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
    }

    func testHungCaptureStartTimesOutAndTearsDown() async throws {
        let overlay = try makeOverlay { $0.startDelay = 2_000_000_000 }
        overlay.beginTimeout = 0.2
        let started = Date()
        do {
            try await overlay.begin(motion: motion(0))
            XCTFail("begin should time out")
        } catch DesktopFoldError.timedOut {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
        XCTAssertNil(overlay.status.windowLevel, "no invisible window left up")
        // The hung capture is told to stop (from the background stop task).
        try await waitUntil(timeout: 5) { self.recorder.events.contains("stop") }
        try await waitUntil(timeout: 5) { self.recorder.events.contains("started") && self.recorder.events.contains("stopped") }
        XCTAssertNil(overlay.status.windowLevel)
    }

    func testBuiltInScreenGoingAwayEndsTheOverlay() async throws {
        let overlay = try makeOverlay()
        var ended = 0
        var failures = 0
        overlay.onEnded = { ended += 1 }
        overlay.onFailure = { _ in failures += 1 }
        try await overlay.begin(motion: motion(0.7))

        // A screen change that keeps the built-in screen changes nothing.
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertNotNil(overlay.status.windowLevel)
        XCTAssertEqual(ended, 0)

        builtInPresent = false
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertNil(overlay.status.windowLevel, "torn down at once, no clear animation")
        XCTAssertEqual(ended, 1)
        XCTAssertEqual(failures, 0, "the screen going away is not a failure")
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
    }
}

/// The capture's per-identity texture reuse.
final class LastFrameTextureTests: XCTestCase {
    func testReusesTheTextureOnlyForTheSameIdentityAndCache() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        var a: CVMetalTextureCache?, b: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &a)
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &b)
        let cacheA = try XCTUnwrap(a), cacheB = try XCTUnwrap(b)
        let source = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 4, height: 4))
        let frame = try XCTUnwrap(source.frame(forHostTime: 0, cache: cacheA))
        let last = LastFrameTexture()
        XCTAssertNil(last.frame(identity: frame.identity, cache: cacheA))
        last.store(frame, cache: cacheA)
        XCTAssertTrue(last.frame(identity: frame.identity, cache: cacheA)?.texture === frame.texture)
        XCTAssertNil(last.frame(identity: frame.identity + 1, cache: cacheA), "a new picture makes a new texture")
        XCTAssertNil(last.frame(identity: frame.identity, cache: cacheB), "a new session's cache makes its own")
        last.clear()
        XCTAssertNil(last.frame(identity: frame.identity, cache: cacheA))
    }
}
