import AppKit

/// The current track's artwork, decoded once and scaled down to what the expanded island draws
/// (64 pt at 2x). Only the latest track is kept, and the decoded full-size image is dropped at once.
@MainActor
final class ArtworkCache {
    /// The side of the cached image, in pixels.
    static let side: CGFloat = 128

    private let decode: (Data) -> NSImage?
    private var key: String?
    private var data: Data?
    private var image: NSImage?

    init(decode: @escaping (Data) -> NSImage? = { NSImage(data: $0) }) {
        self.decode = decode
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

    /// Centre-crops to a square and draws it at `side` pixels, so a 600 px cover costs 64 KB.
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
