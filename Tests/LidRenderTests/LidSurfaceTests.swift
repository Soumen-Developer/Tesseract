import CoreGraphics
import CoreVideo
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
        surface.end { finished in
            XCTAssertTrue(finished)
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
        surface.end { finished in
            XCTAssertTrue(finished)
            again.fulfill()
        }
        wait(for: [again], timeout: 1)
        clock.stop()
        XCTAssertEqual(clock.stopCount, 1)
    }

    /// A clock that doesn't pace drawables (`CVDisplayLink`, macOS 13) gets the layer's 1 s
    /// `nextDrawable` timeout, so a tick can't wait forever and `stop()` (on main) can't hang on
    /// it; `CAMetalDisplayLink`, which hands out its own drawables, leaves it off.
    func testUnpacedClockBoundsTheDrawableWait() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let source = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 16, height: 16))
        for paced in [false, true] {
            let clock = ManualClock()
            clock.paces = paced
            let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
            surface.layer.drawableSize = CGSize(width: 16, height: 16)
            surface.begin(source: source, display: CGMainDisplayID()) {
                LidMotionSnapshot(effect: .fade, progressAt: { _ in 0.5 }, blur: false, active: true)
            }
            XCTAssertEqual(surface.layer.allowsNextDrawableTimeout, !paced)
            let ended = expectation(description: "ended")
            surface.end { _ in ended.fulfill() }
            wait(for: [ended], timeout: 3)
        }
        let cv = CVDisplayLinkClock()
        XCTAssertFalse(cv.pacesDrawables)
        XCTAssertLessThanOrEqual(CVDisplayLinkClock.stopWaitLimit, 2)
    }

    /// If `stop()` returns while a tick is still drawing (`CVDisplayLinkClock`'s 2 s backstop ran
    /// out; `ManualClock.stop()` never waits), the session's scratch and fitter are freed by that
    /// tick when it is done, not by main under it.
    func testEndDuringAStuckTickLeavesTheReleaseToTheTick() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let clock = ManualClock()
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        surface.layer.drawableSize = CGSize(width: 32, height: 32)
        let source = try BlockingSource(device: device)
        surface.begin(source: source, display: CGMainDisplayID()) {
            LidMotionSnapshot(effect: .warp, progressAt: { _ in 0.5 }, blur: true, active: true)
        }
        // A tick that gets stuck reading the source (in place of any block over 2 s).
        source.block()
        let tickDone = expectation(description: "the stuck tick finished")
        DispatchQueue.global().async {
            clock.tick(at: CACurrentMediaTime() + 1.0 / 60)
            tickDone.fulfill()
        }
        XCTAssertEqual(source.entered.wait(timeout: .now() + 2), .success, "the tick is inside the source")
        let ended = expectation(description: "ended")
        surface.end { finished in
            XCTAssertTrue(finished)
            ended.fulfill()
        }
        // No frame was drawn, so the clear's fallback ends it while the tick is still stuck.
        wait(for: [ended], timeout: 3)
        XCTAssertEqual(clock.stopCount, 1)
        XCTAssertEqual(surface.stats.releasesDeferredToTick, 1, "main left the scratch to the tick")
        source.unblock()
        wait(for: [tickDone], timeout: 3)
        XCTAssertGreaterThan(surface.stats.drawnFrames, 0, "the tick drew with its scratch intact")

        // A normal end (no tick running) frees them on main as before.
        surface.begin(source: source, display: CGMainDisplayID()) {
            LidMotionSnapshot(effect: .warp, progressAt: { _ in 0.5 }, blur: true, active: true)
        }
        clock.tick(at: CACurrentMediaTime() + 1.0 / 60)
        let endedAgain = expectation(description: "ended again")
        surface.end { _ in endedAgain.fulfill() }
        wait(for: [endedAgain], timeout: 3)
        XCTAssertEqual(surface.stats.releasesDeferredToTick, 0)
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
        surface.end { _ in ended.fulfill() }
        wait(for: [ended], timeout: 3)
    }

    func testBeginDuringClearCancelsItOnce() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let clock = FakeClock()
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        surface.layer.drawableSize = CGSize(width: 16, height: 16)
        let source = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 16, height: 16))
        let motion: @Sendable () -> LidMotionSnapshot = {
            LidMotionSnapshot(effect: .fade, progressAt: { _ in 0.8 }, blur: false, active: true)
        }
        surface.begin(source: source, display: CGMainDisplayID(), motion: motion)
        spin(0.05)
        XCTAssertEqual(surface.stats.lastProgress, 0.8)

        var results: [Bool] = []
        surface.end { results.append($0) }
        spin(0.02)  // mid-ramp (0.2 s for p = 0.8)
        surface.begin(source: source, display: CGMainDisplayID(), motion: motion)
        XCTAssertTrue(results.isEmpty, "never called from inside begin")
        spin(0.6)   // past the cancelled end's fallback (0.2 + 0.3 s)
        XCTAssertEqual(results, [false], "exactly once, with finished = false")
        XCTAssertTrue(surface.isRunning, "the session goes on")
        XCTAssertTrue(clock.isRunning)
        XCTAssertEqual(clock.startCount, 1, "the running clock is reused")

        let ended = expectation(description: "ended")
        surface.end { finished in
            results.append(finished)
            ended.fulfill()
        }
        wait(for: [ended], timeout: 3)
        spin(0.4)
        XCTAssertEqual(results, [false, true])
        XCTAssertFalse(clock.isRunning)
    }

    func testBeginAfterFinalFrameIsNotReentrant() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let clock = ManualClock()
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        surface.layer.drawableSize = CGSize(width: 16, height: 16)
        let source = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 16, height: 16))
        let motion: @Sendable () -> LidMotionSnapshot = {
            LidMotionSnapshot(effect: .fade, progressAt: { _ in 0.5 }, blur: false, active: true)
        }
        surface.begin(source: source, display: CGMainDisplayID(), motion: motion)
        clock.tick(at: CACurrentMediaTime())
        XCTAssertEqual(surface.stats.lastProgress, 0.5)

        var results: [Bool] = []
        surface.end { results.append($0) }
        // Far past the ramp: this tick draws the p = 0 frame and the end waits to complete.
        clock.tick(at: CACurrentMediaTime() + 10)
        XCTAssertEqual(surface.stats.lastProgress, 0)
        // Same main-queue turn: the completion is still pending when the next begin arrives.
        surface.begin(source: source, display: CGMainDisplayID(), motion: motion)
        XCTAssertTrue(results.isEmpty, "no completion runs inside begin")
        spin(0.5)
        XCTAssertEqual(results, [false], "the cancelled end completes once, asynchronously")
        XCTAssertTrue(surface.isRunning)
        XCTAssertEqual(clock.stopCount, 0)

        let ended = expectation(description: "ended")
        surface.end { finished in
            results.append(finished)
            ended.fulfill()
        }
        clock.tick(at: CACurrentMediaTime() + 20)
        wait(for: [ended], timeout: 3)
        XCTAssertEqual(results, [false, true])
        XCTAssertEqual(clock.stopCount, 1)
    }

    func testStalledClockStillEnds() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        let clock = ManualClock()  // never ticks unless told
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        let source = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 16, height: 16))
        surface.begin(source: source, display: CGMainDisplayID()) {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in 0.5 }, blur: true, active: true)
        }
        var results: [Bool] = []
        let start = CACurrentMediaTime()
        let ended = expectation(description: "ended")
        surface.end { finished in
            results.append(finished)
            ended.fulfill()
        }
        wait(for: [ended], timeout: 3)
        let took = CACurrentMediaTime() - start
        XCTAssertEqual(results, [true])
        XCTAssertGreaterThanOrEqual(took, LidSurface.endFallbackMargin - 0.02, "the wall-clock fallback ended it")
        XCTAssertEqual(clock.stopCount, 1)
        XCTAssertFalse(surface.isRunning)
        spin(0.3)
        XCTAssertEqual(results, [true], "exactly once")
    }

    func testReusedSessionWithNewSourceRebuildsThePyramid() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let clock = ManualClock()
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        surface.layer.framebufferOnly = false  // so the test can read the drawn frame back
        surface.layer.drawableSize = CGSize(width: 16, height: 16)
        // Same size, different colours, and the same frame identity: two independent sources
        // may number their frames alike.
        let red = try FixedIdentitySource(device: device, bgra: [0, 0, 255, 255])
        let blue = try FixedIdentitySource(device: device, bgra: [255, 0, 0, 255])
        var centre: [UInt8] = []
        surface.frameObserver = { commandBuffer, target in
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat, width: target.width,
                                                                      height: target.height, mipmapped: false)
            descriptor.storageMode = .shared
            guard let copy = device.makeTexture(descriptor: descriptor),
                  let blit = commandBuffer.makeBlitCommandEncoder() else { return }
            blit.copy(from: target, to: copy)
            blit.endEncoding()
            commandBuffer.addCompletedHandler { _ in
                var pixel = [UInt8](repeating: 0, count: 4)
                copy.getBytes(&pixel, bytesPerRow: copy.width * 4,
                              from: MTLRegionMake2D(copy.width / 2, copy.height / 2, 1, 1), mipmapLevel: 0)
                DispatchQueue.main.async { centre = pixel }
            }
        }
        // Duo with blur at p = 0.5 samples the pyramid everywhere above the hinge. A first frame
        // at p = 0 starts the fade at 0, so p = 0.5 is opaque.
        let progress = LockedValue(0)
        let motion: @Sendable () -> LidMotionSnapshot = {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in progress.value }, blur: true, active: true)
        }
        surface.begin(source: red, display: CGMainDisplayID(), motion: motion)
        clock.tick(at: CACurrentMediaTime())
        progress.value = 0.5
        clock.tick(at: CACurrentMediaTime() + 0.008)
        spin(0.2)
        XCTAssertGreaterThan(centre.count == 4 ? Int(centre[2]) : 0, 100, "source A is red: \(centre)")
        XCTAssertLessThan(centre.count == 4 ? Int(centre[0]) : 255, 20)

        centre = []
        surface.begin(source: blue, display: CGMainDisplayID(), motion: motion)
        clock.tick(at: CACurrentMediaTime() + 0.016)
        spin(0.2)
        XCTAssertEqual(surface.stats.drawnFrames, 3)
        XCTAssertGreaterThan(centre.count == 4 ? Int(centre[0]) : 0, 100, "the output follows source B: \(centre)")
        XCTAssertLessThan(centre.count == 4 ? Int(centre[2]) : 255, 20, "no stale pyramid from source A")

        let ended = expectation(description: "ended")
        surface.end { _ in ended.fulfill() }
        wait(for: [ended], timeout: 3)
    }

    func testDefocusPassesThroughAndTicksAreCounted() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let clock = ManualClock()
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        surface.layer.drawableSize = CGSize(width: 16, height: 16)
        let source = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 16, height: 16))
        surface.begin(source: source, display: CGMainDisplayID()) {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in 0.5 }, defocusAt: { _ in 0.3 }, blur: true, active: true)
        }
        let start = CACurrentMediaTime()
        clock.tick(at: start)
        XCTAssertEqual(surface.stats.lastDefocus ?? -1, 0.3, accuracy: 1e-6, "the snapshot's defocus is drawn")
        clock.tick(at: start + 0.016)
        clock.tick(at: start + 0.033)
        XCTAssertEqual(surface.stats.ticks, 3, "every tick counts, drawn or not")
        XCTAssertEqual(surface.stats.drawnFrames, 1)

        // The end ramp scales the defocus with the progress.
        surface.end { _ in }
        clock.tick(at: CACurrentMediaTime() + LidSurface.clearDuration * 0.5 * 0.5)
        let stats = surface.stats
        let p = try XCTUnwrap(stats.lastProgress)
        XCTAssertLessThan(p, 0.5)
        XCTAssertEqual(stats.lastDefocus ?? -1, 0.3 * p / 0.5, accuracy: 1e-3)
        spin(0.6)
        XCTAssertFalse(surface.isRunning)
    }

    func testNoDefocusMeansTheShaderFallback() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let clock = ManualClock()
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        surface.layer.drawableSize = CGSize(width: 16, height: 16)
        let source = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 16, height: 16))
        surface.begin(source: source, display: CGMainDisplayID()) {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in 0.5 }, blur: true, active: true)
        }
        clock.tick(at: CACurrentMediaTime())
        XCTAssertNil(surface.stats.lastDefocus)
        XCTAssertNil(surface.stats.lastTilt, "no tilt given: Ghost derives it from the progress")
        let ended = expectation(description: "ended")
        surface.end { _ in ended.fulfill() }
        wait(for: [ended], timeout: 3)
    }

    func testPyramidRebuildsAreCappedWhileTheSourceKeepsChanging() {
        // A new captured picture every refresh at 60 Hz: about every other refresh rebuilds.
        var lastBuild = -Double.infinity
        var rebuilds = 0, deferrals = 0
        for i in 0..<60 {
            let t = Double(i) / 60
            let plan = LidSurface.pyramidPlan(newPicture: true, sourceSwapped: false, readsPyramid: true,
                                              sinceLastBuild: t - lastBuild)
            if plan.rebuild { rebuilds += 1; lastBuild = t }
            if plan.deferred { deferrals += 1 }
        }
        XCTAssertEqual(rebuilds, 30, "30 Hz")
        XCTAssertEqual(deferrals, 30, "the frames in between reuse the last pyramid (and redraw next refresh)")
        // A new source always rebuilds; an unchanged picture never does; no pyramid, no deferral.
        XCTAssertEqual(LidSurface.pyramidPlan(newPicture: true, sourceSwapped: true, readsPyramid: true,
                                              sinceLastBuild: 0).rebuild, true)
        XCTAssertEqual(LidSurface.pyramidPlan(newPicture: false, sourceSwapped: false, readsPyramid: true,
                                              sinceLastBuild: 1).rebuild, false)
        let none = LidSurface.pyramidPlan(newPicture: true, sourceSwapped: false, readsPyramid: false, sinceLastBuild: 0)
        XCTAssertTrue(none.rebuild, "marked stale")
        XCTAssertFalse(none.deferred)
    }

    func testSnapshotIsReadAtTheTickTimeThroughStateAt() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let clock = ManualClock()
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        surface.layer.drawableSize = CGSize(width: 16, height: 16)
        let source = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 16, height: 16))
        let asked = AskedTimes()
        surface.begin(source: source, display: CGMainDisplayID()) {
            LidMotionSnapshot(effect: .ghost, stateAt: { t in
                asked.append(t)
                return LidVisualState(progress: 0.4, defocus: 0.2, tilt: 0.6, referenceAngle: 118)
            }, blur: true, active: true)
        }
        // The clock asks 50 ms ahead: the state is read at about now, once per tick.
        let presentation = CACurrentMediaTime() + 0.05
        clock.tick(at: presentation)
        XCTAssertEqual(asked.times.count, 1, "progress and defocus come from one read")
        XCTAssertEqual(asked.times.first ?? 0, presentation - 0.05, accuracy: 0.01)
        XCTAssertEqual(surface.stats.lead, 0.05, accuracy: 0.01)
        XCTAssertEqual(surface.stats.lastProgress, 0.4)
        XCTAssertEqual(surface.stats.lastDefocus ?? -1, 0.2, accuracy: 1e-9)
        XCTAssertEqual(surface.stats.lastTilt ?? -1, 0.6, accuracy: 1e-9, "tilt and reference come from the same read")
        XCTAssertEqual(surface.stats.lastReferenceAngle, 118)
        // The end ramp scales the tilt with the progress and holds the reference.
        surface.end { _ in }
        clock.tick(at: CACurrentMediaTime() + LidSurface.clearDuration * 0.4 * 0.5)
        let p = try XCTUnwrap(surface.stats.lastProgress)
        XCTAssertLessThan(p, 0.4)
        XCTAssertEqual(surface.stats.lastTilt ?? -1, 0.6 * p / 0.4, accuracy: 1e-3)
        XCTAssertEqual(surface.stats.lastReferenceAngle, 118)
        let ended = expectation(description: "ended")
        surface.end { _ in ended.fulfill() }
        wait(for: [ended], timeout: 3)
    }

    func testTextureSourcesNeverShareFrameIdentities() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let a = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 4, height: 4))
        let b = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 4, height: 4))
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        let c = try XCTUnwrap(cache)
        let first = try XCTUnwrap(a.frame(forHostTime: 0, cache: c)).identity
        let second = try XCTUnwrap(b.frame(forHostTime: 0, cache: c)).identity
        XCTAssertNotEqual(first, second)
    }

    func testPyramidRateCapCountsFromTheLastLevelZeroBuild() throws {
        // Extending the pyramid for a growing blur (same picture) is not a rebuild: a new picture
        // right after it must not wait for the rate cap, or the blur lags the source.
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let clock = ManualClock()
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        surface.layer.drawableSize = CGSize(width: 64, height: 64)
        let source = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 64, height: 64))
        let defocus = LockedValue(0.2)
        surface.begin(source: source, display: CGMainDisplayID()) {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in 0.5 }, defocusAt: { _ in defocus.value },
                              blur: true, active: true)
        }
        let start = CACurrentMediaTime()
        clock.tick(at: start)
        let first = surface.stats.pyramidLevelsEncoded
        XCTAssertGreaterThan(first, 0, "the first frame builds the pyramid")
        // More blur, same picture: only the missing levels are added.
        defocus.value = 1
        clock.tick(at: start + 0.040)
        XCTAssertGreaterThan(surface.stats.pyramidLevelsEncoded, first, "the extra levels are built")
        // A new picture 10 ms later, 50 ms after the last level-0 build: rebuilt now.
        let next = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 64, height: 64))
        source.replace(with: try XCTUnwrap(next.frame(forHostTime: 0, cache: try makeCache(device))).texture)
        clock.tick(at: start + 0.050)
        XCTAssertEqual(surface.stats.pyramidReuses, 0, "not deferred behind a level extension")
        let ended = expectation(description: "ended")
        surface.end { _ in ended.fulfill() }
        wait(for: [ended], timeout: 3)
    }

    func testFitPlanCropsOrLetterboxesLikeTheVideoGravity() {
        // 4K video on the 15" Air's panel (2940 × 1912).
        let fill = LidSourceFitter.plan(sourceWidth: 3840, sourceHeight: 2160, targetWidth: 2940, targetHeight: 1912,
                                        gravity: .aspectFill)
        XCTAssertEqual(fill?.canvasWidth, 3321)
        XCTAssertEqual(fill?.canvasHeight, 2160)
        XCTAssertEqual(fill?.sourceOrigin.x, 259)
        XCTAssertEqual(fill?.sourceOrigin.y, 0)
        XCTAssertEqual(fill?.copySize.width, 3321)
        XCTAssertEqual(fill?.destinationOrigin.x, 0)
        let fit = LidSourceFitter.plan(sourceWidth: 3840, sourceHeight: 2160, targetWidth: 2940, targetHeight: 1912,
                                       gravity: .aspectFit)
        XCTAssertEqual(fit?.canvasWidth, 3840)
        XCTAssertEqual(fit?.canvasHeight, 2497)
        XCTAssertEqual(fit?.copySize.height, 2160)
        XCTAssertEqual(fit?.destinationOrigin.y, 168)
        // A tall source fills by cropping top and bottom.
        let tall = LidSourceFitter.plan(sourceWidth: 1000, sourceHeight: 2000, targetWidth: 2000, targetHeight: 1000,
                                        gravity: .aspectFill)
        XCTAssertEqual(tall?.canvasWidth, 1000)
        XCTAssertEqual(tall?.canvasHeight, 500)
        XCTAssertEqual(tall?.sourceOrigin.y, 750)
        // Same aspect (the half-resolution capture), or stretch: used as it is.
        XCTAssertNil(LidSourceFitter.plan(sourceWidth: 1470, sourceHeight: 956, targetWidth: 2940, targetHeight: 1912,
                                          gravity: .aspectFill))
        XCTAssertNil(LidSourceFitter.plan(sourceWidth: 3840, sourceHeight: 2160, targetWidth: 2940, targetHeight: 1912,
                                          gravity: .stretch))
    }

    func testAspectFillSourceIsCroppedNotStretched() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let clock = ManualClock()
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        surface.layer.framebufferOnly = false
        surface.layer.drawableSize = CGSize(width: 32, height: 32)
        // 64 × 32: red | green (the middle 32 columns) | blue. Filling a square keeps only green.
        let source = try StripedSource(device: device, gravity: .aspectFill)
        var left: [UInt8] = []
        surface.frameObserver = { commandBuffer, target in
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat, width: target.width,
                                                                      height: target.height, mipmapped: false)
            descriptor.storageMode = .shared
            guard let copy = device.makeTexture(descriptor: descriptor),
                  let blit = commandBuffer.makeBlitCommandEncoder() else { return }
            blit.copy(from: target, to: copy)
            blit.endEncoding()
            commandBuffer.addCompletedHandler { _ in
                var pixel = [UInt8](repeating: 0, count: 4)
                copy.getBytes(&pixel, bytesPerRow: copy.width * 4, from: MTLRegionMake2D(1, 16, 1, 1), mipmapLevel: 0)
                DispatchQueue.main.async { left = pixel }
            }
        }
        // A first frame at p = 0 (the fade starts at 0), then fade at p = 0.2: opaque, 80 % of
        // the source.
        let progress = LockedValue(0)
        surface.begin(source: source, display: CGMainDisplayID()) {
            LidMotionSnapshot(effect: .fade, progressAt: { _ in progress.value }, blur: false, active: true)
        }
        clock.tick(at: CACurrentMediaTime())
        progress.value = 0.2
        clock.tick(at: CACurrentMediaTime() + 0.016)
        // The suite's first drawn frame: a cold, virtual GPU (CI) can take well over 0.2 s.
        spin(until: { left.count == 4 && left[1] > 180 }, timeout: 5)
        XCTAssertEqual(left.count, 4)
        XCTAssertGreaterThan(left.count == 4 ? Int(left[1]) : 0, 180, "the left edge shows the middle (green): \(left)")
        XCTAssertLessThan(left.count == 4 ? Int(left[2]) : 255, 20, "no red from the cropped-off left: \(left)")
        let ended = expectation(description: "ended")
        surface.end { _ in ended.fulfill() }
        wait(for: [ended], timeout: 3)
    }

    func testLateFirstFrameStillFadesInFromAlphaZero() throws {
        // The source has nothing for the first refreshes (a video output's first buffer arrives
        // about 95 ms late): by then p is 0.09, past the usual [0, 0.05] fade. The fade starts
        // from the progress of the first frame drawn instead, so nothing pops in.
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let clock = ManualClock()
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        surface.layer.framebufferOnly = false
        surface.layer.drawableSize = CGSize(width: 16, height: 16)
        let source = try LateSource(device: device)
        let progress = LockedValue(0.02)
        let alpha = LockedValue(-1)
        surface.frameObserver = { commandBuffer, target in
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat, width: target.width,
                                                                      height: target.height, mipmapped: false)
            descriptor.storageMode = .shared
            guard let copy = device.makeTexture(descriptor: descriptor),
                  let blit = commandBuffer.makeBlitCommandEncoder() else { return }
            blit.copy(from: target, to: copy)
            blit.endEncoding()
            commandBuffer.addCompletedHandler { _ in
                var pixel = [UInt8](repeating: 0, count: 4)
                copy.getBytes(&pixel, bytesPerRow: copy.width * 4, from: MTLRegionMake2D(8, 8, 1, 1), mipmapLevel: 0)
                alpha.value = Double(pixel[3])
            }
        }
        surface.begin(source: source, display: CGMainDisplayID()) {
            LidMotionSnapshot(effect: .fade, progressAt: { _ in progress.value }, blur: false, active: true)
        }
        let start = CACurrentMediaTime()
        clock.tick(at: start)
        progress.value = 0.06
        clock.tick(at: start + 0.016)
        XCTAssertEqual(surface.stats.drawnFrames, 0, "no frame from the source yet")
        // The first frame arrives at p = 0.09: drawn fully transparent.
        source.ready.value = 1
        progress.value = 0.09
        clock.tick(at: start + 0.033)
        spin(0.2)
        XCTAssertEqual(surface.stats.drawnFrames, 1)
        XCTAssertEqual(surface.stats.fadeStart ?? -1, 0.09, accuracy: 1e-6, "the fade starts at the first frame's progress")
        XCTAssertEqual(alpha.value, 0, "the first frame fades in from alpha 0, not at full opacity")
        // Half-way through its 0.05 fade, then past it.
        progress.value = 0.115
        clock.tick(at: start + 0.050)
        spin(0.2)
        XCTAssertGreaterThan(alpha.value, 64)
        XCTAssertLessThan(alpha.value, 192)
        progress.value = 0.2
        clock.tick(at: start + 0.066)
        spin(0.2)
        XCTAssertEqual(alpha.value, 255)
        let ended = expectation(description: "ended")
        surface.end { _ in ended.fulfill() }
        wait(for: [ended], timeout: 3)
    }

    func testRotatedSourcePlansFromItsDisplaySize() {
        // A portrait phone video: 1080 × 1920 buffers shown turned 90° (its preferred transform).
        let quarter = LidSourceGeometry(a: 0, b: 1, c: -1, d: 0)
        XCTAssertEqual(LidSourceFitter.displaySize(width: 1080, height: 1920, geometry: quarter).width, 1920)
        XCTAssertEqual(LidSourceFitter.displaySize(width: 1080, height: 1920, geometry: quarter).height, 1080)
        let rotated = LidSourceFitter.plan(sourceWidth: 1080, sourceHeight: 1920, geometry: quarter,
                                           targetWidth: 2940, targetHeight: 1912, gravity: .aspectFill)
        let landscape = LidSourceFitter.plan(sourceWidth: 1920, sourceHeight: 1080, targetWidth: 2940,
                                             targetHeight: 1912, gravity: .aspectFill)
        XCTAssertEqual(rotated?.canvasWidth, landscape?.canvasWidth)
        XCTAssertEqual(rotated?.canvasHeight, landscape?.canvasHeight)
        XCTAssertEqual(rotated?.sourceOrigin.x, landscape?.sourceOrigin.x)
        // Non-square pixels: 1440 × 1080 stored, shown 4:3 wider (pixel aspect 4/3) = 1920 × 1080.
        let anamorphic = LidSourceGeometry(pixelAspect: 4.0 / 3)
        XCTAssertEqual(LidSourceFitter.displaySize(width: 1440, height: 1080, geometry: anamorphic).width, 1920)
        XCTAssertEqual(LidSourceFitter.displaySize(width: 1440, height: 1080, geometry: anamorphic).height, 1080)
    }

    func testRotatedSourceIsTurnedBeforeDrawing() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        // 4 × 8 buffer: top half red, bottom half blue. Turned 90° clockwise it is 8 × 4 with the
        // top (red) on the right and the bottom (blue) on the left.
        let width = 4, height = 8
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        var bytes: [UInt8] = []
        for y in 0..<height { for _ in 0..<width { bytes += y < height / 2 ? [0, 0, 255, 255] : [255, 0, 0, 255] } }
        bytes.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: width * 4)
        }
        let frame = LidSourceFrame(texture: texture, keepAlive: texture, identity: 1, gravity: .aspectFill,
                                   geometry: LidSourceGeometry(a: 0, b: 1, c: -1, d: 0))
        let fitter = LidSourceFitter()
        let commandBuffer = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        let canvas = try XCTUnwrap(fitter.texture(for: frame, targetWidth: 16, targetHeight: 8,
                                                  commandBuffer: commandBuffer, renderer: renderer))
        XCTAssertEqual(canvas.width, 8)
        XCTAssertEqual(canvas.height, 4)
        let readable = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: canvas.pixelFormat, width: canvas.width,
                                                                height: canvas.height, mipmapped: false)
        readable.storageMode = .shared
        let copy = try XCTUnwrap(device.makeTexture(descriptor: readable))
        let blit = try XCTUnwrap(commandBuffer.makeBlitCommandEncoder())
        blit.copy(from: canvas, to: copy)
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            var p = [UInt8](repeating: 0, count: 4)
            copy.getBytes(&p, bytesPerRow: copy.width * 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
            return p
        }
        XCTAssertEqual(pixel(7, 1), [0, 0, 255, 255], "the buffer's top (red) is on the right")
        XCTAssertEqual(pixel(0, 2), [255, 0, 0, 255], "its bottom (blue) is on the left")
    }

    func testWarmUpBuildsTheFitPipeline() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        XCTAssertFalse(renderer.hasFitPipeline(pixelFormat: LidRenderer.pixelFormat))
        renderer.warmUp()
        try await renderer.prepare()
        XCTAssertTrue(renderer.hasFitPipeline(pixelFormat: LidRenderer.pixelFormat),
                      "a turned video's first frame finds the fit pipeline ready")
    }

    func testTurnedSourceWithoutAFitPipelineIsDrawnUnturned() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        renderer.fitPipelineUnavailableForTesting = true
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 4, height: 8,
                                                                  mipmapped: false)
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let frame = LidSourceFrame(texture: texture, keepAlive: texture, identity: 1, gravity: .aspectFill,
                                   geometry: LidSourceGeometry(a: 0, b: 1, c: -1, d: 0))
        let fitter = LidSourceFitter()
        // Unturned, 4 × 8 filling a 4 × 8 surface: the picture itself, never nil.
        var commandBuffer = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        let same = fitter.texture(for: frame, targetWidth: 4, targetHeight: 8, commandBuffer: commandBuffer,
                                  renderer: renderer)
        XCTAssertTrue(same === texture, "drawn as stored rather than not at all")
        // On a wide surface: the stored picture cropped (aspect fill), as if it weren't turned.
        commandBuffer = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        let cropped = try XCTUnwrap(fitter.texture(for: frame, targetWidth: 16, targetHeight: 8,
                                                   commandBuffer: commandBuffer, renderer: renderer))
        XCTAssertEqual(cropped.width, 4)
        XCTAssertEqual(cropped.height, 2)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        // Once the pipeline is back, the next frame is turned.
        renderer.fitPipelineUnavailableForTesting = false
        commandBuffer = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        let turned = try XCTUnwrap(fitter.texture(for: frame, targetWidth: 16, targetHeight: 8,
                                                  commandBuffer: commandBuffer, renderer: renderer))
        XCTAssertEqual(turned.width, 8)
        XCTAssertEqual(turned.height, 4)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
    }

    private func makeCache(_ device: MTLDevice) throws -> CVMetalTextureCache {
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        return try XCTUnwrap(cache)
    }

    /// Runs the main run loop for `seconds`.
    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// Runs the main run loop until `condition` holds or `timeout` passes.
    private func spin(until condition: () -> Bool, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { spin(0.01) }
    }
}

