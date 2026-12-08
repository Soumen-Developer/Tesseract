import XCTest
@testable import Lid
import TesseractCore

/// Thread-safe fake HID report for an injected `LidSensor` (read on the sensor's queue).
private final class FakeLidReport: @unchecked Sendable {
    private let lock = NSLock()
    private var report: [UInt8]?
    private var reads = 0

    init(angle: Int?) { set(angle: angle) }

    func set(angle: Int?) {
        lock.lock()
        report = angle.map { [1, UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        lock.unlock()
    }

    func read() -> [UInt8]? {
        lock.lock(); defer { lock.unlock() }
        reads += 1
        return report
    }

    var readCount: Int {
        lock.lock(); defer { lock.unlock() }
        return reads
    }
}

/// Clamshell mode (no built-in screen), sensor re-probing, wake, idle ticking and the benign
/// "no built-in screen" capture errors, with an injected screen check, sensor and overlay.
@MainActor
final class LidClamshellTests: XCTestCase {
    private final class FakeOverlay: DesktopFoldOverlayDriving {
        var onFailure: ((Error) -> Void)?
        var onEnded: (() -> Void)?
        var status: DesktopOverlayStatus = .idle
        var error: Error?
        var begins = 0
        var updates = 0
        func warmUp() {}
        func begin(preset: DesktopLidPreset, blur: Bool) async throws {
            begins += 1
            if let error { throw error }
        }
        func update(progress: Double) { updates += 1 }
        func end() {}
    }

    private var builtInPresent = true
    private var displayActive = true
    private var probes: [Bool] = []
    private var sensorFound = true

    private func makeController(report: FakeLidReport, overlay: FakeOverlay? = nil) -> LidController {
        let overlay = overlay ?? FakeOverlay()
        let controller = LidController()
        controller.builtInScreenPresent = { [unowned self] in self.builtInPresent }
        controller.builtInDisplayActive = { [unowned self] in self.displayActive }
        controller.sensorAvailability = { [unowned self] reprobe in
            self.probes.append(reprobe)
            return self.sensorFound
        }
        controller.makeSensor = { LidSensor(reader: { report.read() }) }
        controller.makeOverlay = { overlay }
        return controller
    }

    private func enabled(_ mode: LidMode = .wallpaperOnly) -> LidSettings {
        var s = LidSettings()
        s.enabled = true
        s.mode = mode
        s.clearSeconds = 5
        return s
    }

    func testNoBuiltInScreenMeansNoSensorAndNoProbe() async throws {
        builtInPresent = false
        let report = FakeLidReport(angle: 120)
        let controller = makeController(report: report)
        controller.apply(enabled(), screenCaptureAllowed: false)
        XCTAssertEqual(controller.currentRate, 0, "clamshell: nothing polls")
        XCTAssertTrue(probes.isEmpty, "clamshell: the sensor isn't even probed")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(report.readCount, 0)
        controller.stop()
    }

    func testBuiltInScreenReturningRestartsTheSensorAndLeavingStopsIt() async throws {
        let report = FakeLidReport(angle: 120)
        let controller = makeController(report: report)
        controller.apply(enabled(), screenCaptureAllowed: false)
        XCTAssertEqual(controller.currentRate, 4)
        try await waitUntil(timeout: 5) { controller.lastAngle == 120 }

        // Lid closed on an external display.
        builtInPresent = false
        controller.screenParametersChanged()
        XCTAssertEqual(controller.currentRate, 0)
        XCTAssertNil(controller.lastAngle)
        try await Task.sleep(nanoseconds: 100_000_000)
        let reads = report.readCount
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(report.readCount, reads, "no reads while the built-in screen is gone")

        // Lid opened again.
        builtInPresent = true
        controller.screenParametersChanged()
        XCTAssertEqual(controller.currentRate, 4)
        try await waitUntil(timeout: 5) { report.readCount > reads && controller.lastAngle == 120 }
        controller.stop()
    }

    func testNegativeProbeIsRetriedOnScreenChangeAndRefresh() {
        sensorFound = false
        let report = FakeLidReport(angle: 120)
        let controller = makeController(report: report)
        controller.apply(enabled(), screenCaptureAllowed: false)
        XCTAssertEqual(controller.currentRate, 0)
        XCTAssertFalse(probes.contains(true))

        controller.refreshSensorAvailability()
        XCTAssertEqual(probes.filter { $0 }.count, 1, "the Lid page asks again")
        XCTAssertEqual(controller.currentRate, 0)

        sensorFound = true
        controller.screenParametersChanged()
        XCTAssertEqual(probes.filter { $0 }.count, 2, "a screen change asks again")
        XCTAssertEqual(controller.currentRate, 4, "found now: the sensor starts")
        controller.stop()
    }

    func testAvailabilityCacheKeepsOnlyAPositiveAnswer() {
        var answers = [false, true, false]
        var calls = 0
        let cache = LidSensor.AvailabilityCache(probe: {
            calls += 1
            return answers.removeFirst()
        })
        XCTAssertFalse(cache.value(reprobe: false))
        XCTAssertFalse(cache.value(reprobe: false), "a plain read doesn't probe again")
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(cache.value(reprobe: true), "a negative answer is probed again")
        XCTAssertTrue(cache.value(reprobe: true), "a positive answer is kept")
        XCTAssertEqual(calls, 2)
    }

    func testWakeEmitsZeroAndReopensTheSensor() async throws {
        let report = FakeLidReport(angle: 120)
        let controller = makeController(report: report)
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        controller.apply(enabled(), screenCaptureAllowed: false)
        try await waitUntil(timeout: 5) { controller.lastAngle == 120 }
        let reads = report.readCount

        controller.systemDidWake()
        XCTAssertEqual(outputs.last, LidOutput(progress: 0, mode: .wallpaperOnly, active: false))
        XCTAssertEqual(controller.currentRate, 4)
        XCTAssertEqual(controller.progress, 0)
        try await waitUntil(timeout: 5) { report.readCount > reads && controller.lastAngle == 120 }
        controller.stop()
    }

    func testWakeInClamshellKeepsTheSensorOff() {
        let report = FakeLidReport(angle: 120)
        let controller = makeController(report: report)
        controller.apply(enabled(), screenCaptureAllowed: false)
        builtInPresent = false
        controller.systemDidWake()
        XCTAssertEqual(controller.currentRate, 0)
    }

    func testLidHeldStillBelowTheThresholdStopsTicking() async throws {
        let report = FakeLidReport(angle: 40)
        let controller = makeController(report: report)
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        controller.apply(enabled(), screenCaptureAllowed: false)

        try await waitUntil(timeout: 5) { (outputs.last?.progress ?? 0) > 0.5 && !controller.isAnimating }
        XCTAssertTrue(controller.frame.isMoving, "still before the clear time: the engine counts it as moving")
        XCTAssertTrue(outputs.last?.active ?? false)
        let count = outputs.count
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(outputs.count, count, "no 60 Hz outputs while the progress sits at its target")
        XCTAssertFalse(controller.isAnimating)
        controller.stop()
    }

    func testNoBuiltInScreenDuringBeginIsNotAFailure() async throws {
        let overlay = FakeOverlay()
        overlay.error = DesktopFoldError.noBuiltInScreen
        let controller = makeController(report: FakeLidReport(angle: 120), overlay: overlay)
        var failures: [String] = []
        var outputs: [LidOutput] = []
        controller.onCaptureFailure = { failures.append($0) }
        controller.onOutput = { outputs.append($0) }
        var s = enabled(.fullDesktop)
        s.enabled = false
        controller.apply(s, screenCaptureAllowed: true)

        controller.runDemo(duration: 1)
        try await waitUntil(timeout: 5) { outputs.last.map { !$0.active } ?? false }
        XCTAssertEqual(overlay.begins, 1, "no retry within the session")
        XCTAssertTrue(failures.isEmpty, "no banner: the built-in screen is just not back yet")
        XCTAssertEqual(outputs.filter { !$0.active }.count, 1)
    }

    func testStreamStoppingBecauseTheDisplayWentAwayIsNotAFailure() async throws {
        let overlay = FakeOverlay()
        let controller = makeController(report: FakeLidReport(angle: 120), overlay: overlay)
        var failures: [String] = []
        controller.onCaptureFailure = { failures.append($0) }
        var s = enabled(.fullDesktop)
        s.enabled = false
        controller.apply(s, screenCaptureAllowed: true)

        controller.runDemo(duration: 2)
        try await waitUntil(timeout: 5) { overlay.updates > 3 }
        // The window server dropped the built-in display before NSScreen caught up.
        displayActive = false
        overlay.onFailure?(DesktopFoldError.displayNotShareable)
        XCTAssertTrue(failures.isEmpty)

        // With the display there, the same error is a real failure.
        displayActive = true
        controller.stop()
        controller.runDemo(duration: 2)
        try await waitUntil(timeout: 5) { overlay.begins == 2 && overlay.updates > 6 }
        overlay.onFailure?(DesktopFoldError.displayNotShareable)
        XCTAssertEqual(failures.count, 1)
        controller.stop()
    }
}
