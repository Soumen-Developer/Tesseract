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
        var beginCalls: [(preset: DesktopLidPreset, blur: Bool)] = []
        var updates: [Double] = []
        var endCalls = 0
        var error: Error?
        var beginDelayNanoseconds: UInt64 = 0
        /// Events in order: "begin", "begun", "update", "end".
        var events: [String] = []

        func begin(preset: DesktopLidPreset, blur: Bool) async throws {
            beginCalls.append((preset, blur))
            events.append("begin")
            if beginDelayNanoseconds > 0 { try? await Task.sleep(nanoseconds: beginDelayNanoseconds) }
            if let error { throw error }
            events.append("begun")
        }

        func warmUp() { warmUps += 1 }

        func update(progress: Double) {
            updates.append(progress)
            if events.last != "update" { events.append("update") }
        }

        func end() {
            endCalls += 1
            events.append("end")
        }
    }

    private func settings(mode: LidMode, preset: DesktopLidPreset = .duo) -> LidSettings {
        var s = LidSettings()
        s.enabled = false
        s.mode = mode
        s.desktopPreset = preset
        return s
    }

    private func makeController(_ fake: FakeOverlay, created: @escaping () -> Void = {}) -> LidController {
        let controller = LidController()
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

    func testFullDesktopDemoDrivesOverlayBeginUpdateEnd() async throws {
        let fake = FakeOverlay()
        let controller = makeController(fake)
        var outputs: [LidOutput] = []
        var failures: [String] = []
        controller.onOutput = { outputs.append($0) }
        controller.onCaptureFailure = { failures.append($0) }
        controller.apply(settings(mode: .wallpaperOnly), screenCaptureAllowed: true)

        controller.runDemo(duration: 1, mode: .fullDesktop, desktopPreset: .iris)
        try await waitUntil(timeout: 5) { outputs.last.map { !$0.active } ?? false }

        XCTAssertTrue(outputs.allSatisfy { $0.mode == .fullDesktop })
        XCTAssertEqual(fake.beginCalls.count, 1, "one begin per lid session")
        XCTAssertEqual(fake.beginCalls.first?.preset, .iris)
        XCTAssertEqual(fake.beginCalls.first?.blur, true)
        XCTAssertGreaterThan(fake.updates.count, 10)
        XCTAssertEqual(fake.updates.max() ?? 0, 0.933, accuracy: 0.02)
        XCTAssertEqual(fake.endCalls, 1)
        XCTAssertEqual(fake.events.first, "begin")
        XCTAssertEqual(fake.events.last, "end")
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
        XCTAssertEqual(fake.events.filter { $0 != "update" }, ["begin", "begun", "end"], "no second begin")
        XCTAssertEqual(fake.events.last, "end", "no update after stop")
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
        try await waitUntil(timeout: 5) { fake.updates.count > 3 }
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
        try await waitUntil(timeout: 5) { fake.events.contains("begun") && fake.updates.count > 3 }
        // The overlay ended itself (watchdog or screens asleep) while the lid is still active.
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