/// A solid 64×64 source whose every frame has identity 1.
private final class FixedIdentitySource: LidFrameSource, @unchecked Sendable {
    let texture: MTLTexture
    var hasNewFrame: Bool { true }

    init(device: MTLDevice, bgra: [UInt8]) throws {
        let size = 64
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: size,
                                                                  mipmapped: false)
        descriptor.storageMode = .shared
        texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let bytes = (0..<(size * size)).flatMap { _ in bgra }
        bytes.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: size * 4)
        }
    }

    func frame(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> LidSourceFrame? {
        LidSourceFrame(texture: texture, keepAlive: texture, identity: 1)
    }
}

/// A solid source whose `frame` waits, once `block()` is called, until `unblock()`.
private final class BlockingSource: LidFrameSource, @unchecked Sendable {
    let texture: MTLTexture
    let entered = DispatchSemaphore(value: 0)
    private let gate = DispatchSemaphore(value: 0)
    private let blocking = LockedValue(0)
    var hasNewFrame: Bool { true }

    init(device: MTLDevice) throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 32, height: 32,
                                                                  mipmapped: false)
        descriptor.storageMode = .shared
        texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
    }

    func block() { blocking.value = 1 }
    func unblock() { blocking.value = 0; gate.signal() }

    func frame(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> LidSourceFrame? {
        if blocking.value > 0 {
            entered.signal()
            gate.wait()
        }
        return LidSourceFrame(texture: texture, keepAlive: texture, identity: 1)
    }
}

