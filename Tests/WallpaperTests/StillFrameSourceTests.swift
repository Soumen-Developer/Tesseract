import CoreGraphics
import Metal
import XCTest
import LidRender
@testable import Wallpaper

final class StillFrameSourceTests: XCTestCase {
    func testStillSourceAlwaysHasFrame() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let cache = try makeCache(device)
        let still = try XCTUnwrap(StillFrameSource(image: try makeImage(width: 6, height: 4), device: device))
        XCTAssertTrue(still.hasNewFrame, "the first frame is new")
        let first = try XCTUnwrap(still.frame(forHostTime: 0, cache: cache))
        XCTAssertEqual(first.texture.width, 6)
        XCTAssertEqual(first.texture.height, 4)
        XCTAssertEqual(first.gravity, .aspectFill, "drawn like the system wallpaper: aspect fill")
        XCTAssertFalse(still.hasNewFrame)
        for t in [1.0, 2, 100] {
            let again = try XCTUnwrap(still.frame(forHostTime: t, cache: cache), "always a frame")
            XCTAssertEqual(again.identity, first.identity, "the picture never changes")
            XCTAssertTrue(again.texture === first.texture)
        }
        // The pixels arrive as BGRA: an opaque red image reads (0, 0, 255, 255).
        var pixel = [UInt8](repeating: 0, count: 4)
        first.texture.getBytes(&pixel, bytesPerRow: first.texture.width * 4, from: MTLRegionMake2D(2, 2, 1, 1),
                               mipmapLevel: 0)
        XCTAssertEqual(pixel, [0, 0, 255, 255])
    }

    func testStillSourcesHaveDistinctIdentities() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let cache = try makeCache(device)
        let a = try XCTUnwrap(StillFrameSource(image: try makeImage(width: 2, height: 2), device: device))
        let b = try XCTUnwrap(StillFrameSource(image: try makeImage(width: 2, height: 2), device: device))
        XCTAssertNotEqual(a.frame(forHostTime: 0, cache: cache)?.identity, b.frame(forHostTime: 0, cache: cache)?.identity)
    }

    private func makeImage(width: Int, height: Int) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }
}
