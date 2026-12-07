import XCTest
@testable import Lid
import TesseractCore

/// Hardware-independent controller tests (the demo drives the pipeline), plus one smoke test that
/// needs the real sensor. Every wait has a deadline of 10 s or less.
@MainActor
final class LidControllerTests: XCTestCase {
    private func disabledSettings() -> LidSettings {
        var settings = LidSettings()
        settings.enabled = false
        return settings
    }

    func testDemoSweepRisesThenSettlesOnceWithLidEffectsOff() async throws {
        let controller = LidController()
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        controller.apply(disabledSettings(), screenCaptureAllowed: false)
        XCTAssertTrue(outputs.isEmpty)

        controller.runDemo(duration: 1)
        XCTAssertEqual(controller.currentRate, 0)
        try await waitUntil(timeout: 5) { outputs.contains { $0.progress > 0.5 } }
        try await waitUntil(timeout: 5) { outputs.last == LidOutput(progress: 0, mode: .wallpaperOnly, active: false) }

        let peak = outputs.map(\.progress).max() ?? 0
        XCTAssertEqual(peak, 0.933, accuracy: 0.02, "smoothstep at 20° with a 100° threshold")
        XCTAssertEqual(outputs.filter { !$0.active }.count, 1, "exactly one inactive (final) output")
        let settledCount = outputs.count
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(outputs.count, settledCount, "silence after settling")
        XCTAssertEqual(controller.currentRate, 0)
    }

    func testStopDuringDemoEmitsOneZeroThenNothing() async throws {
        let controller = LidController()
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        controller.apply(disabledSettings(), screenCaptureAllowed: false)
        controller.runDemo(duration: 3)
        try await waitUntil(timeout: 5) { (outputs.last?.progress ?? 0) > 0.3 }

        let before = outputs.count
        controller.stop()
        XCTAssertEqual(outputs.count, before + 1)
        XCTAssertEqual(outputs.last, LidOutput(progress: 0, mode: .wallpaperOnly, active: false))
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(outputs.count, before + 1)
        XCTAssertEqual(controller.currentRate, 0)

        controller.stop()
        XCTAssertEqual(outputs.count, before + 1, "a second stop emits nothing")
    }

    func testControllerIsReleasedDuringDemo() async throws {
        weak var weakController: LidController?
        var outputs = 0
        do {
            let controller = LidController()
            controller.onOutput = { _ in outputs += 1 }
            controller.apply(disabledSettings(), screenCaptureAllowed: false)
            controller.runDemo(duration: 3)
            weakController = controller
            try await waitUntil(timeout: 5) { outputs > 0 }
        }
        XCTAssertNil(weakController, "timer closures must not retain the controller")
        let count = outputs
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(outputs, count, "no ticks after release")
    }

    func testRealSensorSmoke() async throws {
        try XCTSkipUnless(LidSensor.isAvailable(), "no lid-angle sensor on this Mac")
        let controller = LidController()
        XCTAssertTrue(controller.isSensorAvailable)
        var settings = LidSettings()
        settings.enabled = true
        controller.apply(settings, screenCaptureAllowed: false)
        XCTAssertEqual(controller.currentRate, 4)
        try await waitUntil(timeout: 5) { controller.lastAngle != nil }
        let angle = try XCTUnwrap(controller.lastAngle)
        XCTAssertTrue((0...180).contains(angle))

        settings.enabled = false
        controller.apply(settings, screenCaptureAllowed: false)
        XCTAssertEqual(controller.currentRate, 0)
        XCTAssertNil(controller.lastAngle)
    }
}

/// Polls `condition` on the main actor every 10 ms; fails (throws) after `timeout` seconds.
@MainActor
func waitUntil(timeout: TimeInterval, file: StaticString = #filePath, line: UInt = #line,
               _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(min(timeout, 10))
    while !condition() {
        if Date() > deadline {
            XCTFail("timed out after \(timeout) s", file: file, line: line)
            throw CancellationError()
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}
