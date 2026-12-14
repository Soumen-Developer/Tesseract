import CoreGraphics
import CoreImage
import Foundation
import TesseractCore

/// Bakes a picture and its options into the one image a screen shows: placement (with the bars'
/// backdrop), then blur, tint and dim, at the screen's pixel size. Done once per picture, options
/// and screen size (the controller caches the result), never per frame. Any thread.
public enum PictureCompositor {
    /// Blur of the blurred-fill backdrop, as a fraction of the canvas's long side.
    static let backdropBlurFraction = 0.03
    /// Brightness of the blurred-fill backdrop (it sits behind the picture, so it is darkened).
    static let backdropBrightness = 0.7

    /// Blending in sRGB values (not linear light), so dim and tint act on the values as seen:
    /// dim 0.5 halves them.
    private static let context: CIContext = {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        return CIContext(options: [.workingColorSpace: srgb, .outputColorSpace: srgb, .cacheIntermediates: false])
    }()

    /// `image` placed on a `width` × `height` pixel canvas per `options`, with blur (points ×
    /// `scale`), tint and dim applied. A plain fill whose image already has the canvas's size is
    /// returned as it is. Nil only if a bitmap can't be made.
    public static func render(_ image: CGImage, options: PictureOptions, width: Int, height: Int,
                              scale: CGFloat = 1) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        guard let placed = place(image, options: options, width: width, height: height) else { return nil }
        let blurPixels = options.blur * Double(scale)
        let tintStrength = options.tint == nil ? 0 : options.tintStrength
        guard blurPixels > 0 || tintStrength > 0 || options.dim > 0 else { return placed }

        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        var result = CIImage(cgImage: placed)
        if blurPixels > 0 {
            result = result.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurPixels])
                .cropped(to: extent)
        }
        // out = (in · (1 − s) + tint · s) · (1 − dim), per channel, in one colour matrix.
        let keep = (1 - tintStrength) * (1 - options.dim)
        let tint = options.tint ?? RGBColor(red: 0, green: 0, blue: 0)
        let bias = { (channel: Double) in CGFloat(channel * tintStrength * (1 - options.dim)) }
        result = result.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: CGFloat(keep), y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: CGFloat(keep), z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(keep), w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: bias(tint.red), y: bias(tint.green), z: bias(tint.blue), w: 0),
        ])
        return context.createCGImage(result, from: extent, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// The placement step: an opaque canvas with the picture drawn where `options.placement` puts
    /// it, over the backdrop for fit and centre.
    static func place(_ image: CGImage, options: PictureOptions, width: Int, height: Int) -> CGImage? {
        let w = Double(image.width), h = Double(image.height)
        let cw = Double(width), ch = Double(height)
        guard w > 0, h > 0 else { return nil }
        if options.placement == .fill || options.placement == .stretch,
           image.width == width, image.height == height {
            return image
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            return nil
        }
        canvas.interpolationQuality = .high
        canvas.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: cw, height: ch))
        if options.hasBars, options.backdrop == .blurredFill,
           let backdrop = blurredBackdrop(image, width: width, height: height) {
            canvas.draw(backdrop, in: CGRect(x: 0, y: 0, width: cw, height: ch))
        }
        switch options.placement {
        case .fill:
            let s = max(cw / w, ch / h)
            canvas.draw(image, in: centered(w * s, h * s, in: cw, ch))
        case .fit:
            let s = min(cw / w, ch / h)
            canvas.draw(image, in: centered(w * s, h * s, in: cw, ch))
        case .stretch:
            canvas.draw(image, in: CGRect(x: 0, y: 0, width: cw, height: ch))
        case .center:
            canvas.draw(image, in: centered(w, h, in: cw, ch))
        case .tile:
            // Tiles from the top-left corner (Core Graphics' origin is the bottom left).
            canvas.draw(image, in: CGRect(x: 0, y: ch - h, width: w, height: h), byTiling: true)
        }
        return canvas.makeImage()
    }

    /// Whole pixels, so a picture at its own size stays sharp.
    private static func centered(_ w: Double, _ h: Double, in cw: Double, _ ch: Double) -> CGRect {
        CGRect(x: ((cw - w) / 2).rounded(), y: ((ch - h) / 2).rounded(), width: w, height: h)
    }

    /// The picture filling the canvas, blurred and darkened (the bars of fit and centre).
    private static func blurredBackdrop(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        var fill = PictureOptions()
        fill.placement = .fill
        guard let filled = place(image, options: fill, width: width, height: height) else { return nil }
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let radius = Double(max(width, height)) * backdropBlurFraction
        let b = CGFloat(backdropBrightness)
        let blurred = CIImage(cgImage: filled).clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: extent)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: b, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: b, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
            ])
        return context.createCGImage(blurred, from: extent, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}
