import AppKit
import AVFoundation
import Metal
import XCTest
import LidRender
import TesseractCore
@testable import Wallpaper

/// The built-in screen's wallpaper window during a lid session, with an injected surface (a
/// clock that ticks only when told) and an injected source.
///
/// The player layer is never hidden: the surface is transparent at rest and premultiplied with
/// alpha `smoothstep(0, 0.05, p)`, so the playing video must stay underneath while it fades in
/// and out (hiding it after the first frame would show black through the transparent surface).
@MainActor
final class WallpaperLidSessionTests: XCTestCase {
    func testSurfaceSitsAboveThePlayerWhichStaysVisibleThroughTheSession() throws {
        let (window, session, source, clock) = try makeSession()
        defer { window.tearDown() }
        XCTAssertNil(window.lidSurfaceView, "no surface before the session")

        session.begin(motion: Self.motion(0.5))
        XCTAssertEqual(source.starts, 1, "the source starts with the session")
        XCTAssertTrue(window.lidSurfaceView === session.view)
        XCTAssertTrue(window.contentView?.subviews.last === session.view, "the surface is the top view")
        XCTAssertTrue(window.isPlayerLayerVisible)

        clock.tick(at: CACurrentMediaTime())
        XCTAssertEqual(session.surface.stats.drawnFrames, 1)
        // The first frame reaching the glass changes nothing underneath.
        session.surface.onFirstFramePresented?()
        XCTAssertTrue(window.isPlayerLayerVisible, "the player stays visible once the surface draws")

        let removed = expectation(description: "removed")
        session.onRemoved = { _ in removed.fulfill() }
        session.end()
        XCTAssertTrue(window.lidSurfaceView === session.view, "the surface stays up while it clears")
        XCTAssertTrue(window.isPlayerLayerVisible)
        wait(for: [removed], timeout: 3)
        XCTAssertNil(window.lidSurfaceView, "the surface is removed once its clear has ended")
        XCTAssertFalse(session.surface.isRunning, "its clock is stopped")
        XCTAssertEqual(source.stops, 1, "the source (video output) is released after the clear")
        XCTAssertTrue(window.isPlayerLayerVisible, "back to plain playback")
    }

    func testBeginDuringTheClearKeepsTheSurface() throws {
        let (window, session, source, clock) = try makeSession()
        defer { window.tearDown() }
        var removedCount = 0
        session.onRemoved = { _ in removedCount += 1 }
        session.begin(motion: Self.motion(0.5))
        clock.tick(at: CACurrentMediaTime())
        session.end()
        session.begin(motion: Self.motion(0.6))
        spin(1)
        XCTAssertEqual(removedCount, 0, "a begin during the clear cancels it")
        XCTAssertTrue(window.lidSurfaceView === session.view)
        XCTAssertEqual(source.starts, 1, "the source keeps running")
        XCTAssertEqual(source.stops, 0)
        XCTAssertTrue(session.surface.isRunning)
        session.tearDownNow()
    }

    func testTearDownNowRemovesEverythingAtOnce() throws {
        let (window, session, source, clock) = try makeSession()
        defer { window.tearDown() }
        session.begin(motion: Self.motion(0.5))
        clock.tick(at: CACurrentMediaTime())
        session.tearDownNow()
        XCTAssertNil(window.lidSurfaceView)
        XCTAssertEqual(source.stops, 1)
        XCTAssertTrue(window.isPlayerLayerVisible)
        spin(1)
        XCTAssertFalse(session.surface.isRunning, "the surface's clock stops after its (short) clear")
    }

    // MARK: - Helpers

    private static func motion(_ p: Double) -> @Sendable () -> LidMotionSnapshot {
        { LidMotionSnapshot(effect: .duo, progressAt: { _ in p }, blur: true, active: true) }
    }

    private func makeSession() throws -> (WallpaperWindow, WallpaperLidSession, FakeLidSource, ManualClock) {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        // No window server or no screen (a headless runner): nothing to host a window on.
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { throw XCTSkip("no screen") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let clock = ManualClock()
        let surface = LidSurface(renderer: renderer, makeClock: { _ in clock })
        let window = WallpaperWindow(screen: screen, player: AVPlayer(), fit: .fill)
        let source = try FakeLidSource(device: device)
        let session = WallpaperLidSession(window: window, screenKey: "test", displayID: CGMainDisplayID(),
                                          surface: surface, source: source, ownsWindow: false)
        return (window, session, source, clock)
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

/// A solid texture source that counts its starts and stops.
final class FakeLidSource: WallpaperLidSource, @unchecked Sendable {
    private let inner: LidTextureFrameSource
    private(set) var starts = 0
    private(set) var stops = 0
    let kind = "fake"

    init(device: MTLDevice) throws {
        inner = try XCTUnwrap(LidTextureFrameSource.solid(device: device, width: 16, height: 16))
    }

    func start() { starts += 1 }
    func stop() { stops += 1 }
    var hasNewFrame: Bool { inner.hasNewFrame }
    func frame(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> LidSourceFrame? {
        inner.frame(forHostTime: t, cache: cache)
    }
}

/// A display clock that ticks only when the test says so, on a background thread.
final class ManualClock: LidDisplayClock, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((CFTimeInterval) -> Void)?

    func start(on display: CGDirectDisplayID, _ tick: @escaping (CFTimeInterval) -> Void) {
        lock.lock()
        handler = tick
        lock.unlock()
    }

    func stop() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    func tick(at t: CFTimeInterval) {
        lock.lock()
        let handler = self.handler
        lock.unlock()
        guard let handler else { return }
        let done = DispatchSemaphore(value: 0)
        Thread {
            handler(t)
            done.signal()
        }.start()
        done.wait()
    }
}
