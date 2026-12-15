import AppKit
import AVFoundation
import Metal
import XCTest
import LidRender
import TesseractCore
@testable import Wallpaper

/// The controller's lid routing with an injected environment: which source a session gets, and
/// what happens when the effect ends while the system wallpaper is still loading.
@MainActor
final class WallpaperControllerLidTests: XCTestCase {
    private var root: URL!
    private var controller: WallpaperController?

    override func setUpWithError() throws {
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("no screen") }
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        root = FileManager.default.temporaryDirectory.appendingPathComponent("tesseract-lid-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        controller?.stop()
        controller = nil
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    func testVideoWindowGetsTheVideoSource() throws {
        let (controller, calls) = try makeController(withVideo: true)
        controller.setLid(Self.state)
        XCTAssertEqual(calls.video, 1, "the built-in screen shows a video: its frames are the source")
        XCTAssertEqual(calls.videoSize, CGSize(width: 1920, height: 1080),
                       "with the library's size, for the drawable's scale before the item knows its own")
        let player = AVPlayer()
        XCTAssertEqual(VideoFrameSource(player: player, knownSize: CGSize(width: 2560, height: 1440)).shownPixelSize,
                       CGSize(width: 2560, height: 1440), "no item yet: the library's size")
        XCTAssertNil(VideoFrameSource(player: player).shownPixelSize)
        XCTAssertEqual(calls.still, 0)
        XCTAssertEqual(calls.urlAsked, 0, "the system wallpaper isn't even looked up")
        XCTAssertTrue(controller.lidStatus.running)
        XCTAssertEqual(controller.lidStatus.playerVisible, true, "drawn over the (visible) player")
        XCTAssertTrue(controller.lidOverridesPauseRules, "the built-in player plays during a session")
        controller.setLid(nil)
        XCTAssertTrue(controller.lidStatus.running, "the surface clears before it is removed")
        XCTAssertTrue(controller.lidOverridesPauseRules, "the override lasts until the session is removed")
        spin(until: { !controller.lidStatus.running })
        XCTAssertFalse(controller.lidStatus.running)
        XCTAssertFalse(controller.lidOverridesPauseRules, "the rules apply again once it is removed")
        XCTAssertEqual(calls.video, 1)
    }

    func testNoVideoGetsTheStillInItsOwnWindow() throws {
        let (controller, calls) = try makeController(withVideo: false)
        calls.gate.signal()
        controller.setLid(Self.state)
        XCTAssertEqual(calls.urlAsked, 1)
        XCTAssertFalse(controller.lidStatus.running, "nothing until the still has loaded")
        spin(until: { controller.lidStatus.running })
        XCTAssertEqual(calls.still, 1)
        XCTAssertEqual(calls.video, 0)
        XCTAssertNil(controller.lidStatus.playerVisible, "the still's host window has no player")
        controller.setLid(nil)
        spin(until: { !controller.lidStatus.running })
        XCTAssertFalse(controller.lidStatus.running)
        // Nothing builds the still ahead here (lid effects off, a demo, Whole desktop's
        // fallback): it isn't kept once the session has gone.
        XCTAssertNil(controller.cachedLidStillOrigin, "a still built on demand is released after its session")
        calls.gate.signal()
        controller.setLid(Self.state)
        spin(until: { controller.lidStatus.running })
        XCTAssertEqual(calls.still, 2, "decoded again for the next session")
        controller.setLid(nil)
        spin(until: { !controller.lidStatus.running })
        XCTAssertNil(controller.cachedLidStillOrigin)
    }

    /// Built ahead (lid effects on, Wallpaper only), the system still is kept across sessions,
    /// and a quick close and open while it decodes doesn't throw the decode away.
    func testPreparedStillSurvivesAQuickCloseAndOpenAndIsKept() throws {
        let (controller, calls) = try makeController(withVideo: false)
        controller.warmUpLid(prepareStill: true)
        XCTAssertGreaterThan(calls.urlAsked, 0, "the prepare-ahead load has started")
        XCTAssertNil(controller.cachedLidStillOrigin)
        // The lid closes and opens again while the still decodes.
        controller.setLid(Self.state)
        controller.setLid(nil)
        calls.gate.signal()
        spin(until: { controller.cachedLidStillOrigin != nil })
        guard case .system? = controller.cachedLidStillOrigin else {
            return XCTFail("the prepared still is kept after the quick close and open")
        }
        XCTAssertEqual(calls.still, 1)
        XCTAssertFalse(controller.lidStatus.running, "no session: the lid is open")
        // The next close starts at once from it, and it is still kept afterwards.
        controller.setLid(Self.state)
        XCTAssertTrue(controller.lidStatus.running, "started at once from the prepared still")
        controller.setLid(nil)
        spin(until: { !controller.lidStatus.running })
        XCTAssertNotNil(controller.cachedLidStillOrigin, "kept for the next session")
        controller.setLid(Self.state)
        XCTAssertTrue(controller.lidStatus.running)
        XCTAssertEqual(calls.still, 1, "no second decode or upload")
        controller.setLid(nil)
        spin(until: { !controller.lidStatus.running })
    }

    func testEndingWhileTheStillLoadsMakesNothing() throws {
        let (controller, calls) = try makeController(withVideo: false)
        controller.setLid(Self.state)
        XCTAssertEqual(calls.urlAsked, 1)
        controller.setLid(nil)
        calls.gate.signal()   // the decode finishes after the effect has ended
        spin(0.3)
        XCTAssertEqual(calls.still, 0, "a stale load makes no source")
        XCTAssertFalse(controller.lidStatus.running, "and no session")
        // The next session loads again.
        calls.gate.signal()
        controller.setLid(Self.state)
        XCTAssertEqual(calls.urlAsked, 2)
        spin(until: { controller.lidStatus.running })
        XCTAssertEqual(calls.still, 1)
        controller.setLid(nil)
        spin(until: { !controller.lidStatus.running })
    }

    // MARK: - Helpers

    private static let state = WallpaperLidState(motion: {
        LidMotionSnapshot(effect: .duo, progressAt: { _ in 0.3 }, blur: true, active: true)
    })

    private func makeController(withVideo: Bool) throws -> (WallpaperController, Calls) {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let key = WallpaperController.screenKey(screen)
        let id = UUID()
        if withVideo {
            // An empty file is enough: the window and the player are made, nothing has to play.
            FileManager.default.createFile(atPath: root.appendingPathComponent("v.mov").path, contents: Data())
            let item = VideoItem(id: id, name: "v", fileName: "v.mov", thumbnailName: "v.jpg", pixelWidth: 1920,
                                 pixelHeight: 1080, duration: 1, addedAt: Date())
            try JSONEncoder().encode([item]).write(to: root.appendingPathComponent("library.json"))
        }
        let library = VideoLibrary(root: root)
        let controller = WallpaperController(library: library)
        self.controller = controller
        let calls = Calls()
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let image = try Self.makeImage()
        controller.lidEnvironment = WallpaperLidEnvironment(
            builtInScreen: { screen },
            desktopImageURL: { _ in
                calls.urlAsked += 1
                return URL(fileURLWithPath: "/nonexistent/wallpaper.heic")
            },
            loadImage: { _, _ in
                calls.gate.wait()
                return image
            },
            makeVideoSource: { _, _, size in
                calls.video += 1
                calls.videoSize = size
                return try! FakeLidSource(device: device)
            },
            makeStillSource: { _, _ in
                calls.still += 1
                return try? FakeLidSource(device: device)
            },
            makeSurface: { LidSurface(renderer: $0, makeClock: { _ in ManualClock() }) })
        var settings = TesseractSettings()
        settings.wallpaperEnabled = withVideo
        if withVideo {
            settings.assignment.usePerScreen = true
            settings.assignment.perScreen[key] = id
        }
        controller.apply(settings)
        return (controller, calls)
    }

    private static func makeImage() throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func spin(until done: () -> Bool, timeout: TimeInterval = 3) {
        let deadline = Date().addingTimeInterval(timeout)
        while !done(), Date() < deadline { spin(0.02) }
    }
}

private final class Calls: @unchecked Sendable {
    var video = 0
    var videoSize: CGSize?
    var still = 0
    var urlAsked = 0
    let gate = DispatchSemaphore(value: 0)
}
