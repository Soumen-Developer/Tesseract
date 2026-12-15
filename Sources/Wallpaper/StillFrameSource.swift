import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import LidRender
import Metal

/// A still picture as a lid frame source: the built-in screen's system wallpaper, used when the
/// wallpaper is off or that screen shows no video, or the picture shown there. Uploaded to the GPU
/// once (BGRA, sRGB values); every frame is the same picture with the same identity, aspect-filled
/// like the desktop picture.
///
/// Making one decodes and uploads a screen-sized picture (tens of milliseconds and a texture of
/// about 22 MB on a 2940 × 1912 panel), so `WallpaperController` makes it off the main thread and
/// keeps it across lid sessions (`LidStillCache`). Thread-safe once made: `start` and `stop` do
/// nothing, so one source serves any number of sessions.
public final class StillFrameSource: WallpaperLidSource, @unchecked Sendable {
    let kind = "still"
    private let inner: LidTextureFrameSource
    /// The picture's size in pixels.
    public let pixelSize: CGSize

    /// Nil if the texture can't be made. Any thread.
    public init?(image: CGImage, device: MTLDevice) {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        // BGRA in memory: 32-bit little-endian, alpha first, premultiplied (the wallpaper is opaque).
        // The context allocates its own buffer (no zero-filled copy first), and the texture is
        // filled straight from it.
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: info) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let bytes = context.data else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.label = "Tesseract lid still"
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes,
                        bytesPerRow: context.bytesPerRow)
        inner = LidTextureFrameSource(texture: texture)
        pixelSize = CGSize(width: width, height: height)
    }

    func start() {}
    func stop() {}

    var shownPixelSize: CGSize? { pixelSize }

    public var hasNewFrame: Bool { inner.hasNewFrame }

    public func frame(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> LidSourceFrame? {
        guard var frame = inner.frame(forHostTime: t, cache: cache) else { return nil }
        frame.gravity = .aspectFill
        return frame
    }

    /// Decodes `url` with ImageIO straight to at most `maxPixelSize` on the long side, so the
    /// full-resolution picture is never held in memory. Any thread.
    public static func downsampledImage(at url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
