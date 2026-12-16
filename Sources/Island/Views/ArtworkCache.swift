import AppKit
import ImageIO

/// The current track's artwork, decoded once and scaled down to what the expanded island draws
/// (64 pt at 2x). Only the latest track is kept, and the decoded full-size image is dropped at once.
@MainActor
final class ArtworkCache {
    /// The side of the cached image, in pixels.
    nonisolated static let side: CGFloat = 128

    private let decode: (Data) -> NSImage?
    private var key: String?
    private var data: Data?
    private var image: NSImage?

    /// `decode` turns the bytes into an image; the default asks ImageIO for a thumbnail just big
    /// enough to fill `side`, so a large cover is never decoded at full size.
    init(decode: @escaping (Data) -> NSImage? = ArtworkCache.thumbnail) {
        self.decode = decode
    }

    /// The bytes as a thumbnail whose short side is at least `side` pixels (its long side is capped
    /// at `side` times the aspect ratio, so the square crop needs no upscaling), with the file's
    /// orientation applied. A square cover comes out at exactly `side` × `side`.
    nonisolated static func thumbnail(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        var maxPixels = side
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
           let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0 {
            maxPixels = (side * max(w, h) / min(w, h)).rounded(.up)
        }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// Decodes, scales to `side`×`side` (aspect fill), keeps only the latest; same data → same image
    /// without re-decoding (also when the bytes failed to decode).
    func image(for data: Data?, trackKey: String) -> NSImage? {
        guard let data else {
            key = nil; self.data = nil; image = nil
            return nil
        }
        if key == trackKey, self.data == data { return image }
        key = trackKey
        self.data = data
        image = decode(data).flatMap(Self.scaled)
        return image
    }

    /// Centre-crops to a square and draws it at `side` pixels (64 KB), whatever size the decoder gave.
    private static func scaled(_ source: NSImage) -> NSImage? {
        guard let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil),
              cg.width > 0, cg.height > 0 else { return nil }
        let px = Int(side)
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let scale = side / min(w, h)
        let drawn = CGSize(width: w * scale, height: h * scale)
        ctx.draw(cg, in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                                width: drawn.width, height: drawn.height))
        guard let out = ctx.makeImage() else { return nil }
        return NSImage(cgImage: out, size: NSSize(width: side / 2, height: side / 2))
    }
}
