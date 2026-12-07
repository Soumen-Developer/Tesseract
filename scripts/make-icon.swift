#!/usr/bin/env swift
// Renders Tesseract's app icon and logo.
//
//   swift scripts/make-icon.swift <icns-outdir> [<png-outdir>]
//
// Writes <icns-outdir>/AppIcon.icns (from an iconset with 16/32/128/256/512 pt at @1x and @2x, via
// `iconutil -c icns`) and, into <png-outdir> (defaults to <icns-outdir>), icon.png (1024 px) and
// logo.png (512 px, transparent background).
//
// NOTE: the `TesseractMark` enum below DUPLICATES Sources/TesseractApp/Brand/TesseractMark.swift,
// because a standalone `swift` script can't import the package's executable module. Keep the two
// copies identical, then re-run this script and check the PNGs visually.

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Brand drawing (copy of TesseractMark.swift; keep in sync)

enum TesseractMark {
    static let cyan = CGColor(srgbRed: 0x3E / 255, green: 0xF2 / 255, blue: 0xFF / 255, alpha: 1)
    static let violet = CGColor(srgbRed: 0x9B / 255, green: 0x5C / 255, blue: 0xFF / 255, alpha: 1)
    static let spaceCenter = CGColor(srgbRed: 0x1B / 255, green: 0x14 / 255, blue: 0x46 / 255, alpha: 1)
    static let spaceEdge = CGColor(srgbRed: 0x05 / 255, green: 0x04 / 255, blue: 0x0F / 255, alpha: 1)

    private struct Geometry {
        var outer: [CGPoint]   // bottom-left, bottom-right, top-right, top-left
        var inner: [CGPoint]
        var lineWidth: CGFloat
    }

    /// Outer square = 100 % of the mark box, inner = 52 %, the inner one shifted by a 2:1 (x:y)
    /// perspective offset (up and to the right). Monochrome uses thicker strokes for 18 pt legibility.
    private static func geometry(in rect: CGRect, monochrome: Bool) -> Geometry {
        let side = min(rect.width, rect.height)
        let lineWidth = side * (monochrome ? 0.095 : 0.045)
        // Leave room for the stroke (and, in colour, the vertex nodes).
        let box = side - lineWidth * (monochrome ? 1.0 : 2.0)
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let dx = box * 0.08, dy = dx / 2
        func square(_ center: CGPoint, _ half: CGFloat) -> [CGPoint] {
            [CGPoint(x: center.x - half, y: center.y - half), CGPoint(x: center.x + half, y: center.y - half),
             CGPoint(x: center.x + half, y: center.y + half), CGPoint(x: center.x - half, y: center.y + half)]
        }
        return Geometry(outer: square(c, box / 2),
                        inner: square(CGPoint(x: c.x + dx, y: c.y + dy), box * 0.52 / 2),
                        lineWidth: lineWidth)
    }

    private static func wireframe(_ g: Geometry) -> CGPath {
        let p = CGMutablePath()
        p.addLines(between: g.outer + [g.outer[0]])
        p.addLines(between: g.inner + [g.inner[0]])
        for k in 0..<4 {
            p.move(to: g.outer[k])
            p.addLine(to: g.inner[k])
        }
        return p
    }

    /// Shadow blur is specified in device space, so scale it with the context's CTM.
    private static func deviceScale(_ ctx: CGContext) -> CGFloat {
        let t = ctx.userSpaceToDeviceSpaceTransform
        return max(hypot(t.a, t.b), 0.0001)
    }

