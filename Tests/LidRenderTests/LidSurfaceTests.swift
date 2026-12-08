import CoreGraphics
import Metal
import QuartzCore
import XCTest
@testable import LidRender
import TesseractCore

/// A clock that ticks on its own thread every millisecond until stopped. `stop()` is synchronous:
/// it returns only once no tick is running, like the real clocks.
private final class FakeClock: LidDisplayClock, @unchecked Sendable {
    private let lock = NSLock()
    private let tickLock = NSRecursiveLock()
    private var running = false
    private var tickHandler: ((CFTimeInterval) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private var ticks = 0

    var tickCount: Int { lock.lock(); defer { lock.unlock() }; return ticks }
    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    func start(on display: CGDirectDisplayID, _ tick: @escaping (CFTimeInterval) -> Void) {
        lock.lock()
        running = true
        tickHandler = tick
        startCount += 1
        lock.unlock()
        let thread = Thread { [weak self] in
            while let self, self.fire() { usleep(1000) }
        }
        thread.start()
    }

    private func fire() -> Bool {
        tickLock.lock()
        defer { tickLock.unlock() }
        lock.lock()
        let handler = running ? tickHandler : nil
        if handler != nil { ticks += 1 }
        lock.unlock()
        guard let handler else { return false }
        XCTAssertFalse(Thread.isMainThread, "ticks never run on main")
        handler(CACurrentMediaTime() + 1.0 / 60)
        return true
    }

    func stop() {
        lock.lock()
        if running { stopCount += 1 }
        running = false
        tickHandler = nil
        lock.unlock()
        // Wait for a tick in flight.
        tickLock.lock()
        tickLock.unlock()
    }
}

final class LidSurfaceTests: XCTestCase {
    func testClockStopsOnEnd() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let clock = FakeClock()
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        surface.layer.drawableSize = CGSize(width: 64, height: 64)
        let source = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 64, height: 64))

        let progress = 0.5
        surface.begin(source: source, display: CGMainDisplayID()) {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in progress }, blur: true, active: true)
        }
        XCTAssertEqual(clock.startCount, 1)
        // Let it tick (and draw) for a while.
        let ticking = expectation(description: "ticking")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { ticking.fulfill() }
        wait(for: [ticking], timeout: 2)
        XCTAssertGreaterThan(clock.tickCount, 5)
        XCTAssertGreaterThan(surface.stats.drawnFrames, 0, "the first tick draws")

        let ended = expectation(description: "ended")
        var ticksAtCompletion = -1
        surface.end {
            XCTAssertTrue(Thread.isMainThread)
            ticksAtCompletion = clock.tickCount
            ended.fulfill()
        }
        wait(for: [ended], timeout: 3)
        XCTAssertFalse(clock.isRunning, "the clock is stopped before the completion runs")
        XCTAssertEqual(clock.stopCount, 1)
        XCTAssertEqual(surface.stats.lastProgress, 0, "the last frame is at p = 0")

        let after = expectation(description: "after")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { after.fulfill() }
        wait(for: [after], timeout: 2)
        XCTAssertEqual(clock.tickCount, ticksAtCompletion, "no ticks after the completion")

        // A second end completes at once, and stop stays idempotent.
        let again = expectation(description: "again")
        surface.end { again.fulfill() }
        wait(for: [again], timeout: 1)
        clock.stop()
        XCTAssertEqual(clock.stopCount, 1)
    }

    func testDrawsOnlyWhenProgressOrFrameChanges() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let clock = FakeClock()
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        surface.layer.drawableSize = CGSize(width: 16, height: 16)
        let source = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 16, height: 16))

        // Progress that never changes: one draw for the first frame, then nothing.
        surface.begin(source: source, display: CGMainDisplayID()) {
            LidMotionSnapshot(effect: .fade, progressAt: { _ in 0.3 }, blur: false, active: true)
        }
        let ticking = expectation(description: "ticking")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { ticking.fulfill() }
        wait(for: [ticking], timeout: 2)
        XCTAssertGreaterThan(clock.tickCount, 20)
        XCTAssertEqual(surface.stats.drawnFrames, 1, "an unchanged progress and no new frame draw nothing")

        let ended = expectation(description: "ended")
        surface.end { ended.fulfill() }
        wait(for: [ended], timeout: 3)
    }
}
