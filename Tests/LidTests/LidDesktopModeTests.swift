import LidRender
import QuartzCore
import XCTest
@testable import Lid
import TesseractCore

/// Full-desktop routing in `LidController`, with a fake overlay: no screen capture, no window, no
/// permission needed. The demo sweep drives the pipeline.
@MainActor
final class LidDesktopModeTests: XCTestCase {
    private final class FakeOverlay: DesktopFoldOverlayDriving {
        var onFailure: ((Error) -> Void)?
        var onEnded: (() -> Void)?
        var status: DesktopOverlayStatus = .idle
        var warmUps = 0
        /// The snapshot each `begin` saw first, and its motion provider.
        var beginCalls: [(effect: LidEffect, blur: Bool)] = []
        var motion: (@Sendable () -> LidMotionSnapshot)?
        var endCalls = 0
        var error: Error?
        var beginDelayNanoseconds: UInt64 = 0
        /// Events in order: "begin", "begun", "end".
        var events: [String] = []

        func begin(motion: @escaping @Sendable () -> LidMotionSnapshot) async throws {
            let snapshot = motion()
            beginCalls.append((snapshot.effect, snapshot.blur))
            self.motion = motion
            events.append("begin")
            if beginDelayNanoseconds > 0 { try? await Task.sleep(nanoseconds: beginDelayNanoseconds) }
            if let error { throw error }
            events.append("begun")
        }

        func warmUp() { warmUps += 1 }

        func end() {
            endCalls += 1
            events.append("end")
        }
    }

    private func settings(mode: LidMode, effect: LidEffect = .duo) -> LidSettings {
        var s = LidSettings()
        s.enabled = false
        s.mode = mode
        s.effect = effect
        return s
    }

    private func makeController(_ fake: FakeOverlay, created: @escaping () -> Void = {}) -> LidController {
        let controller = LidController()
        // A Mac with a built-in screen, as on a laptop. CI runners are virtual Macs with none, and
        // there a capture failure is (correctly) the screen going away, which reports nothing.
        controller.builtInScreenPresent = { true }
        controller.builtInDisplayActive = { true }
        controller.makeOverlay = {
            created()
            return fake
        }
        return controller
    }

    func testFullDesktopWithoutPermissionDemoIsWallpaperOnly() async throws {
        let fake = FakeOverlay()
        var created = 0
        let controller = makeController(fake) { created += 1 }
        var outputs: [LidOutput] = []
        var failures: [String] = []
        controller.onOutput = { outputs.append($0) }
        controller.onCaptureFailure = { failures.append($0) }
        controller.apply(settings(mode: .fullDesktop), screenCaptureAllowed: false)

        controller.runDemo(duration: 1)
        try await waitUntil(timeout: 5) { outputs.last.map { !$0.active } ?? false }

        XCTAssertFalse(outputs.isEmpty)
        XCTAssertTrue(outputs.allSatisfy { $0.mode == .wallpaperOnly })
        XCTAssertEqual(created, 0, "no overlay without Screen Recording")
        XCTAssertTrue(failures.isEmpty, "a resolved fallback is not a capture failure")
    }