/// A clock that ticks only when the test says so, on a background thread (never main).
private final class ManualClock: LidDisplayClock, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((CFTimeInterval) -> Void)?
    private(set) var stopCount = 0
    var paces = false
    var pacesDrawables: Bool { paces }

    func start(on display: CGDirectDisplayID, _ tick: @escaping (CFTimeInterval) -> Void) {
        lock.lock()
        handler = tick
        lock.unlock()
    }

    func stop() {
        lock.lock()
        if handler != nil { stopCount += 1 }
        handler = nil
        lock.unlock()
    }

    /// One tick at `t`, on its own thread (never main); returns when it is done.
    func tick(at t: CFTimeInterval) {
        lock.lock()
        let handler = self.handler
        lock.unlock()
        guard let handler else { return }
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            handler(t)
            done.signal()
        }
        thread.start()
        done.wait()
    }
}

private final class AskedTimes: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [CFTimeInterval] = []
    func append(_ t: CFTimeInterval) { lock.lock(); values.append(t); lock.unlock() }
    var times: [CFTimeInterval] { lock.lock(); defer { lock.unlock() }; return values }
}

private final class LockedValue: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Double
    init(_ value: Double) { stored = value }
    var value: Double {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

/// A 64 × 32 source: 16 red columns, 32 green, 16 blue, drawn with `gravity`.
private final class StripedSource: LidFrameSource, @unchecked Sendable {
    let texture: MTLTexture
    let gravity: LidSourceGravity
    var hasNewFrame: Bool { true }

    init(device: MTLDevice, gravity: LidSourceGravity) throws {
        self.gravity = gravity
        let width = 64, height = 32
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.storageMode = .shared
        texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        var bytes: [UInt8] = []
        for _ in 0..<height {
            for x in 0..<width {
                bytes += x < 16 ? [0, 0, 255, 255] : x < 48 ? [0, 255, 0, 255] : [255, 0, 0, 255]
            }
        }
        bytes.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: width * 4)
        }
    }

    func frame(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> LidSourceFrame? {
        LidSourceFrame(texture: texture, keepAlive: texture, identity: 1, gravity: gravity)
    }
}

/// A solid source with no frame until `ready` is set.
private final class LateSource: LidFrameSource, @unchecked Sendable {
    let texture: MTLTexture
    let ready = LockedValue(0)
    var hasNewFrame: Bool { ready.value > 0 }

    init(device: MTLDevice) throws {
        texture = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 16, height: 16)?
            .frame(forHostTime: 0, cache: try Self.cache(device))?.texture)
    }

    private static func cache(_ device: MTLDevice) throws -> CVMetalTextureCache {
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        return try XCTUnwrap(cache)
    }

    func frame(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> LidSourceFrame? {
        ready.value > 0 ? LidSourceFrame(texture: texture, keepAlive: texture, identity: 1) : nil
    }
}