    /// Draws the mark centred in `rect`. Colour: neon cyan→violet gradient stroke with glow and vertex
    /// nodes. Monochrome: plain black strokes, no gradient or glow (for template images).
    static func draw(in rect: CGRect, ctx: CGContext, monochrome: Bool) {
        let g = geometry(in: rect, monochrome: monochrome)
        let path = wireframe(g)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(g.lineWidth)

        if monochrome {
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
            ctx.addPath(path)
            ctx.strokePath()
            return
        }

        let side = min(rect.width, rect.height)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let gradient = CGGradient(colorsSpace: space, colors: [cyan, violet] as CFArray, locations: [0.1, 0.8])!
        let start = CGPoint(x: rect.minX, y: rect.maxY), end = CGPoint(x: rect.maxX, y: rect.minY)

        // Vertex nodes: small discs at the eight corners.
        let nodes = CGMutablePath()
        let r = g.lineWidth * 0.95
        for pt in g.outer + g.inner {
            nodes.addEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: 2 * r, height: 2 * r))
        }
        let stroked = path.copy(strokingWithWidth: g.lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 10)

        func paintStrokeAndNodes() {
            // Clipped separately: one combined clip would cancel where stroke and nodes overlap.
            for shape in [stroked, nodes as CGPath] {
                ctx.saveGState()
                ctx.addPath(shape)
                ctx.clip()
                ctx.drawLinearGradient(gradient, start: start, end: end,
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                ctx.restoreGState()
            }
        }

        // Faint glass pane on the far (inner) face.
        ctx.saveGState()
        ctx.addLines(between: g.inner)
        ctx.closePath()
        ctx.clip()
        let pane = CGGradient(colorsSpace: space,
                              colors: [cyan.copy(alpha: 0.16)!, violet.copy(alpha: 0.05)!] as CFArray,
                              locations: [0, 1])!
        ctx.drawLinearGradient(pane, start: g.inner[3], end: g.inner[1], options: [])
        ctx.restoreGState()

        // Neon glow: a wide violet halo and a tight cyan one, then the crisp stroke on top.
        let scale = deviceScale(ctx)
        for (blur, color) in [(side * 0.10, violet.copy(alpha: 0.7)!), (side * 0.035, cyan.copy(alpha: 0.75)!)] {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: blur * scale, color: color)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            paintStrokeAndNodes()
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
        paintStrokeAndNodes()

        // Bright cores on the vertex nodes.
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
        let core = r * 0.45
        for pt in g.outer + g.inner {
            ctx.fillEllipse(in: CGRect(x: pt.x - core, y: pt.y - core, width: 2 * core, height: 2 * core))
        }
    }

    /// Draws the full app icon into a square `rect`: the macOS tile on the 824/1024 grid (corner radius
    /// 22.4 %) with a deep-space radial background, faint stars, the mark, a white top glass sheen at
    /// 18 % and a hairline glass rim.
    static func drawIcon(in rect: CGRect, ctx: CGContext) {
        let s = min(rect.width, rect.height) / 1024
        let tile = CGRect(x: rect.minX + 100 * s, y: rect.minY + 100 * s, width: 824 * s, height: 824 * s)
        let radius = tile.width * 0.224
        let shape = CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let scale = deviceScale(ctx)

        ctx.saveGState()
        defer { ctx.restoreGState() }

        // Drop shadow under the tile.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -10 * s * scale), blur: 24 * s * scale,
                      color: CGColor(gray: 0, alpha: 0.45))
        ctx.addPath(shape)
        ctx.setFillColor(spaceEdge)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()

        // Deep-space radial background.
        let bg = CGGradient(colorsSpace: space, colors: [spaceCenter, spaceEdge] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(bg, startCenter: CGPoint(x: tile.midX, y: tile.midY + tile.height * 0.08),
                               startRadius: 0, endCenter: CGPoint(x: tile.midX, y: tile.midY),
                               endRadius: tile.width * 0.72, options: [.drawsAfterEndLocation])

        // A few faint stars (deterministic).
        var seed: UInt64 = 0x7E55_E2AC
        func rnd() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(seed >> 33) / CGFloat(1 << 31)
        }
        for _ in 0..<38 {
            let p = CGPoint(x: tile.minX + rnd() * tile.width, y: tile.minY + rnd() * tile.height)
            let r = (0.8 + rnd() * 1.8) * s
            ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.9, blue: 1, alpha: 0.12 + rnd() * 0.35))
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }

        // The mark.
        let markSide = tile.width * 0.60
        draw(in: CGRect(x: tile.midX - markSide / 2, y: tile.midY - markSide / 2, width: markSide, height: markSide),
             ctx: ctx, monochrome: false)

        // Glass sheen across the top: white at 18 % fading out above the middle.
        let sheenBottom = tile.midY + tile.height * 0.12
        let sheen = CGMutablePath()
        sheen.move(to: CGPoint(x: tile.minX, y: tile.maxY))
        sheen.addLine(to: CGPoint(x: tile.minX, y: sheenBottom))
        sheen.addQuadCurve(to: CGPoint(x: tile.maxX, y: sheenBottom),
                           control: CGPoint(x: tile.midX, y: tile.midY + tile.height * 0.24))
        sheen.addLine(to: CGPoint(x: tile.maxX, y: tile.maxY))
        sheen.closeSubpath()
        ctx.saveGState()
        ctx.addPath(sheen)
        ctx.clip()
        let glass = CGGradient(colorsSpace: space,
                               colors: [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.18),
                                        CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0)] as CFArray,
                               locations: [0, 1])!
        ctx.drawLinearGradient(glass, start: CGPoint(x: tile.midX, y: tile.maxY),
                               end: CGPoint(x: tile.midX, y: sheenBottom), options: [])
        ctx.restoreGState()
        ctx.restoreGState()

        // Hairline glass rim, brighter at the top.
        let inset = 1.5 * s
        let rim = CGPath(roundedRect: tile.insetBy(dx: inset, dy: inset), cornerWidth: radius - inset,
                         cornerHeight: radius - inset, transform: nil)
        ctx.addPath(rim.copy(strokingWithWidth: 3 * s, lineCap: .butt, lineJoin: .round, miterLimit: 10))
        ctx.clip()
        let rimGradient = CGGradient(colorsSpace: space,
                                     colors: [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.35),
                                              CGColor(srgbRed: 0.6, green: 0.5, blue: 1, alpha: 0.10)] as CFArray,
                                     locations: [0, 1])!
        ctx.drawLinearGradient(rimGradient, start: CGPoint(x: tile.midX, y: tile.maxY),
                               end: CGPoint(x: tile.midX, y: tile.minY), options: [])
    }
}

