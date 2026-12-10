import AVFoundation
import CoreVideo
import Metal
import XCTest
import LidRender
@testable import Wallpaper

final class VideoFrameSourceTests: XCTestCase {
    func testSourceSurvivesItemReplacement() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let cache = try makeCache(device)
        let first = FakeVideoOutput()
        let source = VideoFrameSource(output: first)
        XCTAssertNil(source.frame(forHostTime: 1, cache: cache), "no frame before the first pixel buffer")
        XCTAssertFalse(source.hasNewFrame)

        first.push(try makePixelBuffer(width: 8, height: 8))
        XCTAssertTrue(source.hasNewFrame)
        let a = try XCTUnwrap(source.frame(forHostTime: 1, cache: cache))
        XCTAssertEqual(a.texture.width, 8)
        XCTAssertEqual(a.gravity, .aspectFill)
        XCTAssertFalse(source.hasNewFrame, "taking the frame clears the hint")

        // The item is replaced (a loop, or another video): the new output has nothing yet, so the
        // last frame stays.
        let second = FakeVideoOutput()
        source.replaceOutput(with: second)
        let held = try XCTUnwrap(source.frame(forHostTime: 2, cache: cache), "the last frame survives the swap")
        XCTAssertEqual(held.identity, a.identity)
        XCTAssertTrue(held.texture === a.texture)

