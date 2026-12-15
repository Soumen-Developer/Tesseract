import CoreGraphics
import Metal
import QuartzCore
import XCTest
@testable import LidRender
import TesseractCore

final class LidPerfTests: XCTestCase {
    private let refresh = 1.0 / 60

    /// Even 60 Hz frames with an even progress step: no stalls, CV 0, intervals one refresh.
    func testEvenMotionIsSmooth() {
        let frames = (0..<120).map { LidPerf.Present(time: Double($0) * refresh, progress: Double($0) * 0.004) }
        let summary = LidPerf.summarize(frames, refresh: refresh, gpu: [0.001, 0.002, 0.003])
        XCTAssertEqual(summary.frames, 120)
        XCTAssertEqual(summary.stalls, 0)
        XCTAssertEqual(try XCTUnwrap(summary.velocityCV), 0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(summary.p50Ms), 1000 * refresh, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(summary.p95Ms), 1000 * refresh, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(summary.gpuP50Ms), 2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(summary.gpuP95Ms), 3, accuracy: 1e-9)
    }

    /// A skipped refresh while moving is a stall; its step, spread over two refreshes, keeps the
    /// velocity even.
    func testSkippedRefreshIsAStallButNotAJump() {
        var frames = (0..<60).map { LidPerf.Present(time: Double($0) * refresh, progress: Double($0) * 0.004) }
        frames.remove(at: 30)
        let summary = LidPerf.summarize(frames.shuffled(), refresh: refresh, gpu: [])
        XCTAssertEqual(summary.stalls, 1)
        XCTAssertEqual(summary.movingIntervals, 57)
        XCTAssertEqual(try XCTUnwrap(summary.velocityCV), 0, accuracy: 1e-9)
        XCTAssertNil(summary.gpuP95Ms)
    }

    /// Whole-degree pulses (progress moves every third refresh) give a CV far above 0.15.
    func testSteppedMotionHasAHighCV() {
        let frames = (0..<90).map { LidPerf.Present(time: Double($0) * refresh, progress: Double($0 / 3) * 0.012) }
        let summary = LidPerf.summarize(frames, refresh: refresh, gpu: [])
        XCTAssertGreaterThan(try XCTUnwrap(summary.velocityCV), 1)
    }

    /// A held lid (no progress change) has no CV, and the first frame after a hold is no stall.
    func testHoldIsNeitherMovingNorAStall() {
        var frames = (0..<30).map { LidPerf.Present(time: Double($0) * refresh, progress: 0.5) }
        frames += (0..<30).map { LidPerf.Present(time: 2 + Double($0) * refresh, progress: 0.5 + Double($0 + 1) * 0.004) }
        let summary = LidPerf.summarize(frames, refresh: refresh, gpu: [])
        XCTAssertEqual(summary.stalls, 0)
        XCTAssertNil(LidPerf.summarize(Array(frames.prefix(30)), refresh: refresh, gpu: []).velocityCV)
    }

    func testRefreshPeriodIsTheMedianTickSpacing() {
        let ticks = (0..<20).map { Double($0) / 120 } + [10]
        XCTAssertEqual(LidPerf.refreshPeriod(ticks), 1.0 / 120, accuracy: 1e-9)
        XCTAssertEqual(LidPerf.refreshPeriod([]), 1.0 / 60, accuracy: 1e-9)
    }

    /// Off (the default), a session runs no heartbeat; on, it runs only while the session does.
    func testHeartbeatRunsOnlyWithLidPerfDuringASession() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        let source = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 16, height: 16))
        let wasEnabled = LidPerf.isEnabled
        defer { LidPerf.isEnabled = wasEnabled }
        for enabled in [false, true] {
            LidPerf.isEnabled = enabled
            let surface = LidSurface(renderer: renderer, makeClock: { _ in SilentClock() })
            surface.begin(source: source, display: CGMainDisplayID()) {
                LidMotionSnapshot(effect: .fade, progressAt: { _ in 0.5 }, blur: false, active: true)
            }
            XCTAssertEqual(LidPerfHeartbeat.shared.isRunning, enabled)
            let ended = expectation(description: "ended")
            surface.end { _ in ended.fulfill() }
            wait(for: [ended], timeout: 3)
            XCTAssertFalse(LidPerfHeartbeat.shared.isRunning)
        }
    }
}

/// A clock that never ticks (the end completes through the wall-clock fallback).
private final class SilentClock: LidDisplayClock, @unchecked Sendable {
    func start(on display: CGDirectDisplayID, _ tick: @escaping (CFTimeInterval) -> Void) {}
    func stop() {}
}
