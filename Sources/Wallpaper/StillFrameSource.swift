import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import LidRender
import Metal

/// A still picture as a lid frame source: the built-in screen's system wallpaper, used when the
/// wallpaper is off or that screen shows no video. Uploaded to the GPU once (BGRA, sRGB values);
/// every frame is the same picture with the same identity, aspect-filled like the desktop picture.
public final class StillFrameSource: WallpaperLidSource, @unchecked Sendable {
    let kind = "still"
    private let inner: LidTextureFrameSource

    /// Nil if the texture can't be made.
    public init?(image: CGImage, device: MTLDevice) {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        // BGRA in memory: 32-bit little-endian, alpha first, premultiplied (the wallpaper is opaque).
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: bytesPerRow, space: space, bitmapInfo: info) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.label = "Tesseract lid still"
        bytes.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: bytesPerRow)
        }
        inner = LidTextureFrameSource(texture: texture)
    }

    func start() {}
    func stop() {}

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
