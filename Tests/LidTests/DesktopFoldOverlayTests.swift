import AppKit
import Metal
import XCTest
@testable import Lid
import TesseractCore

/// The `DesktopFoldOverlay` state machine with a fake capture: no Screen Recording permission and
/// no real stream. The overlay window is real but stays empty (no frame ever arrives), so nothing
/// is drawn on screen. Every wait has a deadline of 10 s or less.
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
        var startDelay: UInt64 = 0
        var stopDelay: UInt64 = 0
        var failDuringStart: Error?

        init(recorder: Recorder) { self.recorder = recorder }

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

    /// An overlay on the first screen, with captures configured by `configure`.
    private func makeOverlay(_ configure: @escaping (FakeCapture) -> Void = { _ in }) throws -> DesktopFoldOverlay {
        _ = NSApplication.shared
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        guard let screen = NSScreen.screens.first,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { throw XCTSkip("no screen") }
        let recorder = Recorder()
        self.recorder = recorder
        let environment = DesktopFoldEnvironment(
            screenCaptureAllowed: { true },
            builtInScreen: { [unowned self] in
                self.builtInPresent ? (screen, CGDirectDisplayID(number.uint32Value)) : nil
            },
            makeCapture: { _, _ in
                recorder.captures += 1
                let capture = FakeCapture(recorder: recorder)
                configure(capture)
                return capture
            }
        )
        return DesktopFoldOverlay(environment: environment)
    }

    func testBeginShowsTheWindowFirstAndExcludesIt() async throws {
        let overlay = try makeOverlay()
        try await overlay.begin(preset: .duo, blur: true)
        XCTAssertEqual(recorder.events, ["start", "started"])
        XCTAssertEqual(overlay.status.windowLevel, NSWindow.Level.screenSaver.rawValue)
        XCTAssertTrue(overlay.status.streamRunning)
        let excluded = try XCTUnwrap(recorder.excludedWindowIDs.first)
        XCTAssertGreaterThan(excluded, 0, "the window exists before the stream starts")

        overlay.update(progress: 0)
        overlay.end()
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
        XCTAssertNil(overlay.status.windowLevel)
        XCTAssertFalse(overlay.status.streamRunning)
    }

    func testBeginDuringClearingReusesStreamAndWindow() async throws {
        let overlay = try makeOverlay()
        try await overlay.begin(preset: .fade, blur: false)
        overlay.update(progress: 0.8)
        overlay.end()   // clear animation, about 0.2 s
        XCTAssertNotNil(overlay.status.windowLevel, "the window stays up while clearing")

        try await overlay.begin(preset: .fade, blur: false)
        XCTAssertEqual(recorder.events, ["start", "started"], "no stop, no second stream")
        XCTAssertEqual(recorder.captures, 1)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(recorder.events, ["start", "started"], "the cancelled clear never tears down")
        XCTAssertNotNil(overlay.status.windowLevel)

        overlay.update(progress: 0.1)
        overlay.end()
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
        XCTAssertEqual(recorder.events, ["start", "started", "stop", "stopped"])
        XCTAssertNil(overlay.status.windowLevel)
    }

    func testEndWhileStartingTearsDownOnceStarted() async throws {
        let overlay = try makeOverlay { $0.startDelay = 300_000_000 }
        let begin = Task { try await overlay.begin(preset: .iris, blur: true) }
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
        try await overlay.begin(preset: .duo, blur: true)
        overlay.update(progress: 0)
        overlay.end()   // at progress 0: torn down at once, the stream stops in the background
        XCTAssertTrue(overlay.status.streamRunning, "still stopping")
        XCTAssertNil(overlay.status.windowLevel)

        try await overlay.begin(preset: .duo, blur: true)
        XCTAssertEqual(recorder.events, ["start", "started", "stop", "stopped", "start", "started"],
                       "the new stream starts only after the old one stopped")
        XCTAssertEqual(recorder.captures, 2)

        overlay.update(progress: 0)
        overlay.end()
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
    }

    func testStreamFailureWhileStartingIsReportedOnceByBegin() async throws {
        let overlay = try makeOverlay { $0.failDuringStart = TestError() }
        var failures = 0
        overlay.onFailure = { _ in failures += 1 }
        do {
            try await overlay.begin(preset: .duo, blur: true)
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
        try await overlay.begin(preset: .duo, blur: true)
        captures.first?.onUnexpectedStop?(TestError())
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(ended, 0, "a failure is not a self-end")
        XCTAssertNil(overlay.status.windowLevel)
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
    }

    func testWindowFadesInOverTheFirstFivePercent() async throws {
        let overlay = try makeOverlay()
        try await overlay.begin(preset: .duo, blur: true)
        XCTAssertEqual(overlay.windowAlpha ?? -1, 0, accuracy: 1e-6, "invisible at progress 0")
        overlay.update(progress: 0.025)
        XCTAssertEqual(overlay.windowAlpha ?? -1, 0.5, accuracy: 1e-3)
        overlay.update(progress: 0.05)
        XCTAssertEqual(overlay.windowAlpha ?? -1, 1, accuracy: 1e-6)
        overlay.update(progress: 0.6)
        XCTAssertEqual(overlay.windowAlpha ?? -1, 1, accuracy: 1e-6)
        overlay.update(progress: 0)
        overlay.end()
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
    }

    func testUnchangedUniformsDoNotRedraw() async throws {
        let overlay = try makeOverlay()
        try await overlay.begin(preset: .fade, blur: false)
        let afterBegin = overlay.redrawCount
        overlay.update(progress: 0.4)
        XCTAssertEqual(overlay.redrawCount, afterBegin + 1)
        overlay.update(progress: 0.4)
        overlay.update(progress: 0.4)
        XCTAssertEqual(overlay.redrawCount, afterBegin + 1, "same uniforms: no redraw")
        overlay.update(progress: 0.5)
        XCTAssertEqual(overlay.redrawCount, afterBegin + 2)
        overlay.update(progress: 0)
        overlay.end()
        try await waitUntil(timeout: 5) { self.recorder.events.last == "stopped" }
    }

    func testHungCaptureStartTimesOutAndTearsDown() async throws {
        let overlay = try makeOverlay { $0.startDelay = 2_000_000_000 }
        overlay.beginTimeout = 0.2
        let started = Date()
        do {
            try await overlay.begin(preset: .duo, blur: true)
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
        try await overlay.begin(preset: .iris, blur: true)
        overlay.update(progress: 0.7)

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
