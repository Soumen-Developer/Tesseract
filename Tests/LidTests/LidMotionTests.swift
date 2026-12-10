import LidRender
import QuartzCore
import XCTest
@testable import Lid
import TesseractCore

/// The controller without a timer: progress is evaluated at presentation time through
/// `motionSnapshot()`, and `onOutput` fires only on active/inactive transitions and mode changes.
@MainActor
final class LidMotionTests: XCTestCase {
    /// Thread-safe fake HID report for an injected `LidSensor`.
    private final class FakeReport: @unchecked Sendable {
        private let lock = NSLock()
        private var report: [UInt8]?
        init(angle: Int?) { set(angle: angle) }
        func set(angle: Int?) {
            lock.lock()
            report = angle.map { [1, UInt8($0 & 0xFF), UInt8($0 >> 8)] }
            lock.unlock()
        }
        func read() -> [UInt8]? {
            lock.lock(); defer { lock.unlock() }
            return report
        }
    }

    private final class FakeOverlay: DesktopFoldOverlayDriving {
        var onFailure: ((Error) -> Void)?
        var onEnded: (() -> Void)?
        var status: DesktopOverlayStatus = .idle
        var motions: [@Sendable () -> LidMotionSnapshot] = []
        var ends = 0
        func warmUp() {}
        func begin(motion: @escaping @Sendable () -> LidMotionSnapshot) async throws { motions.append(motion) }
        func end() { ends += 1 }
    }

    private func makeController(report: FakeReport, overlay: FakeOverlay? = nil) -> LidController {
        let overlay = overlay ?? FakeOverlay()
        let controller = LidController()
        controller.builtInScreenPresent = { true }
        controller.builtInDisplayActive = { true }
        controller.sensorAvailability = { _ in true }
        controller.makeSensor = { LidSensor(reader: { report.read() }) }
        controller.makeOverlay = { overlay }
        return controller
    }

    private func settings(enabled: Bool = true, mode: LidMode = .wallpaperOnly) -> LidSettings {
        var s = LidSettings()
        s.enabled = enabled
        s.mode = mode
        s.clearSeconds = 5
        s.thresholdDegrees = 100
        return s
    }

    func testSnapshotProgressMatchesEngineTarget() async throws {
        // From above the fixed threshold: a first reading below it would be the start itself.
        let report = FakeReport(angle: 120)
        let controller = makeController(report: report)
        var fixed = settings()
        fixed.useFixedStart = true
        controller.apply(fixed, screenCaptureAllowed: false)
        try await waitUntil(timeout: 5) { controller.lastAngle == 120 }
        report.set(angle: 50)
        try await waitUntil(timeout: 5) { controller.lastAngle == 50 }
        // Long enough for the estimator to settle on the raw reading.
        try await Task.sleep(nanoseconds: 600_000_000)
        let expected = LidMath.progress(angle: 50, threshold: 100)
        let snapshot = controller.motionSnapshot()
        XCTAssertTrue(snapshot.active)
        XCTAssertEqual(snapshot.effect, .duo)
        XCTAssertEqual(snapshot.progressAt(CACurrentMediaTime()), expected, accuracy: 1e-9)
        XCTAssertEqual(snapshot.progressAt(CACurrentMediaTime() + 1.0 / 60), expected, accuracy: 1e-9)
        XCTAssertEqual(controller.target, expected, accuracy: 1e-9)
        XCTAssertEqual(controller.progress, expected, accuracy: 1e-9)
        let defocus = try XCTUnwrap(snapshot.defocusAt)
        XCTAssertEqual(defocus(CACurrentMediaTime()), LidVisualState.at(angle: 50, reference: 100).defocus,
                       accuracy: 1e-9)
        // Ghost's plane: the tilt from the start angle and that angle, through the same read.
        let state = try XCTUnwrap(snapshot.stateAt)(CACurrentMediaTime())
        XCTAssertEqual(state.tilt, 50 * .pi / 180, accuracy: 1e-9)
        XCTAssertEqual(state.referenceAngle, 100)
        controller.stop()
    }

