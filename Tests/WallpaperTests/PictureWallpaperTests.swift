import AppKit
import ImageIO
import Metal
import QuartzCore
import UniformTypeIdentifiers
import XCTest
import LidRender
import TesseractCore
@testable import Wallpaper

/// Static pictures: the options baked once into the shown image, gentle motion as a Core
/// Animation that follows the pause rules, and the picture as the lid effect's source.
@MainActor
final class PictureWallpaperTests: XCTestCase {
    private var root: URL!
    private var controller: WallpaperController?
    private var windows: [WallpaperWindow] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("tesseract-pic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        controller?.stop()
        controller = nil
        for window in windows { window.tearDown() }
        windows.removeAll()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: - Baking

    func testPicturePreparedImageAppliesDimAndTint() throws {
        let gray = try Self.solid(width: 8, height: 8, red: 0.5, green: 0.5, blue: 0.5)
        // No options: the picture is used as it is (nothing to bake).
        let plain = try XCTUnwrap(PictureCompositor.render(gray, options: PictureOptions(), width: 8, height: 8))
        XCTAssertEqual(try Self.pixel(plain, x: 4, y: 4).prefix(3), [128, 128, 128])

        var options = PictureOptions()
        options.dim = 0.5
        options.tint = RGBColor(red: 1, green: 0, blue: 0)
        options.tintStrength = 0.5
        let baked = try XCTUnwrap(PictureCompositor.render(gray, options: options, width: 8, height: 8))
        XCTAssertEqual(baked.width, 8)
        XCTAssertEqual(baked.height, 8)
        // (0.5 · (1 − 0.5) + tint · 0.5) · (1 − dim): red 0.375 → 96, green and blue 0.125 → 32.
        let p = try Self.pixel(baked, x: 4, y: 4)
        XCTAssertEqual(Double(p[0]), 96, accuracy: 3, "red \(p)")
        XCTAssertEqual(Double(p[1]), 32, accuracy: 3, "green \(p)")
        XCTAssertEqual(Double(p[2]), 32, accuracy: 3, "blue \(p)")
        XCTAssertEqual(p[3], 255, "opaque")

        // Dim alone halves every channel.
        var dimOnly = PictureOptions()
        dimOnly.dim = 0.5
        let dimmed = try Self.pixel(try XCTUnwrap(PictureCompositor.render(gray, options: dimOnly, width: 8, height: 8)),
                                    x: 1, y: 1)
        XCTAssertEqual(Double(dimmed[0]), 64, accuracy: 3)
        XCTAssertEqual(Double(dimmed[2]), 64, accuracy: 3)
    }

    func testPicturePlacementFitAndFill() throws {
        // A 2:1 red picture on a 16 × 16 canvas.
        let red = try Self.solid(width: 32, height: 16, red: 1, green: 0, blue: 0)
        var fit = PictureOptions()
        fit.placement = .fit
        fit.backdrop = .black
        let fitted = try XCTUnwrap(PictureCompositor.render(red, options: fit, width: 16, height: 16))
        XCTAssertEqual(try Self.pixel(fitted, x: 8, y: 1).prefix(3), [0, 0, 0], "black bar above")
        XCTAssertEqual(try Self.pixel(fitted, x: 8, y: 14).prefix(3), [0, 0, 0], "black bar below")
        XCTAssertGreaterThan(try Self.pixel(fitted, x: 8, y: 8)[0], 240, "the picture in the middle")
        // Blurred fill: the bars show the picture (blurred), not black.
        fit.backdrop = .blurredFill
        let filledBars = try XCTUnwrap(PictureCompositor.render(red, options: fit, width: 16, height: 16))
        XCTAssertGreaterThan(try Self.pixel(filledBars, x: 8, y: 1)[0], 60, "a blurred copy fills the bars")
        // Fill covers everything.
        let filled = try XCTUnwrap(PictureCompositor.render(red, options: PictureOptions(), width: 16, height: 16))
        XCTAssertEqual(filled.width, 16)
        XCTAssertGreaterThan(try Self.pixel(filled, x: 8, y: 0)[0], 240)
    }

    // MARK: - Motion

    func testMotionPausesWithPauseRules() throws {
        guard let screen = NSScreen.screens.first else { throw XCTSkip("no screen") }
        // The window on its own: the animation is set up once and paused by speed, not removed.
        let window = WallpaperWindow(screen: screen, pictureMotion: .subtle)
        windows.append(window)
        window.setPicture(try Self.solid(width: 16, height: 10, red: 0.2, green: 0.4, blue: 0.6))
        let layer = try XCTUnwrap(window.motionLayer)
        let animation = try XCTUnwrap(layer.animation(forKey: WallpaperWindow.motionKey) as? CABasicAnimation)
        XCTAssertEqual(animation.duration, 45)
        XCTAssertTrue(animation.autoreverses)
        XCTAssertEqual(animation.repeatCount, .infinity)
        XCTAssertEqual(layer.speed, 1)
        window.setMotionPaused(true)
        XCTAssertEqual(layer.speed, 0, "paused on the render server, where it stopped")
        XCTAssertNotNil(layer.animation(forKey: WallpaperWindow.motionKey), "kept, so it resumes from there")
        window.setMotionPaused(false)
        XCTAssertEqual(layer.speed, 1)

        // Through the controller: a user pause (one of the pause rules) stops it; resuming restarts it.
        let (controller, id, _) = try makeController(motion: .medium)
        var settings = Self.settings(id: id, motion: .medium)
        settings.userPaused = true
        controller.apply(settings)
        let shown = try waitForPicture(controller)
        let motionLayer = try XCTUnwrap(shown.motionLayer)
        XCTAssertEqual((motionLayer.animation(forKey: WallpaperWindow.motionKey) as? CABasicAnimation)?.duration, 30)
        XCTAssertEqual(motionLayer.speed, 0)
        settings.userPaused = false
        settings.pause.whenCovered = false   // a test window may be covered by other windows
        controller.apply(settings)
        XCTAssertEqual(motionLayer.speed, 1)
        XCTAssertTrue(controller.isPlaying, "a shown picture counts as playing (the slideshow runs)")
    }

    func testStaticPictureHasNoAnimation() throws {
        let (controller, id, _) = try makeController(motion: .off)
        controller.apply(Self.settings(id: id, motion: .off))
        let window = try waitForPicture(controller)
        XCTAssertFalse(window.hasPlayer)
        XCTAssertNil(window.motionLayer?.animationKeys(), "motion off: no animation at all")
        XCTAssertEqual(window.pictureImage?.width, Int((window.frame.width * (window.screen?.backingScaleFactor ?? 1)).rounded()),
                       "baked once at the screen's pixel size")
    }

    // MARK: - Slideshow transitions

    func testNewPictureReplacesTheOldOnceReadyWithCrossfade() throws {
        let (controller, a, _) = try makeController(motion: .off)
        let b = try addPicture(red: 0.1, green: 0.2, blue: 0.9)
        let library = VideoLibrary(root: root)
        let second = WallpaperController(library: library)
        controller.stop()
        self.controller = second
        var settings = Self.settings(id: a, motion: .off)
        settings.pause.whenCovered = false
        second.apply(settings)
        let first = try waitForPicture(second)
        XCTAssertTrue(first.isVisible)

        // Crossfade: the old picture stays up underneath while the new one fades in, then goes.
        settings.assignment.allScreensVideoID = b
        settings.slideshow.transition = .crossfade
        second.apply(settings)
        let next = try waitForPicture(second)
        XCTAssertFalse(next === first)
        XCTAssertTrue(first.isVisible, "kept until the crossfade ends")
        spin(until: { !first.isVisible }, timeout: 3)
        XCTAssertFalse(first.isVisible, "removed after the 0.8 s crossfade")

        // A cut: the old one goes as soon as the new one is shown.
        settings.assignment.allScreensVideoID = a
        settings.slideshow.transition = .none
        second.apply(settings)
        let third = try waitForPicture(second)
        XCTAssertFalse(third === next)
        XCTAssertFalse(next.isVisible, "a cut removes the old window at once")
        XCTAssertNil(third.contentView?.layer?.animation(forKey: "tesseract.fade"))
    }

    func testSwappedInVideoWaitsForItsFirstFrame() throws {
        let (controller, a, _) = try makeController(motion: .off)
        var settings = Self.settings(id: a, motion: .off)
        settings.pause.whenCovered = false
        controller.apply(settings)
        let picture = try waitForPicture(controller)
        // A video whose file never yields a frame (empty): the picture stays up until the 1 s
        // timeout, then the video crossfades in over it.
        let videoID = UUID()
        FileManager.default.createFile(atPath: root.appendingPathComponent("v.mov").path, contents: Data())
        let libraryFile = root.appendingPathComponent("library.json")
        var items = try JSONDecoder().decode([VideoItem].self, from: Data(contentsOf: libraryFile))
        items.append(VideoItem(id: videoID, name: "v", fileName: "v.mov", thumbnailName: "v.jpg", pixelWidth: 1920,
                               pixelHeight: 1080, duration: 1, addedAt: Date()))
        try JSONEncoder().encode(items).write(to: libraryFile)
        let second = WallpaperController(library: VideoLibrary(root: root))
        controller.stop()
        self.controller = second
        second.apply(settings)
        let first = try waitForPicture(second)
        settings.assignment.allScreensVideoID = videoID
        second.apply(settings)
        spin(0.3)
        XCTAssertTrue(first.isVisible, "the picture stays while the video has no frame")
        XCTAssertFalse(second.placedWindows.contains { $0.isVisible }, "the video window isn't shown yet")
        spin(until: { second.placedWindows.contains { $0.isVisible } }, timeout: 2)
        XCTAssertTrue(second.placedWindows.allSatisfy { $0.hasPlayer && $0.isVisible }, "shown after the timeout")
        spin(until: { !first.isVisible }, timeout: 2)
        XCTAssertFalse(first.isVisible, "the old picture goes after the crossfade")
        _ = picture
    }

    func testUndecodablePictureShowsNoWindowAndLidUsesTheSystemStill() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let (controller, id, calls) = try makeController(motion: .off)
        // Corrupt the stored picture.
        let items = try JSONDecoder().decode([VideoItem].self,
                                             from: Data(contentsOf: root.appendingPathComponent("library.json")))
        try Data("not a picture".utf8).write(to: root.appendingPathComponent(items[0].fileName))
        controller.apply(Self.settings(id: id, motion: .off))
        spin(until: { controller.placedWindows.isEmpty }, timeout: 3)
        XCTAssertTrue(controller.placedWindows.isEmpty, "no black window in place of the wallpaper")
        controller.setLid(WallpaperLidState(motion: {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in 0.3 }, blur: true, active: true)
        }))
        XCTAssertEqual(calls.urlAsked, 1, "the lid effect falls back to the system wallpaper's still")
        controller.setLid(nil)
    }

    // MARK: - Lid source under motion

    /// A horizontal and vertical gradient at `width` × `height`: red follows x, green follows y (top down).
    static func gradient(width: Int, height: Int) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let o = (y * width + x) * 4
                pixels[o] = UInt8(x * 255 / max(1, width - 1))
                pixels[o + 1] = UInt8(y * 255 / max(1, height - 1))
                pixels[o + 2] = 128
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                     bytesPerRow: width * 4, space: space,
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                     provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent))
    }

    func testVisiblePictureMatchesTheFrozenZoomAndPan() throws {
        guard let screen = NSScreen.screens.first else { throw XCTSkip("no screen") }
        let window = WallpaperWindow(screen: screen, pictureMotion: .medium)
        windows.append(window)
        let w = Int(screen.frame.width), h = Int(screen.frame.height)   // 1 px per point is enough here
        let image = try Self.gradient(width: w, height: h)
        window.setPicture(image)
        window.orderFront(nil)
        spin(0.1)   // the animation starts once committed
        // Paused half-way through the zoom (15 s of 30): scale 1.05, pan 2 % right and 1 % up.
        window.setMotionPaused(true)
        let layer = try XCTUnwrap(window.motionLayer)
        layer.timeOffset += 15
        spin(0.05)
        let t = try XCTUnwrap(layer.presentation()).transform
        XCTAssertEqual(Double(t.m11), 1.05, accuracy: 0.002, "half-way zoom")
        XCTAssertEqual(Double(t.m41), 0.02 * Double(w), accuracy: 1, "half-way pan")
        let rect = try XCTUnwrap(window.visiblePictureRect())
        XCTAssertEqual(Double(rect.width), Double(w) / 1.05, accuracy: 2)
        XCTAssertEqual(Double(rect.height), Double(h) / 1.05, accuracy: 2)
        let crop = try XCTUnwrap(window.visiblePicture())

        // What is on screen, rendered independently from the paused presentation tree.
        let host = try XCTUnwrap(layer.superlayer?.presentation())
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        host.render(in: context)
        let shown = try XCTUnwrap(context.makeImage())
        for fx in [0.1, 0.5, 0.9] {
            for fy in [0.1, 0.5, 0.9] {
                let screenPixel = try Self.pixel(shown, x: Int(Double(w) * fx), y: Int(Double(h) * fy))
                let sourcePixel = try Self.pixel(crop, x: Int(Double(crop.width) * fx), y: Int(Double(crop.height) * fy))
                XCTAssertEqual(Double(screenPixel[0]), Double(sourcePixel[0]), accuracy: 2, "red at (\(fx), \(fy))")
                XCTAssertEqual(Double(screenPixel[1]), Double(sourcePixel[1]), accuracy: 2, "green at (\(fx), \(fy))")
            }
        }
        // Without motion the whole picture is the source, untouched.
        let still = WallpaperWindow(screen: screen, pictureMotion: .off)
        windows.append(still)
        still.setPicture(image)
        XCTAssertTrue(still.visiblePicture() === image)
    }

    func testLidSessionHoldsMotionAndUsesTheVisibleRegion() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let (controller, id, calls) = try makeController(motion: .medium)
        var settings = Self.settings(id: id, motion: .medium)
        settings.pause.whenCovered = false
        controller.apply(settings)
        let window = try waitForPicture(controller)
        let layer = try XCTUnwrap(window.motionLayer)
        XCTAssertFalse(window.isMotionPaused)
        // Somewhere mid-zoom when the lid starts.
        window.setMotionPaused(true)
        layer.timeOffset += 15
        spin(0.05)
        controller.setLid(WallpaperLidState(motion: {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in 0.3 }, blur: true, active: true)
        }))
        XCTAssertTrue(window.isMotionPaused, "held still for the session")
        // The crop's still is built off the main thread, then the session starts.
        spin(until: { controller.lidStatus.running })
        XCTAssertTrue(controller.lidStatus.running)
        let source = try XCTUnwrap(calls.stillImages.first)
        let rect = try XCTUnwrap(window.visiblePictureRect())
        let picture = try XCTUnwrap(window.pictureImage)
        XCTAssertLessThan(source.width, picture.width, "the source is the zoomed-in region")
        XCTAssertEqual(source.width, Int(rect.width))
        XCTAssertEqual(source.height, Int(rect.height))
        let expected = try XCTUnwrap(picture.cropping(to: rect))
        for (x, y) in [(0, 0), (source.width / 2, source.height / 2), (source.width - 1, source.height - 1)] {
            XCTAssertEqual(try Self.pixel(source, x: x, y: y), try Self.pixel(expected, x: x, y: y))
        }
        let pausedAt = layer.timeOffset
        controller.setLid(nil)
        spin(until: { !controller.lidStatus.running })
        XCTAssertFalse(controller.lidStatus.running)
        XCTAssertFalse(window.isMotionPaused, "the motion resumes after the clear")
        XCTAssertEqual(layer.speed, 1)
        XCTAssertGreaterThan(layer.convertTime(CACurrentMediaTime(), from: nil), pausedAt - 0.01,
                             "from where it stopped, not from the start")
    }

    // MARK: - Lid source

    func testPictureWindowLidUsesItsPreparedImage() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let (controller, id, calls) = try makeController(motion: .off)
        var settings = Self.settings(id: id, motion: .off)
        var options = PictureOptions()
        options.dim = 0.3
        settings.pictureOptions[id] = options
        controller.apply(settings)
        let window = try waitForPicture(controller)
        controller.setLid(WallpaperLidState(motion: {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in 0.3 }, blur: true, active: true)
        }))
        XCTAssertEqual(calls.urlAsked, 0, "the system wallpaper isn't looked up")
        XCTAssertEqual(calls.video, 0)
        XCTAssertFalse(controller.lidStatus.running, "the still is built off the main thread first")
        spin(until: { controller.lidStatus.running })
        XCTAssertEqual(calls.stillImages.count, 1, "the shown picture is the source")
        XCTAssertTrue(calls.stillImages.first === window.pictureImage, "with its options already applied")
        XCTAssertTrue(controller.lidStatus.running)
        XCTAssertTrue(window.lidSurfaceView != nil, "drawn in the picture's own window")
        controller.setLid(nil)
        spin(until: { !controller.lidStatus.running })
        // Nothing builds it ahead here (no `warmUpLid(prepareStill: true)`): it isn't kept.
        XCTAssertNil(controller.cachedLidStillOrigin, "a still built on demand is released after its session")
    }

    /// With lid effects on in Wallpaper only, the picture's still is built ahead (off main), so
    /// even the first session starts at once; a new picture replaces it, and turning lid effects
    /// off drops it.
    func testPictureStillIsPreparedAheadAndFollowsThePicture() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let (controller, id, calls) = try makeController(motion: .off)
        controller.warmUpLid(prepareStill: true)
        controller.apply(Self.settings(id: id, motion: .off))
        let window = try waitForPicture(controller)
        spin(until: { controller.cachedLidStillOrigin != nil })
        guard case .picture(let identity, _)? = controller.cachedLidStillOrigin else {
            return XCTFail("the shown picture's still is kept")
        }
        XCTAssertEqual(identity, ObjectIdentifier(try XCTUnwrap(window.pictureImage)))
        XCTAssertEqual(calls.stillImages.count, 1)
        controller.setLid(WallpaperLidState(motion: {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in 0.3 }, blur: true, active: true)
        }))
        XCTAssertTrue(controller.lidStatus.running, "the first session starts at once")
        controller.setLid(nil)
        spin(until: { !controller.lidStatus.running })
        // Kept for the next session, which starts at once from it: nothing is built again.
        XCTAssertNotNil(controller.cachedLidStillOrigin)
        controller.setLid(WallpaperLidState(motion: {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in 0.3 }, blur: true, active: true)
        }))
        XCTAssertTrue(controller.lidStatus.running, "started in the same turn")
        XCTAssertEqual(calls.stillImages.count, 1, "the kept still is reused")
        controller.setLid(nil)
        spin(until: { !controller.lidStatus.running })

        // New options bake a new picture: its still replaces the kept one.
        var settings = Self.settings(id: id, motion: .off)
        var options = PictureOptions()
        options.dim = 0.5
        settings.pictureOptions[id] = options
        controller.apply(settings)
        spin(until: { calls.stillImages.count == 2 && controller.cachedLidStillOrigin != nil })
        let shown = try XCTUnwrap(controller.placedWindows.first { $0.isPicture }?.pictureImage)
        guard case .picture(let newIdentity, _)? = controller.cachedLidStillOrigin else {
            return XCTFail("the new picture's still is kept")
        }
        XCTAssertEqual(newIdentity, ObjectIdentifier(shown))

        controller.releaseLidStill()
        XCTAssertNil(controller.cachedLidStillOrigin, "lid effects off drop it")
    }

    /// A system-wallpaper still that finishes decoding after a picture's still was built must not
    /// replace it (the picture is what the built-in screen shows).
    func testSlowSystemStillLoadDoesNotReplaceAPictureStill() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let system = try Self.solid(width: 8, height: 8, red: 0.1, green: 0.2, blue: 0.9)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let (controller, id, calls) = try makeController(motion: .off, systemStill: (system, gate))
        // No wallpaper of ours yet: the system wallpaper's still starts loading (and blocks).
        controller.warmUpLid(prepareStill: true)
        XCTAssertGreaterThan(calls.urlAsked, 0, "the system still is loading")
        controller.apply(Self.settings(id: id, motion: .off))
        let window = try waitForPicture(controller)
        spin(until: { controller.cachedLidStillOrigin != nil })
        guard case .picture? = controller.cachedLidStillOrigin else { return XCTFail("the picture's still is kept") }
        // Now the slow system load lands.
        gate.signal()
        spin(0.3)
        guard case .picture(let identity, _)? = controller.cachedLidStillOrigin else {
            return XCTFail("the stale system still replaced the picture's")
        }
        XCTAssertEqual(identity, ObjectIdentifier(try XCTUnwrap(window.pictureImage)))
        XCTAssertFalse(calls.stillImages.contains { $0 === system }, "the stale load made no texture")
        controller.setLid(WallpaperLidState(motion: {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in 0.3 }, blur: true, active: true)
        }))
        XCTAssertTrue(controller.lidStatus.running, "the first session starts at once from the picture's still")
        controller.setLid(nil)
        spin(until: { !controller.lidStatus.running })
    }

    /// A picture with motion isn't built ahead (each session crops what shows then): a build that
    /// lands after the lid has opened again isn't kept.
    func testMotionPictureStillLandingAfterTheLidOpenedIsNotKept() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let (controller, id, calls) = try makeController(motion: .medium)
        controller.warmUpLid(prepareStill: true)
        var settings = Self.settings(id: id, motion: .medium)
        settings.pause.whenCovered = false
        controller.apply(settings)
        _ = try waitForPicture(controller)
        XCTAssertNil(controller.cachedLidStillOrigin, "nothing built ahead for a picture with motion")
        // The lid closes and opens before the crop's still is built.
        controller.setLid(WallpaperLidState(motion: {
            LidMotionSnapshot(effect: .duo, progressAt: { _ in 0.3 }, blur: true, active: true)
        }))
        controller.setLid(nil)
        spin(until: { calls.stillImages.count == 1 })
        spin(0.2)
        XCTAssertFalse(controller.lidStatus.running)
        XCTAssertNil(controller.cachedLidStillOrigin, "not kept without a session")
    }

    // MARK: - Helpers

    private static func settings(id: UUID, motion: PictureMotion) -> TesseractSettings {
        var s = TesseractSettings()
        s.assignment.allScreensVideoID = id
        var options = PictureOptions()
        options.motion = motion
        s.pictureOptions[id] = options
        s.matchLockScreen = false
        return s
    }

    /// `systemStill`: the system wallpaper's still and a gate its decode waits on (none: no
    /// system wallpaper).
    private func makeController(motion: PictureMotion, systemStill: (CGImage, DispatchSemaphore)? = nil)
        throws -> (WallpaperController, UUID, PictureCalls) {
        guard let screen = NSScreen.screens.first else { throw XCTSkip("no screen") }
        let id = UUID()
        let image = try Self.solid(width: 64, height: 40, red: 0.9, green: 0.5, blue: 0.1)
        let fileName = "\(id.uuidString)-picture.png"
        let url = root.appendingPathComponent(fileName)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let item = VideoItem(id: id, name: "p", fileName: fileName, thumbnailName: "\(id.uuidString).jpg",
                             pixelWidth: 64, pixelHeight: 40, duration: 0, addedAt: Date(), kind: .image)
        try JSONEncoder().encode([item]).write(to: root.appendingPathComponent("library.json"))
        let controller = WallpaperController(library: VideoLibrary(root: root))
        self.controller = controller
        let calls = PictureCalls()
        if let device = MTLCreateSystemDefaultDevice() {
            controller.lidEnvironment = WallpaperLidEnvironment(
                builtInScreen: { screen },
                desktopImageURL: { _ in
                    calls.urlAsked += 1
                    return systemStill == nil ? nil : URL(fileURLWithPath: "/nonexistent/wallpaper.heic")
                },
                loadImage: { _, _ in
                    guard let (image, gate) = systemStill else { return nil }
                    gate.wait()
                    return image
                },
                makeVideoSource: { _, _, _ in
                    calls.video += 1
                    return try! FakeLidSource(device: device)
                },
                makeStillSource: { image, _ in
                    calls.stillImages.append(image)
                    return try? FakeLidSource(device: device)
                },
                makeSurface: { LidSurface(renderer: $0, makeClock: { _ in ManualClock() }) })
        }
        return (controller, id, calls)
    }

    /// Adds another picture to the library file in `root` (read by the next `VideoLibrary`).
    private func addPicture(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> UUID {
        let id = UUID()
        let fileName = "\(id.uuidString)-picture.png"
        let url = root.appendingPathComponent(fileName)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try Self.solid(width: 48, height: 30, red: red, green: green, blue: blue), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let libraryFile = root.appendingPathComponent("library.json")
        var items = try JSONDecoder().decode([VideoItem].self, from: Data(contentsOf: libraryFile))
        items.append(VideoItem(id: id, name: "b", fileName: fileName, thumbnailName: "\(id.uuidString).jpg",
                               pixelWidth: 48, pixelHeight: 30, duration: 0, addedAt: Date(), kind: .image))
        try JSONEncoder().encode(items).write(to: libraryFile)
        return id
    }

    /// The first screen's picture window, once every screen's picture is shown (they are
    /// revealed together).
    private func waitForPicture(_ controller: WallpaperController) throws -> WallpaperWindow {
        spin(until: { !controller.placedWindows.isEmpty && controller.placedWindows.allSatisfy { $0.pictureImage != nil } })
        let first = NSScreen.screens.first.map(WallpaperController.screenKey)
        let window = controller.placedWindows.first { $0.screen.map(WallpaperController.screenKey) == first }
            ?? controller.placedWindows.first
        return try XCTUnwrap(window, "the picture was shown")
    }

    static func solid(width: Int, height: Int, red: CGFloat, green: CGFloat, blue: CGFloat) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    /// RGBA (sRGB, 0-255) at (x, y), row 0 at the top.
    static func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        pixels.withUnsafeMutableBytes { raw in
            let context = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        let offset = (y * image.width + x) * 4
        return Array(pixels[offset..<offset + 4])
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func spin(until done: () -> Bool, timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        while !done(), Date() < deadline { spin(0.02) }
    }
}

private final class PictureCalls: @unchecked Sendable {
    var video = 0
    var urlAsked = 0
    var stillImages: [CGImage] = []
}
