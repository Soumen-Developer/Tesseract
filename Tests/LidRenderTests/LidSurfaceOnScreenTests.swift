import AppKit
import Metal
import XCTest
@testable import LidRender
import TesseractCore

/// The surface on a real screen with the real display clock: the first-frame callback and the
/// end completion that waits for the p = 0 frame's presentation. Opt-in, because it puts a small
/// window on screen: `TESSERACT_ONSCREEN_TESTS=1 swift test --filter LidSurfaceOnScreenTests`.
@MainActor
final class LidSurfaceOnScreenTests: XCTestCase {
    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["TESSERACT_ONSCREEN_TESTS"] == "1" else {
            throw XCTSkip("on-screen test; set TESSERACT_ONSCREEN_TESTS=1 to run it")
        }
    }

    func testPresentsFramesAndEndsAfterTheLastFrame() throws {
        try runSession(name: "factory clock", makeClock: LidDisplayClocks.make(for:))
    }

    func testCVDisplayLinkClockPresentsFramesAndEnds() throws {
        try runSession(name: "CVDisplayLink") { _ in CVDisplayLinkClock() }
    }

    private func runSession(name: String, makeClock: @escaping (CAMetalLayer) -> LidDisplayClock) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let screen = try XCTUnwrap(NSScreen.main)
        let displayID = try XCTUnwrap(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID)
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let surface = LidSurface(renderer: renderer, makeClock: makeClock)
        let frame = NSRect(x: screen.frame.minX + 80, y: screen.frame.minY + 80, width: 320, height: 200)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = LidSurfaceView(surface: surface, frame: NSRect(origin: .zero, size: frame.size))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        let picture = try LidFrameDump.makeTestPicture(device: device, width: 640, height: 400)
        let firstFrame = expectation(description: "first frame presented")
        surface.onFirstFramePresented = { firstFrame.fulfill() }
        let start = CACurrentMediaTime()
        surface.begin(source: LidTextureFrameSource(texture: picture), display: displayID) {
            LidMotionSnapshot(effect: .duo, progressAt: { t in min(1, max(0, (t - start) / 2)) },
                              blur: true, active: true)
        }
        wait(for: [firstFrame], timeout: 2)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let moving = surface.stats
        XCTAssertGreaterThan(moving.drawnFrames, 15, "\(name): about one frame per refresh while moving")
        XCTAssertGreaterThan(moving.presentedFrames, 10, "\(name): frames reach the glass")

        let ended = expectation(description: "ended")
        let endStart = CACurrentMediaTime()
        surface.end { finished in
            XCTAssertTrue(finished)
            ended.fulfill()
        }
        wait(for: [ended], timeout: 2)
        let took = CACurrentMediaTime() - endStart
        XCTAssertEqual(surface.stats.lastProgress, 0, "\(name): the last frame drawn is p = 0")
        // The ramp, then the p = 0 frame's presentation (a frame or two), well before the 0.1 s
        // presentation fallback and the wall-clock fallback.
        let ramp = LidSurface.clearDuration * (moving.lastProgress ?? 0)
        XCTAssertLessThan(took, ramp + 0.09, "\(name): completed by the presented p = 0 frame")
        XCTAssertFalse(surface.isRunning)
    }
}
