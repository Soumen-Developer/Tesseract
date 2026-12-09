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
        // Duo with blur at p = 0.5 samples the pyramid everywhere above the hinge.
        let motion: @Sendable () -> LidMotionSnapshot = {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in 0.5 }, blur: true, active: true)
        }
        surface.begin(source: red, display: CGMainDisplayID(), motion: motion)
        clock.tick(at: CACurrentMediaTime())
        spin(0.2)
        XCTAssertGreaterThan(centre.count == 4 ? Int(centre[2]) : 0, 100, "source A is red: \(centre)")
        XCTAssertLessThan(centre.count == 4 ? Int(centre[0]) : 255, 20)

        centre = []
        surface.begin(source: blue, display: CGMainDisplayID(), motion: motion)
        clock.tick(at: CACurrentMediaTime() + 0.016)
        spin(0.2)
        XCTAssertEqual(surface.stats.drawnFrames, 2)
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
            LidMotionSnapshot(effect: .duo, stateAt: { t in
                asked.append(t)
                return LidVisualState(progress: 0.4, defocus: 0.2)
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
        // Fade at p = 0.05: opaque, 95 % of the source.
        surface.begin(source: source, display: CGMainDisplayID()) {
            LidMotionSnapshot(effect: .fade, progressAt: { _ in 0.05 }, blur: false, active: true)
        }
        clock.tick(at: CACurrentMediaTime())
        spin(0.2)
        XCTAssertEqual(left.count, 4)
        XCTAssertGreaterThan(left.count == 4 ? Int(left[1]) : 0, 200, "the left edge shows the middle (green): \(left)")
        XCTAssertLessThan(left.count == 4 ? Int(left[2]) : 255, 20, "no red from the cropped-off left: \(left)")
        let ended = expectation(description: "ended")
        surface.end { _ in ended.fulfill() }
        wait(for: [ended], timeout: 3)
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

/// A clock that ticks only when the test says so, on a background thread (never main).
private final class ManualClock: LidDisplayClock, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((CFTimeInterval) -> Void)?
    private(set) var stopCount = 0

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
