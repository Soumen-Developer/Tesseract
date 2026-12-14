import LidRender
import QuartzCore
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
        var ends = 0
        var motion: (@Sendable () -> LidMotionSnapshot)?
        func warmUp() {}
        func begin(motion: @escaping @Sendable () -> LidMotionSnapshot) async throws {
            begins += 1
            self.motion = motion
            if let error { throw error }
        }
        func end() { ends += 1 }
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
        // These tests are written against the fixed 100° start (absolute angles).
        s.useFixedStart = true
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
        controller.reprobeInterval = 0   // back-to-back re-probes; the limit has its own test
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

    /// A controller whose probe goes through a real `AvailabilityCache` (so a negative answer
    /// sticks until re-probed), answering `sensorFound` and counting probes.
    private func makeCachedController() -> (LidController, () -> Int) {
        var count = 0
        let cache = LidSensor.AvailabilityCache(probe: { [unowned self] in
            count += 1
            return self.sensorFound
        })
        let controller = makeController(report: FakeLidReport(angle: 120))
        controller.sensorAvailability = { cache.value(reprobe: $0) }
        return (controller, { count })
    }

    func testClamshellLaunchLeavesTheSensorUnknownWithoutProbing() {
        builtInPresent = false
        let (controller, probeCount) = makeCachedController()
        controller.apply(LidSettings(), screenCaptureAllowed: false)
        XCTAssertNil(controller.knownSensorAvailability, "no built-in screen: unknown, not \"no sensor\"")
        controller.refreshSensorAvailability()
        controller.screenParametersChanged()
        XCTAssertNil(controller.knownSensorAvailability)
        XCTAssertEqual(probeCount(), 0, "clamshell mode never probes")

        builtInPresent = true
        controller.screenParametersChanged()
        XCTAssertEqual(controller.knownSensorAvailability, true)
        XCTAssertEqual(controller.currentRate, 0, "lid effects off: found, but nothing polls")
    }

    func testStaleNegativeProbeRecoversOnScreenChangeWithLidEffectsOff() {
        // Launched in clamshell mode with lid effects off; a probe there said "no sensor".
        builtInPresent = false
        sensorFound = false
        let (controller, probeCount) = makeCachedController()
        var reported: [Bool] = []
        controller.onSensorAvailabilityChange = { reported.append($0) }
        controller.apply(LidSettings(), screenCaptureAllowed: false)
        XCTAssertFalse(controller.isSensorAvailable)
        XCTAssertEqual(controller.knownSensorAvailability, false)
        controller.screenParametersChanged()
        XCTAssertEqual(probeCount(), 1, "no re-probe while the built-in screen is gone")

        // The lid opens: the built-in screen is back and the sensor answers.
        sensorFound = true
        builtInPresent = true
        controller.screenParametersChanged()
        XCTAssertEqual(probeCount(), 2)
        XCTAssertTrue(controller.isSensorAvailable)
        XCTAssertEqual(controller.knownSensorAvailability, true)
        XCTAssertEqual(reported, [false, true])
        XCTAssertEqual(controller.currentRate, 0, "lid effects off: nothing polls")
        controller.refreshSensorAvailability()
        XCTAssertEqual(probeCount(), 2, "a positive answer is never probed again")
    }

    func testStaleNegativeProbeRecoversWhenTheLidPageOpensWithLidEffectsOff() {
        builtInPresent = false
        sensorFound = false
        let (controller, probeCount) = makeCachedController()
        controller.apply(LidSettings(), screenCaptureAllowed: false)
        XCTAssertFalse(controller.isSensorAvailable)

        // The built-in screen is back (its notification already handled); the page opens.
        sensorFound = true
        builtInPresent = true
        XCTAssertFalse(controller.isSensorAvailable, "the negative answer is cached")
        controller.refreshSensorAvailability()
        XCTAssertTrue(controller.isSensorAvailable)
        XCTAssertEqual(controller.knownSensorAvailability, true)
        XCTAssertEqual(probeCount(), 2)
    }

    func testReprobesAreLimitedToOnePerSecond() {
        sensorFound = false
        let (controller, probeCount) = makeCachedController()
        // A test clock and a scheduler that holds the deferred re-probe until the test runs it.
        var clock: TimeInterval = 1000
        var scheduled: [(delay: TimeInterval, work: DispatchWorkItem)] = []
        controller.reprobeClock = { clock }
        controller.scheduleReprobe = { scheduled.append((delay: $0, work: $1)) }
        var reported: [Bool] = []
        controller.onSensorAvailabilityChange = { reported.append($0) }
        controller.apply(LidSettings(), screenCaptureAllowed: false)
        XCTAssertEqual(controller.knownSensorAvailability, false)
        XCTAssertEqual(probeCount(), 1, "the first answer")

        // A burst of screen changes: one re-probe now, one deferred to the end of the second.
        for _ in 0..<6 { controller.screenParametersChanged() }
        controller.refreshSensorAvailability()
        XCTAssertEqual(probeCount(), 2)
        XCTAssertEqual(scheduled.count, 1, "one deferred re-probe for the whole burst")
        XCTAssertEqual(scheduled.first?.delay ?? 0, 1, accuracy: 1e-9)

        clock += 0.6
        controller.screenParametersChanged()
        XCTAssertEqual(probeCount(), 2, "nothing more within the second")
        XCTAssertEqual(scheduled.count, 1, "still the one pending re-probe")

        clock += 0.4
        sensorFound = true
        scheduled[0].work.perform()
        XCTAssertEqual(probeCount(), 3)
        XCTAssertEqual(reported, [false, true], "the deferred answer is reported")

        clock += 1.2
        controller.screenParametersChanged()
        XCTAssertEqual(probeCount(), 3, "one deferred probe, not a poll (a found sensor is kept)")
        XCTAssertEqual(scheduled.count, 1)
        controller.stop()
    }

    func testDeferredReprobeWaitsOnlyForTheRestOfTheSecond() {
        sensorFound = false
        let (controller, probeCount) = makeCachedController()
        var clock: TimeInterval = 50
        var scheduled: [(delay: TimeInterval, work: DispatchWorkItem)] = []
        controller.reprobeClock = { clock }
        controller.scheduleReprobe = { scheduled.append((delay: $0, work: $1)) }
        controller.apply(LidSettings(), screenCaptureAllowed: false)
        XCTAssertEqual(controller.knownSensorAvailability, false)
        controller.refreshSensorAvailability()
        XCTAssertEqual(probeCount(), 2)
        clock += 0.75
        controller.refreshSensorAvailability()
        XCTAssertEqual(scheduled.count, 1)
        XCTAssertEqual(scheduled[0].delay, 0.25, accuracy: 1e-9)
        // Past the second: probes at once and drops the pending one.
        clock += 0.5
        controller.refreshSensorAvailability()
        XCTAssertEqual(probeCount(), 3)
        XCTAssertTrue(scheduled[0].work.isCancelled, "the pending re-probe is cancelled")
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
        // From above the fixed threshold: a first reading below it would be the start itself.
        try await waitUntil(timeout: 5) { controller.lastAngle == 120 }
        report.set(angle: 40)
        try await waitUntil(timeout: 5) { outputs.last?.active == true }
        let reads = report.readCount

        controller.systemDidWake()
        XCTAssertEqual(outputs.last, LidOutput(progress: 0, mode: .wallpaperOnly, active: false),
                       "the session showing before the sleep ends at once")
        XCTAssertEqual(outputs.filter { !$0.active }.count, 1)
        XCTAssertEqual(controller.currentRate, 4)
        XCTAssertEqual(controller.progress, 0)
        XCTAssertFalse(controller.motionSnapshot().active)
        try await waitUntil(timeout: 5) { report.readCount > reads && controller.lastAngle == 40 }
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

    func testLidHeldStillBelowTheThresholdEmitsNothingMore() async throws {
        let report = FakeLidReport(angle: 120)
        let controller = makeController(report: report)
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        controller.apply(enabled(), screenCaptureAllowed: false)
        // From above the fixed threshold: a first reading below it would be the start itself.
        try await waitUntil(timeout: 5) { controller.lastAngle == 120 }
        report.set(angle: 40)

        try await waitUntil(timeout: 5) { outputs.last?.active == true && controller.progress > 0.5 }
        XCTAssertTrue(controller.frame.isMoving, "still before the clear time: the engine counts it as moving")
        let count = outputs.count
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(outputs.count, count, "no outputs while the lid holds still")
        XCTAssertFalse(controller.hasScheduledWork, "no timer: only the 4 Hz sensor runs")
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
        try await waitUntil(timeout: 5) { overlay.begins == 1 && controller.progress > 0.1 }
        // The window server dropped the built-in display before NSScreen caught up.
        displayActive = false
        overlay.onFailure?(DesktopFoldError.displayNotShareable)
        XCTAssertTrue(failures.isEmpty)

        // With the display there, the same error is a real failure.
        displayActive = true
        controller.stop()
        controller.runDemo(duration: 2)
        try await waitUntil(timeout: 5) { overlay.begins == 2 && controller.progress > 0.1 }
        overlay.onFailure?(DesktopFoldError.displayNotShareable)
        XCTAssertEqual(failures.count, 1)
        controller.stop()
    }

    // MARK: - One active threshold

    /// Moves the fake lid back and forth between `a` and `b`, waiting for each reading.
    private func wiggle(_ report: FakeLidReport, _ controller: LidController, between a: Int, and b: Int,
                        times: Int = 8) async throws {
        for i in 0..<times {
            let angle = i.isMultiple(of: 2) ? a : b
            report.set(angle: angle)
            try await waitUntil(timeout: 3) { controller.lastAngle == Double(angle) }
        }
    }

    func testLidMovingJustBelowTheThresholdShowsNothing() async throws {
        let overlay = FakeOverlay()
        let report = FakeLidReport(angle: 120)
        let controller = makeController(report: report, overlay: overlay)
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        controller.apply(enabled(.fullDesktop), screenCaptureAllowed: true)
        try await waitUntil(timeout: 5) { controller.lastAngle == 120 }

        // 99° with the 100° threshold: a target of about 0.0003, at or below activeEpsilon.
        XCTAssertLessThanOrEqual(LidMath.progress(angle: 99, threshold: 100), LidController.activeEpsilon)
        XCTAssertGreaterThan(LidMath.progress(angle: 99, threshold: 100), 0)
        try await wiggle(report, controller, between: 99, and: 101)
        XCTAssertTrue(outputs.isEmpty, "nothing to show: no output at all")
        XCTAssertEqual(overlay.begins, 0, "no stream for an invisible effect")

        // A real session, then the lid hovers at the threshold on its way back.
        report.set(angle: 40)
        try await waitUntil(timeout: 5) { outputs.last?.active == true && overlay.begins == 1 }
        report.set(angle: 99)
        try await waitUntil(timeout: 5) { outputs.last?.active == false }
        try await wiggle(report, controller, between: 101, and: 99)

        XCTAssertEqual(outputs.filter { !$0.active }.count, 1, "exactly one inactive output for the session")
        XCTAssertEqual(outputs.last?.active, false)
        XCTAssertFalse(outputs.contains { $0.active && $0.progress <= LidController.activeEpsilon },
                       "never active with nothing to show")
        XCTAssertEqual(overlay.begins, 1, "hovering at the threshold doesn't restart the overlay")
        controller.stop()
    }

    // MARK: - The flat region

    func testLidMovingInTheFlatRegionNeedsNoOutputsAndKeepsTheOverlay() async throws {
        let overlay = FakeOverlay()
        let report = FakeLidReport(angle: 120)
        let controller = makeController(report: report, overlay: overlay)
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        controller.apply(enabled(.fullDesktop), screenCaptureAllowed: true)
        try await waitUntil(timeout: 5) { controller.lastAngle == 120 }

        // At 5° and below the progress is 1: moving there changes nothing to show.
        report.set(angle: 3)
        try await waitUntil(timeout: 5) { controller.progress == 1 && overlay.begins == 1 }
        let outputCount = outputs.count
        try await wiggle(report, controller, between: 5, and: 3)
        XCTAssertEqual(outputs.count, outputCount, "no new outputs: nothing changed")
        XCTAssertEqual(overlay.begins, 1)
        XCTAssertEqual(overlay.ends, 0, "the overlay stays: its watchdog reads the active snapshot")
        XCTAssertEqual(overlay.motion?().active, true)
        XCTAssertEqual(overlay.motion?().progressAt(CACurrentMediaTime()), 1)
        controller.stop()
    }
}