    func testFullDesktopDemoDrivesOverlayBeginAndEnd() async throws {
        let fake = FakeOverlay()
        let controller = makeController(fake)
        var outputs: [LidOutput] = []
        var failures: [String] = []
        controller.onOutput = { outputs.append($0) }
        controller.onCaptureFailure = { failures.append($0) }
        controller.apply(settings(mode: .wallpaperOnly), screenCaptureAllowed: true)

        controller.runDemo(duration: 1, mode: .fullDesktop, effect: .iris)
        var peak = 0.0
        let deadline = Date().addingTimeInterval(5)
        while outputs.last?.active != false, Date() < deadline {
            if let motion = fake.motion { peak = max(peak, motion().progressAt(CACurrentMediaTime())) }
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        XCTAssertEqual(outputs.map(\.active), [true, false], "one session: one active, one inactive output")
        XCTAssertTrue(outputs.allSatisfy { $0.mode == .fullDesktop })
        XCTAssertEqual(fake.beginCalls.count, 1, "one begin per lid session")
        XCTAssertEqual(fake.beginCalls.first?.effect, .iris)
        XCTAssertEqual(fake.beginCalls.first?.blur, true)
        XCTAssertGreaterThan(peak, 0.92, "the overlay reads the sweep from the snapshot (0.933 at 20°)")
        XCTAssertLessThan(peak, 0.98)
        XCTAssertEqual(fake.endCalls, 1)
        XCTAssertEqual(fake.events, ["begin", "begun", "end"])
        XCTAssertEqual(fake.motion?().active, false, "the snapshot reads inactive after the session")
        XCTAssertTrue(failures.isEmpty)

        // The override is gone once the demo settled: a plain demo uses the applied mode again.
        outputs.removeAll()
        controller.runDemo(duration: 1)
        try await waitUntil(timeout: 5) { outputs.last.map { !$0.active } ?? false }
        XCTAssertTrue(outputs.allSatisfy { $0.mode == .wallpaperOnly })
        XCTAssertEqual(fake.beginCalls.count, 1)
    }

    func testBeginFailureFallsBackToWallpaperForTheSession() async throws {
        let fake = FakeOverlay()
        fake.error = DesktopFoldError.permissionDenied
        let controller = makeController(fake)
        var outputs: [LidOutput] = []
        var failures: [String] = []
        controller.onOutput = { outputs.append($0) }
        controller.onCaptureFailure = { failures.append($0) }
        controller.apply(settings(mode: .fullDesktop), screenCaptureAllowed: true)

        controller.runDemo(duration: 1)
        try await waitUntil(timeout: 5) { outputs.last.map { !$0.active } ?? false }

        XCTAssertEqual(failures, [LidController.screenRecordingMessage])
        XCTAssertEqual(fake.beginCalls.count, 1, "no retry within the session")
        XCTAssertEqual(fake.endCalls, 0, "a failed begin has nothing to end")
        XCTAssertEqual(outputs.first?.mode, .fullDesktop)
        let firstFallback = try XCTUnwrap(outputs.firstIndex { $0.mode == .wallpaperOnly })
        XCTAssertTrue(outputs[firstFallback...].allSatisfy { $0.mode == .wallpaperOnly },
                      "wallpaper-only for the rest of the session")
        XCTAssertTrue(outputs[firstFallback].active, "the fallback starts while the lid is still active")

        // A new session tries full desktop again.
        fake.error = nil
        outputs.removeAll()
        controller.runDemo(duration: 1)
        try await waitUntil(timeout: 5) { outputs.last.map { !$0.active } ?? false }
        XCTAssertTrue(outputs.allSatisfy { $0.mode == .fullDesktop })
        XCTAssertEqual(fake.beginCalls.count, 2)
        XCTAssertEqual(fake.endCalls, 1)
    }

    func testStopDuringSlowBeginEndsOnceBeginFinishes() async throws {
        let fake = FakeOverlay()
        fake.beginDelayNanoseconds = 300_000_000
        let controller = makeController(fake)
        var outputs: [LidOutput] = []
        controller.onOutput = { outputs.append($0) }
        controller.apply(settings(mode: .fullDesktop), screenCaptureAllowed: true)

        controller.runDemo(duration: 3)
        try await waitUntil(timeout: 5) { !fake.beginCalls.isEmpty }
        controller.stop()
        XCTAssertEqual(fake.endCalls, 0, "end waits for the running begin")
        try await waitUntil(timeout: 5) { fake.endCalls == 1 }
        XCTAssertEqual(fake.events, ["begin", "begun", "end"], "no second begin")
        XCTAssertEqual(outputs.last, LidOutput(progress: 0, mode: .fullDesktop, active: false))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(fake.endCalls, 1)
        XCTAssertEqual(fake.beginCalls.count, 1)
    }

    func testStreamFailureMidSessionFallsBack() async throws {
        let fake = FakeOverlay()
        let controller = makeController(fake)
        var outputs: [LidOutput] = []
        var failures: [String] = []
        controller.onOutput = { outputs.append($0) }
        controller.onCaptureFailure = { failures.append($0) }
        controller.apply(settings(mode: .fullDesktop), screenCaptureAllowed: true)

        controller.runDemo(duration: 2)
        try await waitUntil(timeout: 5) { fake.events.contains("begun") && controller.progress > 0.1 }
        fake.onFailure?(DesktopFoldError.displayNotShareable)
        let failedAt = outputs.count
        try await waitUntil(timeout: 5) { outputs.last.map { !$0.active } ?? false }

        XCTAssertEqual(failures.count, 1)
        XCTAssertTrue(outputs[failedAt...].allSatisfy { $0.mode == .wallpaperOnly })
        XCTAssertEqual(fake.beginCalls.count, 1)
    }

    func testOverlayEndingItselfIsBegunAgainByTheNextActiveOutput() async throws {
        let fake = FakeOverlay()
        let controller = makeController(fake)
        controller.apply(settings(mode: .fullDesktop), screenCaptureAllowed: true)

        controller.runDemo(duration: 2)
        try await waitUntil(timeout: 5) { fake.events.contains("begun") && controller.progress > 0.1 }
        // The overlay ended itself (watchdog or screens asleep) while the lid is still active: the
        // next reading begins it again.
        fake.onEnded?()
        try await waitUntil(timeout: 5) { fake.beginCalls.count == 2 }
        XCTAssertEqual(fake.endCalls, 0, "the controller doesn't end an overlay that ended itself")
        controller.stop()
        try await waitUntil(timeout: 5) { fake.endCalls == 1 }
    }

    func testShaderWarmsUpOnlyWhenTheEffectiveModeIsFullDesktop() throws {
        try XCTSkipUnless(LidSensor.isAvailable(), "apply only arms lid effects with a sensor present")
        let fake = FakeOverlay()
        var created = 0
        let controller = makeController(fake) { created += 1 }
        var s = settings(mode: .fullDesktop)
        s.enabled = true

        controller.apply(s, screenCaptureAllowed: false)
        XCTAssertEqual(created, 0, "no permission: wallpaper-only, nothing to warm up")

        controller.apply(s, screenCaptureAllowed: true)
        XCTAssertEqual(fake.warmUps, 1)
        controller.stop()
    }

    func testFullDesktopDemoWarmsUp() async throws {
        let fake = FakeOverlay()
        let controller = makeController(fake)
        controller.apply(settings(mode: .wallpaperOnly), screenCaptureAllowed: true)
        controller.runDemo(duration: 1, mode: .fullDesktop)
        XCTAssertEqual(fake.warmUps, 1)
        controller.stop()
    }
}