// MARK: - Output

func render(_ px: Int, _ body: (CGContext, CGRect) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    body(ctx, CGRect(x: 0, y: 0, width: px, height: px))
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("cannot create \(url.path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("cannot write \(url.path)") }
}

func fail(_ message: String, _ code: Int32) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(code)
}

let args = CommandLine.arguments
guard args.count >= 2 else { fail("usage: swift scripts/make-icon.swift <icns-outdir> [<png-outdir>]", 2) }
let fm = FileManager.default
let icnsDir = URL(fileURLWithPath: args[1], isDirectory: true)
let pngDir = URL(fileURLWithPath: args.count >= 3 ? args[2] : args[1], isDirectory: true)
try fm.createDirectory(at: icnsDir, withIntermediateDirectories: true)
try fm.createDirectory(at: pngDir, withIntermediateDirectories: true)

let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset", isDirectory: true)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: iconset) }

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        writePNG(render(base * scale) { ctx, rect in TesseractMark.drawIcon(in: rect, ctx: ctx) },
                 to: iconset.appendingPathComponent(name))
    }
}

let icns = icnsDir.appendingPathComponent("AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fail("iconutil failed (\(iconutil.terminationStatus))", 1) }

writePNG(render(1024) { ctx, rect in TesseractMark.drawIcon(in: rect, ctx: ctx) },
         to: pngDir.appendingPathComponent("icon.png"))
writePNG(render(512) { ctx, rect in
    TesseractMark.draw(in: rect.insetBy(dx: rect.width * 0.12, dy: rect.height * 0.12), ctx: ctx, monochrome: false)
}, to: pngDir.appendingPathComponent("logo.png"))

print("wrote \(icns.path)")
print("wrote \(pngDir.appendingPathComponent("icon.png").path)")
print("wrote \(pngDir.appendingPathComponent("logo.png").path)")