    // MARK: - Start from the current angle, 2° activation

    func testSteadyLidAtLaunchStartsNothing() async throws {
        let overlay = FakeOverlay()
        let report = FakeReport(angle: 110)
        let controller = makeController(report: report, overlay: overlay)
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        var s = settings(mode: .fullDesktop)
        s.thresholdDegrees = 140   // the owner's setting: the lid is 30° below it
        controller.apply(s, screenCaptureAllowed: true)
        try await waitUntil(timeout: 5) { controller.lastAngle == 110 }
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertTrue(outputs.isEmpty, "nothing runs after launch: the first reading is the start")
        XCTAssertTrue(overlay.motions.isEmpty, "no capture")
        // The same after a wake and after a demo.
        controller.systemDidWake()
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(outputs.isEmpty)
        controller.runDemo(duration: 1)
        try await waitUntil(timeout: 5) { outputs.last?.active == false }
        let afterDemo = outputs.count
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(outputs.count, afterDemo, "the sensor takes over without a session")
        XCTAssertEqual(overlay.motions.count, 1, "only the demo's own session")
        controller.stop()
    }

    func testSmallNudgeAfterRestStartsNothingAndAThreeDegreeCloseOneSession() async throws {
        let overlay = FakeOverlay()
        let report = FakeReport(angle: 110)
        let controller = makeController(report: report, overlay: overlay)
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        var s = settings(mode: .fullDesktop)
        s.clearSeconds = 1
        controller.apply(s, screenCaptureAllowed: true)
        try await waitUntil(timeout: 5) { controller.frame.isCleared }
        // A 1° nudge (the estimator shows it as up to 1°): under the 2° activation.
        report.set(angle: 109)
        try await waitUntil(timeout: 5) { controller.lastAngle == 109 }
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertTrue(outputs.isEmpty, "a nudge never starts a session")
        XCTAssertTrue(overlay.motions.isEmpty, "nor capture")
        // Closing 3° below the rest: exactly one session, ending once back at the rest.
        report.set(angle: 106)
        try await waitUntil(timeout: 5) { outputs.last?.active == true }
        report.set(angle: 110)
        try await waitUntil(timeout: 5) { outputs.last?.active == false }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(outputs.map(\.active), [true, false])
        XCTAssertEqual(overlay.motions.count, 1)
        controller.stop()
    }

