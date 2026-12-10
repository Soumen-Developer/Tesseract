import CoreGraphics
import Foundation
import ImageIO
import Metal
import TesseractCore
import UniformTypeIdentifiers

/// `--render-lid-frames <effect> <dir> [image] [p,p,…]`: renders a still picture (the built-in
/// test picture, or `image`) through `LidRenderer` offscreen at a few progress values (or the
/// given ones) and writes `<effect>-<p>.png`, so an effect can be checked by eye without a lid,
/// or compared with a reference recording. Blur is on, as in the default settings. Defocus, tilt
/// and reference angle are those of a lid closing from `referenceAngle` at that progress
/// (`LidVisualState.at(progress:reference:)`), as a real session draws them. The PNGs keep the renderer's
/// alpha: transparent at p = 0, fading in over the first 5 % of progress.
public enum LidFrameDump {
    public static let progressValues: [Double] = [0, 0.25, 0.5, 0.75, 0.9]
    /// The M3 Air's built-in display in pixels, so the pyramid's downscale path runs.
    public static let size = (width: 2940, height: 1912)
    /// The resting angle the frames close from: a lid opened to 130°, as in Mac Duo's own Ghost
    /// recording (only Ghost's viewer reads the angle itself; it also sets the defocus span).
    public static let referenceAngle = 130.0

    /// Writes the frames (at the picture's size) and returns their URLs.
    public static func write(effect: LidEffect, to directory: URL, image: URL? = nil,
                             progress: [Double] = progressValues) throws -> [URL] {
        guard let device = MTLCreateSystemDefaultDevice() else { throw LidRenderError.noMetal }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let picture = try image.map { try loadPicture(device: device, url: $0) }
            ?? makeTestPicture(device: device, width: size.width, height: size.height)
        var written: [URL] = []
        for p in progress {
            let state = LidVisualState.at(progress: p, reference: referenceAngle)
            let output = try renderer.renderOffscreen(source: picture, effect: effect, progress: p, blur: true,
                                                      defocus: state.defocus, tilt: state.tilt,
                                                      referenceAngle: state.referenceAngle,
                                                      width: picture.width, height: picture.height)
            let url = directory.appendingPathComponent("\(effect.name)-\(String(format: "%g", p)).png")
            try writePNG(output, to: url)
            written.append(url)
        }
        return written
    }

    /// A comma-separated progress list (`0.1,0.35,0.6`), each clamped to 0...1; nil unless every
    /// item is a number.
    public static func progressList(_ text: String) -> [Double]? {
        let values = text.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard !values.isEmpty, values.allSatisfy({ $0?.isFinite == true }) else { return nil }
        return values.map { min(max($0!, 0), 1) }
    }

    /// An image file as an sRGB bgra8 texture.
    static func loadPicture(device: MTLDevice, url: URL) throws -> MTLTexture {
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                        | CGBitmapInfo.byteOrder32Little.rawValue) else {
            throw LidRenderError.encode
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return try texture(device: device, context: context)
    }