        // The new item's first buffer is the next frame.
        second.push(try makePixelBuffer(width: 16, height: 8))
        XCTAssertTrue(source.hasNewFrame)
        let b = try XCTUnwrap(source.frame(forHostTime: 3, cache: cache))
        XCTAssertGreaterThan(b.identity, a.identity, "a new pixel buffer is a new identity")
        XCTAssertEqual(b.texture.width, 16, "from the new item")
        XCTAssertEqual(first.reads, 1, "the old output is no longer read")
    }

    func testGravityFollowsTheWallpaperFit() throws {
        let source = VideoFrameSource(output: FakeVideoOutput(), gravity: .aspectFit)
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let output = FakeVideoOutput()
        source.replaceOutput(with: output)
        output.push(try makePixelBuffer(width: 4, height: 4))
        XCTAssertEqual(try XCTUnwrap(source.frame(forHostTime: 0, cache: try makeCache(device))).gravity, .aspectFit)
    }

    @MainActor
    func testOutputIsAttachedOnlyDuringASessionAndFollowsTheCurrentItem() {
        let one = AVPlayerItem(asset: AVMutableComposition())
        let two = AVPlayerItem(asset: AVMutableComposition())
        let player = AVPlayer(playerItem: one)
        let source = VideoFrameSource(player: player)
        XCTAssertTrue(one.outputs.isEmpty, "nothing is attached before the session")

        source.start()
        XCTAssertEqual(one.outputs.count, 1)
        XCTAssertTrue(one.outputs.first is AVPlayerItemVideoOutput)

        player.replaceCurrentItem(with: two)
        spin(0.1)
        XCTAssertTrue(one.outputs.isEmpty, "detached from the item that left")
        XCTAssertEqual(two.outputs.count, 1, "attached to the new current item")

        source.stop()
        XCTAssertTrue(two.outputs.isEmpty, "detached at the end of the session")
        player.replaceCurrentItem(with: one)
        spin(0.1)
        XCTAssertTrue(one.outputs.isEmpty, "an item change after the session attaches nothing")
    }

    func testFramesCarryTheTrackTransformAndThePixelAspect() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let output = FakeVideoOutput()
        let source = VideoFrameSource(output: output)
        source.setDisplayTransform(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0))
        let buffer = try makePixelBuffer(width: 8, height: 16)
        let aspect: [CFString: Any] = [kCVImageBufferPixelAspectRatioHorizontalSpacingKey: 4,
                                       kCVImageBufferPixelAspectRatioVerticalSpacingKey: 3]
        CVBufferSetAttachment(buffer, kCVImageBufferPixelAspectRatioKey, aspect as CFDictionary, .shouldPropagate)
        output.push(buffer)
        let frame = try XCTUnwrap(source.frame(forHostTime: 0, cache: try makeCache(device)))
        XCTAssertEqual(frame.geometry, LidSourceGeometry(a: 0, b: 1, c: -1, d: 0, pixelAspect: 4.0 / 3),
                       "turned 90° like the player layer shows it, with its non-square pixels")
    }

    func testHeldFrameTakesATransformThatLoadedAfterIt() throws {
        // A paused video: one buffer, then nothing new. The track's transform loads after that
        // first frame; the held frame must show it turned from then on, as a new picture.
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let cache = try makeCache(device)
        let output = FakeVideoOutput()
        let source = VideoFrameSource(output: output)
        let buffer = try makePixelBuffer(width: 8, height: 16)
        let aspect: [CFString: Any] = [kCVImageBufferPixelAspectRatioHorizontalSpacingKey: 4,
                                       kCVImageBufferPixelAspectRatioVerticalSpacingKey: 3]
        CVBufferSetAttachment(buffer, kCVImageBufferPixelAspectRatioKey, aspect as CFDictionary, .shouldPropagate)
        output.push(buffer)
        let first = try XCTUnwrap(source.frame(forHostTime: 0, cache: cache))
        XCTAssertEqual(first.geometry, LidSourceGeometry(pixelAspect: 4.0 / 3))
        let unchanged = try XCTUnwrap(source.frame(forHostTime: 1, cache: cache))
        XCTAssertEqual(unchanged.identity, first.identity, "nothing changed: the same picture")

        source.setDisplayTransform(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0))
        let turned = try XCTUnwrap(source.frame(forHostTime: 2, cache: cache))
        XCTAssertEqual(turned.geometry, LidSourceGeometry(a: 0, b: 1, c: -1, d: 0, pixelAspect: 4.0 / 3),
                       "the current transform, with the buffer's own pixel aspect")
        XCTAssertTrue(turned.texture === first.texture, "still the held buffer")
        XCTAssertGreaterThan(turned.identity, first.identity, "a new geometry is a new picture")
        let again = try XCTUnwrap(source.frame(forHostTime: 3, cache: cache))
        XCTAssertEqual(again.identity, turned.identity, "and only once")

        // With no output at all (between items) the held frame follows the transform too.
        source.replaceOutput(with: nil)
        source.setDisplayTransform(.identity)
        let back = try XCTUnwrap(source.frame(forHostTime: 4, cache: cache))
        XCTAssertEqual(back.geometry, LidSourceGeometry(pixelAspect: 4.0 / 3))
        XCTAssertGreaterThan(back.identity, turned.identity)
    }

    @MainActor
    func testTransformIsReadFromTheVideoTrack() throws {
        let composition = AVMutableComposition()
        let track = try XCTUnwrap(composition.addMutableTrack(withMediaType: .video,
                                                              preferredTrackID: kCMPersistentTrackID_Invalid))
        track.preferredTransform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        let player = AVPlayer(playerItem: AVPlayerItem(asset: composition))
        let source = VideoFrameSource(player: player)
        source.start()
        defer { source.stop() }
        let deadline = Date().addingTimeInterval(3)
        while source.displayTransform == .identity, Date() < deadline { spin(0.05) }
        XCTAssertEqual(source.displayTransform, LidSourceGeometry(a: 0, b: 1, c: -1, d: 0))
    }

    @MainActor
    func testQueuedItemsGetOutputsAheadAndAllAreDetachedAtTheEnd() {
        // An AVPlayerLooper keeps the next loop's copy queued: its output is attached ahead, so
        // the loop boundary doesn't wait for a fresh output's first buffer.
        let items = (0..<3).map { _ in AVPlayerItem(asset: AVMutableComposition()) }
        let player = AVQueuePlayer(items: items)
        let source = VideoFrameSource(player: player)
        source.start()
        spin(0.1)
        let queued = player.items()
        XCTAssertFalse(queued.isEmpty)
        for item in queued { XCTAssertEqual(item.outputs.count, 1, "every queued item is warmed") }
        source.stop()
        for item in items { XCTAssertTrue(item.outputs.isEmpty, "all detached at the end") }
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}

func makeCache(_ device: MTLDevice) throws -> CVMetalTextureCache {
    var cache: CVMetalTextureCache?
    CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
    return try XCTUnwrap(cache)
}

func makePixelBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let attributes: [CFString: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        kCVPixelBufferMetalCompatibilityKey: true,
    ]
    CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
    return try XCTUnwrap(buffer)
}

/// Hands out each pushed pixel buffer once, like `AVPlayerItemVideoOutput`.
final class FakeVideoOutput: VideoPixelOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: CVPixelBuffer?
    private(set) var reads = 0

    func push(_ buffer: CVPixelBuffer) {
        lock.lock()
        pending = buffer
        lock.unlock()
    }

    func itemTime(forHostTime hostTimeInSeconds: CFTimeInterval) -> CMTime {
        CMTime(seconds: hostTimeInSeconds, preferredTimescale: 600)
    }

    func hasNewPixelBuffer(forItemTime itemTime: CMTime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pending != nil
    }

    func copyPixelBuffer(forItemTime itemTime: CMTime, itemTimeForDisplay outItemTimeForDisplay: UnsafeMutablePointer<CMTime>?) -> CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        guard let pending else { return nil }
        self.pending = nil
        reads += 1
        return pending
    }
}