    func testOutputFiresOnlyOnTransitions() async throws {
        let controller = LidController()
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        controller.apply(settings(enabled: false), screenCaptureAllowed: false)
        controller.runDemo(duration: 1)
        var peak = 0.0
        let deadline = Date().addingTimeInterval(5)
        while outputs.last?.active != false, Date() < deadline {
            peak = max(peak, controller.progress)
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(outputs.filter(\.active).count, 1, "exactly one active output")
        XCTAssertEqual(outputs.filter { !$0.active }.count, 1, "exactly one inactive output")
        XCTAssertEqual(outputs.last, LidOutput(progress: 0, mode: .wallpaperOnly, active: false))
        XCTAssertGreaterThan(peak, 0.92, "the progress itself still sweeps (read, not pushed)")
        XCTAssertLessThan(peak, 0.98)
        XCTAssertFalse(controller.hasScheduledWork, "nothing left to run once settled")
    }

    func testSettingsChangeDuringSessionAppliesNextSession() async throws {
        let overlay = FakeOverlay()
        let controller = makeController(report: FakeReport(angle: 120), overlay: overlay)
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        var first = settings(enabled: false, mode: .fullDesktop)
        first.effect = .tilt
        first.blur = true
        controller.apply(first, screenCaptureAllowed: true)

        controller.runDemo(duration: 1.5)
        try await waitUntil(timeout: 5) { overlay.motions.count == 1 && controller.progress > 0.2 }
        var second = first
        second.effect = .iris
        second.blur = false
        controller.apply(second, screenCaptureAllowed: true)
        let during = try XCTUnwrap(overlay.motions.first)()
        XCTAssertEqual(during.effect, .tilt, "the session keeps the effect it began with")
        XCTAssertTrue(during.blur)
        XCTAssertTrue(during.active)
        XCTAssertEqual(controller.motionSnapshot().effect, .tilt)
        try await waitUntil(timeout: 5) { outputs.last?.active == false }
        XCTAssertFalse(overlay.motions[0]().active, "with the session over, the snapshot reads inactive")

        controller.runDemo(duration: 1)
        try await waitUntil(timeout: 5) { overlay.motions.count == 2 }
        let next = overlay.motions[1]()
        XCTAssertEqual(next.effect, .iris, "the next session uses the new settings")
        XCTAssertFalse(next.blur)
        try await waitUntil(timeout: 5) { outputs.last?.active == false && outputs.count == 4 }
    }

    func testNoClockAfterDisable() async throws {
        let overlay = FakeOverlay()
        let report = FakeReport(angle: 120)
        let controller = makeController(report: report, overlay: overlay)
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        controller.apply(settings(mode: .fullDesktop), screenCaptureAllowed: true)
        try await waitUntil(timeout: 5) { controller.lastAngle == 120 }
        report.set(angle: 40)
        try await waitUntil(timeout: 5) { outputs.last?.active == true && overlay.motions.count == 1 }
        let motion = overlay.motions[0]
        XCTAssertTrue(motion().active)

        // Lid held, the effect is up: disable.
        controller.apply(settings(enabled: false, mode: .fullDesktop), screenCaptureAllowed: true)
        XCTAssertEqual(outputs.last, LidOutput(progress: 0, mode: .fullDesktop, active: false))
        XCTAssertEqual(overlay.ends, 1, "the overlay (and its display clock) is ended")
        XCTAssertFalse(controller.hasScheduledWork, "no timer, no pending clear")
        XCTAssertEqual(controller.currentRate, 0)
        XCTAssertEqual(controller.progress, 0)
        XCTAssertFalse(motion().active, "the surface's snapshot reads inactive")
        XCTAssertFalse(controller.motionSnapshot().active)
        let count = outputs.count
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(outputs.count, count, "silence after disable")
        XCTAssertFalse(controller.hasScheduledWork)
    }

    func testHeldLidClearsWithMacDuosEasedReturnThenGoesInactive() async throws {
        let report = FakeReport(angle: 120)
        let controller = makeController(report: report)
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        var s = settings()
        s.clearSeconds = 1
        controller.apply(s, screenCaptureAllowed: false)
        try await waitUntil(timeout: 5) { controller.lastAngle == 120 }
        report.set(angle: 50)
        try await waitUntil(timeout: 5) { outputs.last?.active == true }
        // Still for the clear time (1 s), then the 0.6 s eased return, then one inactive output.
        try await waitUntil(timeout: 5) { controller.frame.isCleared }
        let clearedAt = CACurrentMediaTime()
        let snapshot = controller.motionSnapshot()
        XCTAssertTrue(snapshot.active, "still showing while it clears")
        let p0 = snapshot.progressAt(clearedAt)
        XCTAssertGreaterThan(p0, 0.3)
        XCTAssertLessThan(snapshot.progressAt(clearedAt + 0.3), p0)
        XCTAssertEqual(snapshot.progressAt(clearedAt + LidVisualState.clearDuration + 0.05), 0)
        try await waitUntil(timeout: 3) { outputs.last?.active == false }
        XCTAssertGreaterThan(CACurrentMediaTime() - clearedAt, 0.4, "inactive only after the eased return")
        XCTAssertEqual(outputs.filter { !$0.active }.count, 1)
        XCTAssertFalse(controller.hasScheduledWork)
        controller.stop()
    }
}
