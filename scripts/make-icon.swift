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

    /// One edge of the wireframe; `weight` scales the base line width (thinner = further "inside").
    private struct Edge {
        var a: CGPoint
        var b: CGPoint
        var weight: CGFloat
    }

    private struct Geometry {
        var edges: [Edge]
        var nodes: [(point: CGPoint, weight: CGFloat)]
        var lineWidth: CGFloat
    }

    /// The 8 vertices of a cube in oblique perspective, in unit coordinates: a front square (`half`
    /// around `center`) and a slightly smaller back square shifted by `depth`. Order: front BL, BR, TR,
    /// TL, then back BL, BR, TR, TL.
    private static func cube(center: CGPoint, half: CGFloat, depth: CGVector) -> [CGPoint] {
        let back = CGPoint(x: center.x + depth.dx, y: center.y + depth.dy)
        let bh = half * 0.84   // perspective: the back face is smaller
        func square(_ c: CGPoint, _ h: CGFloat) -> [CGPoint] {
            [CGPoint(x: c.x - h, y: c.y - h), CGPoint(x: c.x + h, y: c.y - h),
             CGPoint(x: c.x + h, y: c.y + h), CGPoint(x: c.x - h, y: c.y + h)]
        }
        return square(center, half) + square(back, bh)
    }

    /// The 12 edges of a cube given its 8 vertices (see `cube`).
    private static func cubeEdges(_ v: [CGPoint], front: CGFloat, back: CGFloat, depth: CGFloat) -> [Edge] {
        var e: [Edge] = []
        for k in 0..<4 {
            e.append(Edge(a: v[k], b: v[(k + 1) % 4], weight: front))
            e.append(Edge(a: v[4 + k], b: v[4 + (k + 1) % 4], weight: back))
            e.append(Edge(a: v[k], b: v[4 + k], weight: depth))
        }
        return e
    }

    /// Full: a true tesseract projection, an outer cube and a smaller inner cube (each 8 vertices,
    /// 12 edges) joined by 8 connectors between matching vertices. Simplified (the 18 pt template and
    /// marks under 48 device pixels): the outer cube plus an inner square joined to the front corners
    /// by 4 connectors, with thicker strokes. The figure is fitted and centred in `rect`.
    private static func geometry(in rect: CGRect, simplified: Bool, monochrome: Bool) -> Geometry {
        let side = min(rect.width, rect.height)
        let lineWidth = side * (monochrome ? 0.075 : simplified ? 0.05 : 0.036)
        var edges: [Edge]
        var nodes: [(point: CGPoint, weight: CGFloat)] = []

        if simplified {
            let outer = cube(center: .zero, half: 0.62, depth: CGVector(dx: 0.38, dy: 0.30))
            let centroid = CGPoint(x: 0.19, y: 0.15)
            let h: CGFloat = 0.2
            let inner = [CGPoint(x: centroid.x - h, y: centroid.y - h), CGPoint(x: centroid.x + h, y: centroid.y - h),
                         CGPoint(x: centroid.x + h, y: centroid.y + h), CGPoint(x: centroid.x - h, y: centroid.y + h)]
            edges = cubeEdges(outer, front: 1, back: 1, depth: 1)
            for k in 0..<4 {
                edges.append(Edge(a: inner[k], b: inner[(k + 1) % 4], weight: 1))
                edges.append(Edge(a: outer[k], b: inner[k], weight: 0.8))
            }
        } else {
            // Cell-first view of the 4D hypercube: the near cell is the outer cube, the far cell a
            // smaller inner cube sitting deeper (towards the back face) with a shallower depth of its
            // own. Both use the same oblique perspective; 8 connectors join matching vertices.
            let depth = CGVector(dx: 0.36, dy: 0.27)
            let outer = cube(center: .zero, half: 0.62, depth: depth)
            let innerDepth = CGVector(dx: 0.15, dy: 0.11)
            let innerCentroid = CGPoint(x: depth.dx * 0.62, y: depth.dy * 0.62)
            let inner = cube(center: CGPoint(x: innerCentroid.x - innerDepth.dx / 2, y: innerCentroid.y - innerDepth.dy / 2),
                             half: 0.21, depth: innerDepth)
            edges = cubeEdges(outer, front: 1, back: 0.8, depth: 0.85)
                + cubeEdges(inner, front: 0.62, back: 0.55, depth: 0.55)
            for k in 0..<8 {
                edges.append(Edge(a: outer[k], b: inner[k], weight: 0.5))
            }
            nodes = outer.map { ($0, 1) } + inner.map { ($0, 0.65) }
        }

        // Fit the figure's bounding box (plus stroke and node room) into `rect`, centred.
        let points = edges.flatMap { [$0.a, $0.b] }
        let minX = points.map(\.x).min()!, maxX = points.map(\.x).max()!
        let minY = points.map(\.y).min()!, maxY = points.map(\.y).max()!
        let margin = lineWidth * (simplified ? 0.5 : 1.0)
        let scale = (side - 2 * margin) / max(maxX - minX, maxY - minY)
        let mid = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        func place(_ p: CGPoint) -> CGPoint {
            CGPoint(x: rect.midX + (p.x - mid.x) * scale, y: rect.midY + (p.y - mid.y) * scale)
        }
        return Geometry(edges: edges.map { Edge(a: place($0.a), b: place($0.b), weight: $0.weight) },
                        nodes: nodes.map { (place($0.point), $0.weight) },
                        lineWidth: lineWidth)
    }

    /// Stroke outlines grouped by weight (one filled shape per distinct width).
    private static func strokeShapes(_ g: Geometry) -> [CGPath] {
        let weights = Array(Set(g.edges.map(\.weight))).sorted(by: >)
        return weights.map { w in
            let p = CGMutablePath()
            for e in g.edges where e.weight == w {
                p.move(to: e.a)
                p.addLine(to: e.b)
            }
            return p.copy(strokingWithWidth: g.lineWidth * w, lineCap: .round, lineJoin: .round, miterLimit: 10)
        }
    }

    /// Shadow blur is specified in device space, so scale it with the context's CTM.
    private static func deviceScale(_ ctx: CGContext) -> CGFloat {
        let t = ctx.userSpaceToDeviceSpaceTransform
        return max(hypot(t.a, t.b), 0.0001)
    }

    /// Draws the mark centred in `rect`. Colour: neon cyan→violet gradient stroke with glow and vertex
    /// nodes (nodes are dropped under 64 device pixels, the figure is simplified under 48). Monochrome:
    /// the simplified figure in plain black strokes, no gradient or glow (for template images).
    static func draw(in rect: CGRect, ctx: CGContext, monochrome: Bool) {
        let devicePixels = min(rect.width, rect.height) * deviceScale(ctx)
        let g = geometry(in: rect, simplified: monochrome || devicePixels < 48, monochrome: monochrome)
        let shapes = strokeShapes(g)
        ctx.saveGState()
        defer { ctx.restoreGState() }

        if monochrome {
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            for shape in shapes {
                ctx.addPath(shape)
                ctx.fillPath()
            }
            return
        }

        let side = min(rect.width, rect.height)
        let scale = deviceScale(ctx)
        let showNodes = devicePixels >= 64
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let gradient = CGGradient(colorsSpace: space, colors: [cyan, violet] as CFArray, locations: [0.1, 0.8])!
        let start = CGPoint(x: rect.minX, y: rect.maxY), end = CGPoint(x: rect.maxX, y: rect.minY)

        // Vertex nodes: small discs at the sixteen corners.
        let nodes = CGMutablePath()
        if showNodes {
            for n in g.nodes {
                let r = g.lineWidth * 0.95 * n.weight
                nodes.addEllipse(in: CGRect(x: n.point.x - r, y: n.point.y - r, width: 2 * r, height: 2 * r))
            }
        }

        func paintStrokesAndNodes() {
            // Each shape is clipped on its own: one combined clip would cancel where shapes overlap.
            for shape in shapes + (showNodes ? [nodes as CGPath] : []) {
                ctx.saveGState()
                ctx.addPath(shape)
                ctx.clip()
                ctx.drawLinearGradient(gradient, start: start, end: end,
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                ctx.restoreGState()
            }
        }

        // Neon glow: a wide violet halo and a tight cyan one, then the crisp strokes on top.
        for (blur, color) in [(side * 0.10, violet.copy(alpha: 0.7)!), (side * 0.035, cyan.copy(alpha: 0.75)!)] {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: blur * scale, color: color)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            paintStrokesAndNodes()
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
        paintStrokesAndNodes()

        // Bright cores on the vertex nodes.
        if showNodes {
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
            for n in g.nodes {
                let core = g.lineWidth * 0.95 * n.weight * 0.45
                ctx.fillEllipse(in: CGRect(x: n.point.x - core, y: n.point.y - core, width: 2 * core, height: 2 * core))
            }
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