    private static func texture(device: MTLDevice, context: CGContext) throws -> MTLTexture {
        guard let data = context.data else { throw LidRenderError.encode }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: context.width,
                                                                  height: context.height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw LidRenderError.encode }
        texture.replace(region: MTLRegionMake2D(0, 0, context.width, context.height), mipmapLevel: 0,
                        withBytes: data, bytesPerRow: context.bytesPerRow)
        return texture
    }

    /// A desktop-like picture with clear structure: a gradient, a grid, two windows of
    /// text-like bars, a menu bar, and a Dock-like row of coloured squares at the bottom.
    static func makeTestPicture(device: MTLDevice, width: Int, height: Int) throws -> MTLTexture {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                        | CGBitmapInfo.byteOrder32Little.rawValue) else {
            throw LidRenderError.encode
        }
        let w = CGFloat(width), h = CGFloat(height)
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: space, components: [r, g, b, a])!
        }
        // CoreGraphics is bottom-up: y = 0 is the bottom (the hinge).
        let gradient = CGGradient(colorsSpace: space, colors: [color(0.95, 0.55, 0.25), color(0.45, 0.25, 0.6),
                                                               color(0.1, 0.2, 0.45)] as CFArray,
                                  locations: [0, 0.5, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: h), options: [])

        context.setStrokeColor(color(1, 1, 1, 0.22))
        context.setLineWidth(2)
        let cell: CGFloat = 120
        for x in stride(from: CGFloat(0), through: w, by: cell) {
            context.move(to: CGPoint(x: x, y: 0)); context.addLine(to: CGPoint(x: x, y: h))
        }
        for y in stride(from: CGFloat(0), through: h, by: cell) {
            context.move(to: CGPoint(x: 0, y: y)); context.addLine(to: CGPoint(x: w, y: y))
        }
        context.strokePath()

        func window(_ frame: CGRect, tint: CGColor) {
            context.setFillColor(color(0, 0, 0, 0.25))
            context.addPath(CGPath(roundedRect: frame.offsetBy(dx: 0, dy: -12), cornerWidth: 24, cornerHeight: 24, transform: nil))
            context.fillPath()
            context.setFillColor(color(0.97, 0.97, 0.98))
            context.addPath(CGPath(roundedRect: frame, cornerWidth: 24, cornerHeight: 24, transform: nil))
            context.fillPath()
            context.setFillColor(tint)
            context.fill(CGRect(x: frame.minX + 24, y: frame.maxY - 70, width: frame.width - 48, height: 30))
            for (i, dot) in [color(1, 0.37, 0.34), color(1, 0.74, 0.18), color(0.16, 0.79, 0.25)].enumerated() {
                context.setFillColor(dot)
                context.fillEllipse(in: CGRect(x: frame.minX + 24 + CGFloat(i) * 34, y: frame.maxY - 30, width: 20, height: 20))
            }
            var y = frame.maxY - 120
            var line = 0
            while y > frame.minY + 30 {
                let fraction: CGFloat = [0.92, 0.78, 0.85, 0.6, 0.88, 0.7][line % 6]
                context.setFillColor(color(0.2, 0.22, 0.28, 0.85))
                context.fill(CGRect(x: frame.minX + 30, y: y, width: (frame.width - 60) * fraction, height: 16))
                y -= 36
                line += 1
            }
        }
        window(CGRect(x: w * 0.08, y: h * 0.36, width: w * 0.42, height: h * 0.5), tint: color(0.25, 0.5, 0.95))
        window(CGRect(x: w * 0.56, y: h * 0.22, width: w * 0.36, height: h * 0.56), tint: color(0.95, 0.35, 0.45))

        // Menu bar.
        context.setFillColor(color(0.96, 0.96, 0.97, 0.85))
        context.fill(CGRect(x: 0, y: h - 66, width: w, height: 66))
        context.setFillColor(color(0.1, 0.1, 0.12))
        for i in 0..<6 {
            context.fill(CGRect(x: 40 + CGFloat(i) * 150, y: h - 44, width: CGFloat(i == 0 ? 40 : 110), height: 22))
        }

        // Dock.
        let icons = 11
        let icon: CGFloat = 120, gap: CGFloat = 22
        let dockWidth = CGFloat(icons) * icon + CGFloat(icons + 1) * gap
        let dock = CGRect(x: (w - dockWidth) / 2, y: 16, width: dockWidth, height: icon + 2 * gap)
        context.setFillColor(color(1, 1, 1, 0.35))
        context.addPath(CGPath(roundedRect: dock, cornerWidth: 40, cornerHeight: 40, transform: nil))
        context.fillPath()
        for i in 0..<icons {
            let hue = CGFloat(i) / CGFloat(icons)
            let rgb = hsv(hue, 0.75, 0.95)
            context.setFillColor(color(rgb.0, rgb.1, rgb.2))
            let rect = CGRect(x: dock.minX + gap + CGFloat(i) * (icon + gap), y: dock.minY + gap, width: icon, height: icon)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: 28, cornerHeight: 28, transform: nil))
            context.fillPath()
        }

        return try texture(device: device, context: context)
    }

    private static func hsv(_ h: CGFloat, _ s: CGFloat, _ v: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
        let i = Int(h * 6) % 6
        let f = h * 6 - floor(h * 6)
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch i {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }

    private static func writePNG(_ texture: MTLTexture, to url: URL) throws {
        let width = texture.width, height = texture.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: width * 4,
                             from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                                            | CGBitmapInfo.byteOrder32Little.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw LidRenderError.encode }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw LidRenderError.encode }
    }
}
