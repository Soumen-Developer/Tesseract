import XCTest
import AppKit
@testable import Island

@MainActor
final class ArtworkCacheTests: XCTestCase {
    /// A solid-colour PNG of `width` × `height` pixels.
    private func png(width: Int, height: Int, color: NSColor = .systemTeal) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    private func pixelSize(_ image: NSImage) -> CGSize? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return CGSize(width: cg.width, height: cg.height)
    }

    func testScalesToSide() {
        let cache = ArtworkCache()
        let image = cache.image(for: png(width: 600, height: 600), trackKey: "a")
        XCTAssertNotNil(image)
        XCTAssertEqual(pixelSize(image!), CGSize(width: ArtworkCache.side, height: ArtworkCache.side))
        XCTAssertEqual(ArtworkCache.side, 128)
    }

    func testNonSquareIsFilledToSquare() {
        let cache = ArtworkCache()
        let image = cache.image(for: png(width: 640, height: 360), trackKey: "wide")
        XCTAssertEqual(image.flatMap(pixelSize), CGSize(width: 128, height: 128), "aspect fill: cropped, not letterboxed")
    }

    func testSameTrackNotRedecoded() {
        var decodes = 0
        let cache = ArtworkCache(decode: { data in decodes += 1; return NSImage(data: data) })
        let data = png(width: 600, height: 600)
        let first = cache.image(for: data, trackKey: "a")
        let again = cache.image(for: data, trackKey: "a")
        XCTAssertEqual(decodes, 1, "same track and bytes: decoded once")
        XCTAssertTrue(first === again, "the same image is handed back")

        let other = png(width: 600, height: 600, color: .systemPink)
        _ = cache.image(for: other, trackKey: "b")
        XCTAssertEqual(decodes, 2, "a new track decodes its own art")
        _ = cache.image(for: data, trackKey: "a")
        XCTAssertEqual(decodes, 3, "only the latest track is kept")
    }

    func testFailedDecodeIsNotRetriedForTheSameBytes() {
        var decodes = 0
        let cache = ArtworkCache(decode: { _ in decodes += 1; return nil })
        let junk = Data([1, 2, 3])
        XCTAssertNil(cache.image(for: junk, trackKey: "a"))
        XCTAssertNil(cache.image(for: junk, trackKey: "a"))
        XCTAssertEqual(decodes, 1)
    }

    func testNilDataGivesNil() {
        var decodes = 0
        let cache = ArtworkCache(decode: { data in decodes += 1; return NSImage(data: data) })
        XCTAssertNil(cache.image(for: nil, trackKey: "a"))
        XCTAssertEqual(decodes, 0)
        _ = cache.image(for: png(width: 600, height: 600), trackKey: "a")
        XCTAssertNil(cache.image(for: nil, trackKey: "a"), "art taken away: nothing shown, nothing kept")
    }
}

/// The default decoder: an ImageIO thumbnail, never the full-size image.
@MainActor
final class ArtworkThumbnailTests: XCTestCase {
    private func png(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemTeal.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    private func pixels(_ image: NSImage?) -> CGSize? {
        image?.cgImage(forProposedRect: nil, context: nil, hints: nil).map { CGSize(width: $0.width, height: $0.height) }
    }

    func testSquareThumbnailIsExactlySide() {
        XCTAssertEqual(pixels(ArtworkCache.thumbnail(png(width: 1200, height: 1200))), CGSize(width: 128, height: 128))
    }

    func testWideThumbnailKeepsTheShortSideAtSide() {
        let size = pixels(ArtworkCache.thumbnail(png(width: 1280, height: 720)))
        XCTAssertNotNil(size)
        XCTAssertGreaterThanOrEqual(size!.height, 128, "the square crop needs no upscaling")
        XCTAssertLessThan(size!.width, 1280, "not decoded at full size")
        XCTAssertEqual(pixels(ArtworkCache().image(for: png(width: 1280, height: 720), trackKey: "w")),
                       CGSize(width: 128, height: 128))
    }

    func testExtremeAspectIsCapped() {
        let size = pixels(ArtworkCache.thumbnail(png(width: 40, height: 4000)))
        XCTAssertNotNil(size)
        XCTAssertLessThanOrEqual(max(size!.width, size!.height), ArtworkCache.side * 4,
                                 "a long strip is never decoded at full size")
        XCTAssertEqual(pixels(ArtworkCache().image(for: png(width: 40, height: 4000), trackKey: "strip")),
                       CGSize(width: 128, height: 128), "still a 128 px square")
    }

    func testJunkGivesNil() {
        XCTAssertNil(ArtworkCache.thumbnail(Data([0, 1, 2, 3])))
    }
}
