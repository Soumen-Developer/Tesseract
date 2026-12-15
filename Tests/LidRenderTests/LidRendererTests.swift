import Metal
import simd
import XCTest
@testable import LidRender
import TesseractCore

/// The renderer's contract: the uniform layout, the per-effect pipelines, identity at p = 0 and
/// Duo's hinge-anchored expansion. The Metal tests skip without a device.
final class LidRendererTests: XCTestCase {
    func testUniformLayoutMatchesShader() throws {
        // float progress, blur, time, defocus; float2 resolution, sourceSize; float fadeStart, tilt,
        // referenceAngle, perspective, shadow → 52 bytes, padded to 56 (float2 alignment).
        XCTAssertEqual(MemoryLayout<LidUniforms>.stride, 56)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.progress), 0)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.blur), 4)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.time), 8)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.defocus), 12)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.resolution), 16)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.sourceSize), 24)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.fadeStart), 32)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.tilt), 36)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.referenceAngle), 40)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.perspective), 44)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.shadow), 48)

        // The shader's own view of the struct, from pipeline reflection.
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        let members = try renderer.reflectedUniformMembers()
        XCTAssertEqual(members["progress"], 0)
        XCTAssertEqual(members["blur"], 4)
        XCTAssertEqual(members["time"], 8)
        XCTAssertEqual(members["defocus"], 12)
        XCTAssertEqual(members["resolution"], 16)
        XCTAssertEqual(members["sourceSize"], 24)
        XCTAssertEqual(members["fadeStart"], 32)
        XCTAssertEqual(members["tilt"], 36)
        XCTAssertEqual(members["referenceAngle"], 40)
        XCTAssertEqual(members["perspective"], 44)
        XCTAssertEqual(members["shadow"], 48)
        XCTAssertEqual(try renderer.reflectedUniformSize(), MemoryLayout<LidUniforms>.stride)
        // Tesseract Fold's wireframe buffer: two float4 headers and 32 segments of two float4.
        XCTAssertEqual(try renderer.reflectedFoldSize(), LidTesseract.bufferLength)
        XCTAssertEqual(LidTesseract.bufferLength, 1056)
    }

    /// Every effect: all 20 have their own shader.
    static let writtenEffects: [LidEffect] = [.duo, .fade, .iris, .tilt, .warp, .hologram, .blinds, .eventHorizon,
                                              .tesseractFold, .glassPlane, .matrixRain, .pixelDissolve, .melt, .ripple,
                                              .shatter, .curtain, .ghost, .roll, .shutter, .flex]

    func testEveryEffectIsWritten() {
        XCTAssertEqual(Set(Self.writtenEffects), Set(LidEffect.allCases))
        XCTAssertEqual(LidRenderer.implementedEffects, Set(LidEffect.allCases))
        XCTAssertEqual(LidEffect.allCases.count, 20)
    }

    /// Ghost carries its own Perspective (1.0, Mac Duo's Ghost recording); the other Mac Duo ports
    /// keep the shared 0.7, and the offscreen render passes the same value as a live surface.
    func testGhostUsesItsOwnPerspective() throws {
        XCTAssertEqual(LidRenderer.ghostPerspective, 1.0)
        XCTAssertEqual(LidRenderer.perspective(for: .ghost), LidRenderer.ghostPerspective)
        for effect in LidEffect.allCases where effect != .ghost {
            XCTAssertEqual(LidRenderer.perspective(for: effect), LidRenderer.perspective, "\(effect.name)")
        }
        // The pyramid budget follows Ghost's viewer: a nearer viewer (Perspective 1) minifies the
        // tilted top more than the shared 0.7 at the same tilt, so it never needs fewer levels.
        func levels(_ perspective: Float) -> Int {
            LidRenderer.pyramidLevelsNeeded(.ghost, uniforms: LidUniforms(
                progress: 0.5, blur: 0, time: 0, defocus: 0, resolution: SIMD2(2940, 1912),
                sourceSize: SIMD2(2940, 1912), tilt: 1.2, referenceAngle: 130, perspective: perspective),
                sourceWidth: 2940, sourceHeight: 1912)
        }
        XCTAssertGreaterThanOrEqual(levels(LidRenderer.ghostPerspective), levels(LidRenderer.perspective))
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let source = try structuredSource(device, width: 96, height: 64)
        func ghost(_ perspective: Float) throws -> [UInt8] {
            let target = try XCTUnwrap(device.makeTexture(descriptor: {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: LidRenderer.pixelFormat, width: 96,
                                                                 height: 64, mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]
                d.storageMode = .shared
                return d
            }()))
            let commandBuffer = try XCTUnwrap(renderer.queue.makeCommandBuffer())
            XCTAssertTrue(renderer.encode(into: commandBuffer, source: source, sourceChanged: true, target: target,
                                          effect: .ghost, uniforms: LidUniforms(
                                            progress: 0.5, blur: 0, time: 0, resolution: SIMD2(96, 64),
                                            sourceSize: SIMD2(96, 64), tilt: 0.8, referenceAngle: 130,
                                            perspective: perspective), scratch: LidRenderScratch()))
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            return readBytes(target, bytesPerPixel: 4)
        }
        let offscreen = readBytes(try renderer.renderOffscreen(source: source, effect: .ghost, progress: 0.5, blur: false,
                                                               tilt: 0.8, referenceAngle: 130, width: 96, height: 64),
                                  bytesPerPixel: 4)
        XCTAssertEqual(offscreen, try ghost(LidRenderer.ghostPerspective), "renderOffscreen draws Ghost at Perspective 1")
        XCTAssertNotEqual(offscreen, try ghost(LidRenderer.perspective), "and that differs from the shared 0.7")
    }

    func testAllPipelinesBuild() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        XCTAssertFalse(renderer.isPrepared)
        try renderer.prepareNow()
        XCTAssertTrue(renderer.isPrepared)
        for effect in Self.writtenEffects {
            XCTAssertTrue(LidRenderer.implementedEffects.contains(effect), "\(effect.name)")
            XCTAssertEqual(LidRenderer.shaderEffect(for: effect), effect)
        }
        for effect in LidEffect.allCases {
            XCTAssertNotNil(renderer.pipelineState(for: effect, pixelFormat: LidRenderer.pixelFormat),
                            "\(effect.name) has a pipeline")
            if !LidRenderer.implementedEffects.contains(effect) {
                XCTAssertEqual(LidRenderer.shaderEffect(for: effect), .fade, "\(effect.name) falls back to fade")
            }
        }
    }

    func testWarmUpBuildsInTheBackground() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        renderer.warmUp()
        XCTAssertFalse(renderer.isPrepared, "the warm-up doesn't block the caller")
        try await renderer.prepare()
        XCTAssertTrue(renderer.isPrepared)
    }

    func testEveryEffectIsTransparentAtZero() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let size = 64
        var pixels = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let i = (y * size + x) * 4
                pixels[i] = UInt8(x * 4)              // B
                pixels[i + 1] = UInt8(y * 4)          // G
                pixels[i + 2] = UInt8((x + y) * 2)    // R
            }
        }
        let source = try makeTexture(device, .bgra8Unorm, size, size, bytes: pixels, bytesPerPixel: 4)
        for effect in LidRenderer.implementedEffects.sorted(by: { $0.rawValue < $1.rawValue }) {
            for blur in [false, true] {
                let output = try renderer.renderOffscreen(source: source, effect: effect, progress: 0, blur: blur,
                                                          width: size, height: size)
                let result = readBytes(output, bytesPerPixel: 4)
                XCTAssertEqual(result.max() ?? 255, 0,
                               "\(effect.name) blur=\(blur) at p = 0 is fully transparent (the real desktop shows)")
            }
        }
    }

    func testDuoKeepsHingeAndStretchesTop() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        guard device.supports32BitFloatFiltering else { throw XCTSkip("no 32-bit float filtering") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        // Each texel holds its own UV (x, y) and a constant 1, so (r/b, g/b) recovers the sampled
        // position even where the feathered edge and the shade darken the pixel.
        let size = 64
        var floats = [Float](repeating: 1, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let i = (y * size + x) * 4
                floats[i] = (Float(x) + 0.5) / Float(size)
                floats[i + 1] = (Float(y) + 0.5) / Float(size)
            }
        }
        let bytes = floats.withUnsafeBytes { Array($0) }
        let source = try makeTexture(device, .rgba32Float, size, size, bytes: bytes, bytesPerPixel: 16)
        let p: Float = 0.5
        let output = try renderer.renderOffscreen(source: source, effect: .duo, progress: Double(p), blur: false,
                                                  width: size, height: size, pixelFormat: .rgba32Float)
        let result = readBytes(output, bytesPerPixel: 16).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        func sampled(_ x: Int, _ y: Int) -> (x: Float, y: Float, strength: Float) {
            let i = (y * size + x) * 4
            return (result[i] / result[i + 2], result[i + 1] / result[i + 2], result[i + 2])
        }
        func expansion(_ height: Float) -> Float { 1 + p * (0.12 + 0.48 * height) }

        // The hinge (bottom centre) stays put.
        let bottom = sampled(size / 2, size - 1)
        let screenX = (Float(size / 2) + 0.5) / Float(size)
        let screenY = (Float(size - 1) + 0.5) / Float(size)
        XCTAssertEqual(bottom.x, screenX, accuracy: 0.02)
        XCTAssertEqual(bottom.y, screenY, accuracy: 0.02)
        XCTAssertGreaterThan(bottom.strength, 0.95, "the hinge row is neither feathered nor shaded away")

        // The top centre reads the source at 1 - 1/expansion(top): content stretches up and out.
        let top = sampled(size / 2, 0)
        XCTAssertEqual(top.y, 1 - 1 / expansion(1), accuracy: 1 / Float(size))
        XCTAssertEqual(top.x, screenX, accuracy: 1 / Float(size))
        XCTAssertGreaterThan(top.strength, 0, "the top row is darkened, not cut")
        XCTAssertLessThan(top.strength, 0.5, "the top edge is feathered toward black")
    }

    func testDuoFadesToBlackNearTheEnd() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let size = 32
        let pixels = [UInt8](repeating: 200, count: size * size * 4)
        let source = try makeTexture(device, .bgra8Unorm, size, size, bytes: pixels, bytesPerPixel: 4)
        // Glass Plane ends on a dark frosted pane instead (below); Tilt on its leaned-back panel.
        for effect in LidRenderer.implementedEffects where effect != .tilt && effect != .glassPlane {
            let output = try renderer.renderOffscreen(source: source, effect: effect, progress: 1, blur: true,
                                                      width: size, height: size)
            let result = readBytes(output, bytesPerPixel: 4)
            let brightest = stride(from: 0, to: result.count, by: 4).map { max(result[$0], result[$0 + 1], result[$0 + 2]) }.max() ?? 255
            XCTAssertEqual(brightest, 0, "\(effect.name) is black at p = 1")
        }
        let glass = readBytes(try renderer.renderOffscreen(source: source, effect: .glassPlane, progress: 1, blur: true,
                                                           width: size, height: size), bytesPerPixel: 4)
        let centre = (size / 2 * size + size / 2) * 4
        XCTAssertGreaterThan(glass[centre + 1], 40, "glass plane at p = 1 is a dark pane, not black")
        XCTAssertLessThan(glass[centre + 1], 120, "and darker than the picture (200)")
    }

    /// A structured 2940×1912-like picture at a small size: gradients both ways, a checker and a
    /// bright square, so any change in geometry or colour shows.
    private func structuredSource(_ device: MTLDevice, width: Int, height: Int) throws -> MTLTexture {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4
                let checker = ((x / 8) + (y / 8)) % 2 == 0
                pixels[i] = UInt8(x * 255 / max(width - 1, 1))                    // B
                pixels[i + 1] = UInt8(y * 255 / max(height - 1, 1))               // G
                pixels[i + 2] = checker ? 220 : 40                                  // R
                if abs(x - width / 2) < width / 8, abs(y - height / 2) < height / 8 {
                    pixels[i] = 250; pixels[i + 1] = 250; pixels[i + 2] = 250
                }
            }
        }
        return try makeTexture(device, .bgra8Unorm, width, height, bytes: pixels, bytesPerPixel: 4)
    }

    func testEveryEffectIsIdentityAtZero() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let width = 96, height = 64
        let source = try structuredSource(device, width: width, height: height)
        let expected = readBytes(source, bytesPerPixel: 4)
        // At p = 0 the output is transparent (the fade-in), so look at the effect itself just past
        // 0 with the fade-in moved out of the way (fadeStart −1: fully opaque): it must be the
        // source, pixel for pixel (within rounding).
        for effect in Self.writtenEffects {
            for blur in [false, true] {
                for time: Float in [0, 7.3] {
                    let output = try renderer.renderOffscreen(source: source, effect: effect, progress: 1e-6,
                                                              blur: blur, time: time, fadeStart: -1,
                                                              width: width, height: height)
                    let result = readBytes(output, bytesPerPixel: 4)
                    var worst = 0
                    for i in 0..<result.count { worst = max(worst, abs(Int(result[i]) - Int(expected[i]))) }
                    XCTAssertLessThanOrEqual(worst, 2, "\(effect.name) blur=\(blur) t=\(time) is the source at p → 0")
                }
            }
        }
    }

    func testEffectsChangeOutputAtHalf() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let width = 96, height = 64
        let source = try structuredSource(device, width: width, height: height)
        let expected = readBytes(source, bytesPerPixel: 4)
        for effect in Self.writtenEffects {
            let output = try renderer.renderOffscreen(source: source, effect: effect, progress: 0.5, blur: true,
                                                      time: 1, width: width, height: height)
            let result = readBytes(output, bytesPerPixel: 4)
            var changed = 0
            for pixel in 0..<(width * height) {
                let i = pixel * 4
                let difference = (0..<3).map { abs(Int(result[i + $0]) - Int(expected[i + $0])) }.max() ?? 0
                if difference > 8 { changed += 1 }
            }
            XCTAssertGreaterThan(Double(changed) / Double(width * height), 0.02,
                                 "\(effect.name) at p = 0.5 changes more than 2 % of the pixels")
        }
    }

    func testEffectsDependOnlyOnProgressAndTime() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let source = try structuredSource(device, width: 96, height: 64)
        for effect in Self.writtenEffects {
            func render() throws -> [UInt8] {
                readBytes(try renderer.renderOffscreen(source: source, effect: effect, progress: 0.6, blur: true,
                                                       time: 2.5, width: 96, height: 64), bytesPerPixel: 4)
            }
            XCTAssertEqual(try render(), try render(), "\(effect.name) draws the same frame for the same p and time")
        }
    }

    func testHologramFlickersWithTime() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let source = try structuredSource(device, width: 96, height: 64)
        let frames = try (0..<6).map { n in
            readBytes(try renderer.renderOffscreen(source: source, effect: .hologram, progress: 0.5, blur: false,
                                                   time: Float(n) * 0.37, width: 96, height: 64), bytesPerPixel: 4)
        }
        XCTAssertGreaterThan(Set(frames).count, 1, "the hologram is animated by time")
    }

    func testTesseractWireframeIsAHypercubeAroundTheIrisCentre() {
        XCTAssertEqual(LidTesseract.vertices.count, 16)
        XCTAssertEqual(LidTesseract.edges.count, 32)
        for (a, b) in LidTesseract.edges {
            let difference = LidTesseract.vertices[a] - LidTesseract.vertices[b]
            XCTAssertEqual(difference.indices.filter { difference[$0] != 0 }.count, 1, "an edge changes one axis")
        }
        let resolution = SIMD2<Float>(2940, 1912)
        XCTAssertTrue(LidTesseract.segments(progress: 0, time: 0, resolution: resolution).isEmpty)
        XCTAssertEqual(LidTesseract.buffer(progress: 0, time: 0, resolution: resolution)[1].x, 0, "no segments at p = 0")
        let centre = SIMD2<Float>(0.5, 0.6) * resolution
        let r = LidTesseract.farthestCorner(resolution: resolution)
        func extent(_ p: Float) -> Float {
            LidTesseract.segments(progress: p, time: 0, resolution: resolution)
                .flatMap { [$0.a, $0.b] }.map { simd_length($0 - centre) }.max() ?? 0
        }
        XCTAssertLessThan(extent(0.1), extent(0.5), "the figure grows with p")
        XCTAssertLessThan(extent(0.5), extent(1))
        XCTAssertLessThan(extent(1), 0.45 * r * 1.05, "and spans about 0.45 R at p = 1")
        XCTAssertGreaterThan(extent(1), 0.45 * r * 0.5)
        let segments = LidTesseract.segments(progress: 0.7, time: 1, resolution: resolution)
        XCTAssertEqual(segments.count, 32)
        for segment in segments {
            XCTAssertTrue((0...1).contains(segment.toneA) && (0...1).contains(segment.toneB))
            XCTAssertTrue((0...1).contains(segment.brightnessA) && (0...1).contains(segment.brightnessB))
        }
        let words = LidTesseract.buffer(progress: 0.7, time: 1, resolution: resolution)
        XCTAssertEqual(words.count * 16, LidTesseract.bufferLength)
        XCTAssertEqual(words[1].x, 32)
        for segment in segments {
            for end in [segment.a, segment.b] {
                XCTAssertTrue(end.x >= words[0].x && end.y >= words[0].y && end.x <= words[0].z && end.y <= words[0].w,
                              "every end lies inside the glow's bounds")
            }
        }
        // The fold turns: the figure's shape (its ends relative to the centre, divided by its
        // size p) changes with p, not just its size.
        func shape(_ p: Float) -> [SIMD2<Float>] {
            LidTesseract.segments(progress: p, time: 0, resolution: resolution).map { ($0.a - centre) / p }
        }
        let moved = zip(shape(0.3), shape(0.6)).map { simd_length($0 - $1) }.max() ?? 0
        XCTAssertGreaterThan(moved, 0.05 * r, "the x–w turn reshapes the wireframe")
    }

    func testFoldProjectionWritesIntoTheScratchInPlace() throws {
        // The per-frame projection runs on the display clock's thread: it writes into the
        // scratch's one fixed buffer (allocated with the scratch), never into a new one.
        let resolution = SIMD2<Float>(2940, 1912)
        let scratch = LidRenderScratch()
        let address = scratch.foldWords
        for frame in 0..<1000 {
            LidTesseract.write(progress: Float(frame % 100 + 1) / 100, time: Float(frame) / 60, resolution: resolution,
                               into: scratch.foldWords)
            XCTAssertEqual(scratch.foldWords, address)
            if frame % 250 == 0 {
                let p = Float(frame % 100 + 1) / 100, t = Float(frame) / 60
                let written = Array(UnsafeBufferPointer(start: scratch.foldWords, count: LidTesseract.wordCount))
                XCTAssertEqual(written, LidTesseract.buffer(progress: p, time: t, resolution: resolution),
                               "the in-place write is the same projection")
            }
        }
        XCTAssertEqual(scratch.foldWords[1].x, 32)
        LidTesseract.write(progress: 0, time: 0, resolution: resolution, into: scratch.foldWords)
        XCTAssertEqual(scratch.foldWords[1].x, 0, "no segments at p = 0")
        // The edges come out in `edges` order, from the same vertices.
        XCTAssertEqual(LidTesseract.vertices, (0..<16).map(LidTesseract.vertex))

        // The renderer encodes through the caller's scratch, and other effects leave a count of 0.
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let source = try structuredSource(device, width: 96, height: 64)
        let drawn = LidRenderScratch()
        let drawnAddress = drawn.foldWords
        for p in [0.3, 0.6, 0.9] {
            _ = try renderer.renderOffscreen(source: source, effect: .tesseractFold, progress: p, blur: true,
                                             width: 96, height: 64, scratch: drawn)
            XCTAssertEqual(drawn.foldWords, drawnAddress)
            XCTAssertEqual(drawn.foldWords[1].x, 32)
        }
        _ = try renderer.renderOffscreen(source: source, effect: .iris, progress: 0.5, blur: false,
                                         width: 96, height: 64, scratch: drawn)
        XCTAssertEqual(drawn.foldWords[1].x, 0)
    }

    func testPyramidHalvesLargeSourcesBeforeLevelZero() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        // 6400 px wide: level 0 is 1600 px, a 4x reduction, so one halving (3200) comes first.
        let width = 6400, height = 40
        let source = try makeTexture(device, .bgra8Unorm, width, height,
                                     bytes: [UInt8](repeating: 90, count: width * height * 4), bytesPerPixel: 4)
        let scratch = LidRenderScratch()
        _ = try renderer.renderOffscreen(source: source, effect: .duo, progress: 0.5, blur: true,
                                         width: 64, height: 64, scratch: scratch)
        XCTAssertEqual(scratch.pyramidSize?.width, LidRenderer.maxPyramidDimension)
        XCTAssertEqual(scratch.reductionSizes.map(\.width), [3200])
        // At most 2x: no halvings.
        let small = try makeTexture(device, .bgra8Unorm, 3000, 20,
                                    bytes: [UInt8](repeating: 90, count: 3000 * 20 * 4), bytesPerPixel: 4)
        let smallScratch = LidRenderScratch()
        _ = try renderer.renderOffscreen(source: small, effect: .duo, progress: 0.5, blur: true,
                                         width: 64, height: 64, scratch: smallScratch)
        XCTAssertEqual(smallScratch.reductionSizes.count, 0)
    }

    func testEveryEffectFadesInTransparentlyOverTheFirstFivePercent() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let size = 32
        let pixels = [UInt8](repeating: 200, count: size * size * 4)
        let source = try makeTexture(device, .bgra8Unorm, size, size, bytes: pixels, bytesPerPixel: 4)
        // Premultiplied with alpha smoothstep(0, 0.05, p): at p = 0.002 every effect is nearly
        // transparent (alpha under 1 %), so the real desktop shows through.
        let a002 = 0.002 / 0.05
        let alpha002 = a002 * a002 * (3 - 2 * a002)
        for effect in LidEffect.allCases {
            let output = try renderer.renderOffscreen(source: source, effect: effect, progress: 0.002, blur: true,
                                                      width: size, height: size)
            let result = readBytes(output, bytesPerPixel: 4)
            let alphas = stride(from: 3, to: result.count, by: 4).map { Double(result[$0]) / 255 }
            XCTAssertEqual(alphas.max() ?? 1, alpha002, accuracy: 1.5 / 255, "\(effect.name) alpha at p = 0.002")
            XCTAssertLessThanOrEqual(result.max() ?? 255, 3, "\(effect.name): premultiplied, nearly nothing drawn")
        }
        // Fade mixes 200 toward black by p: at p = 0.05 the full effect, opaque (190); halfway in
        // at p = 0.025 (alpha 0.5, the effect's 195 premultiplied: 97.5).
        func fade(_ p: Double) throws -> (color: Int, alpha: Int) {
            let output = try renderer.renderOffscreen(source: source, effect: .fade, progress: p, blur: false,
                                                      width: size, height: size)
            let bytes = readBytes(output, bytesPerPixel: 4)
            let i = (size * size / 2 + size / 2) * 4
            return (Int(bytes[i + 1]), Int(bytes[i + 3]))
        }
        XCTAssertEqual(Double(try fade(0.05).color), 190, accuracy: 1)
        XCTAssertEqual(try fade(0.05).alpha, 255)
        XCTAssertEqual(Double(try fade(0.025).color), 97.5, accuracy: 1)
        XCTAssertEqual(Double(try fade(0.025).alpha), 127.5, accuracy: 1)
        XCTAssertEqual(Double(try fade(0.5).color), 100, accuracy: 1)
    }

    func testDuoBlurFollowsTheGivenDefocus() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        // Vertical 4 px stripes: sharp, a row spans 0...255; blurred, it flattens.
        let size = 128
        var pixels = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size where (x / 4) % 2 == 0 {
                let i = (y * size + x) * 4
                pixels[i] = 0; pixels[i + 1] = 0; pixels[i + 2] = 0
            }
        }
        let source = try makeTexture(device, .bgra8Unorm, size, size, bytes: pixels, bytesPerPixel: 4)
        func contrast(defocus: Double?) throws -> Int {
            let output = try renderer.renderOffscreen(source: source, effect: .duo, progress: 0.5, blur: true,
                                                      defocus: defocus, width: size, height: size)
            let result = readBytes(output, bytesPerPixel: 4)
            // A third down, mid-width, where the expansion and the mask leave the pattern visible.
            let y = size / 3
            let row = (size / 2 - 8)..<(size / 2 + 8)
            let values = row.map { Int(result[(y * size + $0) * 4 + 1]) }
            return (values.max() ?? 0) - (values.min() ?? 0)
        }
        let none = try contrast(defocus: 0)
        let full = try contrast(defocus: 1)
        let fallback = try contrast(defocus: nil)
        XCTAssertLessThan(full, none, "more defocus, more blur")
        XCTAssertLessThan(full, none / 2, "defocus 1 at p = 0.5 is a strong blur")
        XCTAssertGreaterThan(none, 150, "defocus 0 keeps the stripes sharp")
        XCTAssertLessThan(fallback, none, "without a defocus the fallback pow(p, 0.7) blurs too")
    }

    func testDuoBuildsNoPyramidWithoutDefocusAndOnlyTheLevelsItsBlurNeeds() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let width = 1470, height = 956   // the Whole-desktop capture size
        let source = try makeTexture(device, .bgra8Unorm, width, height,
                                     bytes: [UInt8](repeating: 90, count: width * height * 4), bytesPerPixel: 4)
        func levels(defocus: Double?) throws -> Int {
            let scratch = LidRenderScratch()
            _ = try renderer.renderOffscreen(source: source, effect: .duo, progress: 0.5, blur: true, defocus: defocus,
                                             width: 64, height: 64, scratch: scratch)
            return scratch.builtLevels
        }
        XCTAssertEqual(try levels(defocus: 0), 0, "no defocus: no pyramid at all")
        let faint = try levels(defocus: 0.05)
        let full = try levels(defocus: 1)
        XCTAssertGreaterThan(faint, 0)
        XCTAssertLessThan(faint, full, "a faint blur builds fewer levels")
        XCTAssertLessThanOrEqual(full, LidRenderer.pyramidLevels)
        XCTAssertEqual(try levels(defocus: nil), LidRenderer.pyramidLevelsNeeded(
            .duo, uniforms: LidUniforms(progress: 0.5, blur: LidRenderer.blurSoftness, time: 0,
                                        resolution: SIMD2(64, 64), sourceSize: SIMD2(Float(width), Float(height))),
            sourceWidth: width, sourceHeight: height), "the fallback pow(p, 0.7) as well")
        // Blur off, Iris and Fade read no pyramid; Tilt reads them all.
        var uniforms = LidUniforms(progress: 0.5, blur: 0, time: 0, defocus: 1, resolution: SIMD2(64, 64),
                                   sourceSize: SIMD2(Float(width), Float(height)))
        XCTAssertEqual(LidRenderer.pyramidLevelsNeeded(.duo, uniforms: uniforms, sourceWidth: width, sourceHeight: height), 0)
        uniforms.blur = LidRenderer.blurSoftness
        XCTAssertEqual(LidRenderer.pyramidLevelsNeeded(.iris, uniforms: uniforms, sourceWidth: width, sourceHeight: height), 0)
        XCTAssertEqual(LidRenderer.pyramidLevelsNeeded(.fade, uniforms: uniforms, sourceWidth: width, sourceHeight: height), 0)
        XCTAssertEqual(LidRenderer.pyramidLevelsNeeded(.tilt, uniforms: uniforms, sourceWidth: width, sourceHeight: height),
                       LidRenderer.pyramidLevels)
        // The Mac Duo ports: Roll's edge-on rim reads them all; Shutter with no defocus none;
        // Ghost and Flex as their largest sigma needs.
        XCTAssertEqual(LidRenderer.pyramidLevelsNeeded(.roll, uniforms: uniforms, sourceWidth: width, sourceHeight: height),
                       LidRenderer.pyramidLevels)
        XCTAssertGreaterThan(LidRenderer.pyramidLevelsNeeded(.ghost, uniforms: uniforms, sourceWidth: width,
                                                             sourceHeight: height), 0)
        XCTAssertGreaterThan(LidRenderer.pyramidLevelsNeeded(.flex, uniforms: uniforms, sourceWidth: width,
                                                            sourceHeight: height), 0)
        uniforms.defocus = 0
        XCTAssertEqual(LidRenderer.pyramidLevelsNeeded(.shutter, uniforms: uniforms, sourceWidth: width,
                                                       sourceHeight: height), 0)
    }

    func testGhostFollowsTheGivenTiltAndReference() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let width = 96, height = 64
        let source = try structuredSource(device, width: width, height: height)
        func render(tilt: Double?, reference: Double = 105) throws -> [UInt8] {
            readBytes(try renderer.renderOffscreen(source: source, effect: .ghost, progress: 0.5, blur: false,
                                                   defocus: 0, tilt: tilt, referenceAngle: reference,
                                                   width: width, height: height), bytesPerPixel: 4)
        }
        // Tilt 0: the exact passthrough (only the shared fade-in, full at p = 0.5).
        let flat = try render(tilt: 0)
        let expected = readBytes(source, bytesPerPixel: 4)
        var worst = 0
        for i in 0..<flat.count { worst = max(worst, abs(Int(flat[i]) - Int(expected[i]))) }
        XCTAssertLessThanOrEqual(worst, 2, "no tilt, no change: the plane is the desktop")
        // A real tilt narrows the top into a trapezoid: the top corners go black.
        let tilted = try render(tilt: 50 * .pi / 180)
        XCTAssertEqual(tilted[0..<3].max() ?? 255, 0, "the top-left corner is outside the tilted plane")
        XCTAssertNotEqual(tilted, try render(tilt: 50 * .pi / 180, reference: 135), "the viewer follows the reference")
        XCTAssertEqual(try render(tilt: nil), try render(tilt: 0.5 * .pi / 2), "no tilt given: p · π/2, as in Mac Duo")
    }

    /// Shatter cuts each shard out of the screen with its eight neighbours' cracks only. That is
    /// its true Voronoi cell only if every shard of the fixed jittered grid is local: check that
    /// exactly one shard passes the eight-neighbour test at every point (the nearest of all 36
    /// seeds), that it lies in the point's column or next to it, within 0.75 diagonals of its seed
    /// and within 0.6 of a cell above and 1.6 below its row's top edge.
    func testShatterShardsAreLocal() {
        XCTAssertLessThanOrEqual(LidShatter.bufferLength, 4096, "small enough for setFragmentBytes")
        XCTAssertEqual(LidShatter.bufferLength, 4032, "36 shards + 216 crack words, as LidShards")
        XCTAssertTrue(LidShaders.source.contains("sizeof(LidShards) == \(LidShatter.bufferLength)"),
                      "the shader's static_assert reads the Swift size")
        let resolution = SIMD2<Float>(2940, 1912)
        let seeds = (0..<LidShatter.shardCount).map { LidShatter.seed($0, resolution: resolution) }
        let cell = SIMD2<Float>(2940, 1912) / SIMD2(9, 4)
        let reach = 0.75 * simd_length(cell)
        var failures = 0
        for y in stride(from: Float(0.5), to: 1912, by: 7) {
            for x in stride(from: Float(0.5), to: 2940, by: 7) {
                let point = SIMD2(x, y)
                let distances = seeds.map { simd_distance_squared($0, point) }
                let nearest = distances.indices.min { distances[$0] < distances[$1] }!
                let (i, j) = (nearest % 9, nearest / 9)
                // The shader's test: nearer its own seed than each of its eight neighbours'.
                let passing = (0..<LidShatter.shardCount).filter { n in
                    let (ni, nj) = (n % 9, n / 9)
                    for oj in max(nj - 1, 0)...min(nj + 1, 3) {
                        for oi in max(ni - 1, 0)...min(ni + 1, 8) where (oi != ni || oj != nj)
                            && distances[oj * 9 + oi] < distances[n] { return false }
                    }
                    return true
                }
                if passing != [nearest] || abs(min(Int(x / cell.x), 8) - i) > 1
                    || distances[nearest].squareRoot() >= reach
                    || y <= (Float(j) - 0.6) * cell.y || y >= (Float(j) + 1.6) * cell.y {
                    failures += 1
                }
            }
        }
        XCTAssertEqual(failures, 0, "every shard is local")
        // The layout is fixed and per-shard: falls grow with p², turns stay within ±40 p degrees.
        let words = UnsafeMutablePointer<SIMD4<Float>>.allocate(capacity: LidShatter.wordCount)
        defer { words.deallocate() }
        LidShatter.write(progress: 0, resolution: resolution, into: words)
        for n in 0..<LidShatter.shardCount {
            XCTAssertEqual(words[n].z, 0, "no fall at p = 0")
            XCTAssertEqual(words[n].w, 0, "no turn at p = 0")
        }
        LidShatter.write(progress: 1, resolution: resolution, into: words)
        let cracks = UnsafeRawPointer(words.advanced(by: LidShatter.shardCount)).assumingMemoryBound(to: Float.self)
        for n in 0..<LidShatter.shardCount {
            XCTAssertEqual(SIMD2(words[n].x, words[n].y), seeds[n])
            XCTAssertGreaterThanOrEqual(words[n].z, 0.5 * 1912)
            XCTAssertLessThanOrEqual(words[n].z, 1.5 * 1912)
            XCTAssertLessThanOrEqual(abs(words[n].w), sin(40 * Float.pi / 180) + 1e-5)
            // Each crack is the bisector with a neighbour: the midpoint lies on it.
            let (i, j) = (n % 9, n / 9)
            for (k, offset) in LidShatter.neighbours.enumerated() {
                let normal = SIMD2(cracks[n * 24 + k * 3], cracks[n * 24 + k * 3 + 1])
                let distance = cracks[n * 24 + k * 3 + 2]
                let (ni, nj) = (i + offset.0, j + offset.1)
                guard ni >= 0, nj >= 0, ni < 9, nj < 4 else {
                    XCTAssertGreaterThan(distance, 1e8, "no neighbour: no crack")
                    continue
                }
                let middle = 0.5 * (seeds[nj * 9 + ni] - seeds[n])
                XCTAssertEqual(simd_length(normal), 1, accuracy: 1e-5)
                XCTAssertEqual(distance - simd_dot(middle, normal), 0, accuracy: 1e-2)
            }
        }
    }

    /// Shatter's shard triangles: at p = 0 they tile the screen (grown by a pixel on every side)
    /// exactly once, every corner is on its shard's side of each crack, and the shards are listed
    /// back to front (rows top to bottom, each row right to left), as the blend needs.
    func testShatterGeometryTilesTheScreenBackToFront() {
        for resolution in [SIMD2<Float>(2940, 1912), SIMD2<Float>(1470, 956)] {
            let corners = LidShatter.geometry(resolution: resolution)
            XCTAssertEqual(corners.count % 3, 0)
            let unit = resolution.y / 1912
            let screen = resolution / unit
            let margin = 1 / unit
            var area: Float = 0
            var order: [Int] = []
            for t in stride(from: 0, to: corners.count, by: 3) {
                let n = Int(corners[t].z)
                XCTAssertTrue(corners[t + 1].z == corners[t].z && corners[t + 2].z == corners[t].z)
                if order.last != n { order.append(n) }
                let a = SIMD2(corners[t].x, corners[t].y), b = SIMD2(corners[t + 1].x, corners[t + 1].y)
                let c = SIMD2(corners[t + 2].x, corners[t + 2].y)
                let ab = b - a, ac = c - a
                area += abs(ab.x * ac.y - ab.y * ac.x) / 2
                let seed = LidShatter.seed(n, resolution: resolution)
                for corner in [a, b, c] {
                    let q = corner + seed
                    XCTAssertTrue(q.x >= -margin - 0.01 && q.y >= -margin - 0.01
                                  && q.x <= screen.x + margin + 0.01 && q.y <= screen.y + margin + 0.01)
                    for other in 0..<LidShatter.shardCount where other != n {
                        let (i, j) = (n % 9, n / 9), (oi, oj) = (other % 9, other / 9)
                        guard abs(oi - i) <= 1, abs(oj - j) <= 1 else { continue }
                        let o = LidShatter.seed(other, resolution: resolution)
                        XCTAssertLessThanOrEqual(simd_distance(q, seed), simd_distance(q, o) + 0.01,
                                                 "a corner of shard \(n) is nearer shard \(other)")
                    }
                }
            }
            let expected = (screen.x + 2 * margin) * (screen.y + 2 * margin)
            XCTAssertEqual(area, expected, accuracy: expected * 1e-4, "the shards tile the screen once")
            XCTAssertEqual(order, LidShatter.drawOrder)
            XCTAssertEqual(Array(order.prefix(2)), [8, 7], "the top row first, right to left")
            XCTAssertEqual(order.last, 27, "the bottom-left shard last, in front")
        }
    }

    /// Pixel Dissolve's table covers every block a pixel's cell, or a block falling onto it, can
    /// be in (the shader also clamps), at both modes' sizes; the grid's layout matches the shader's.
    func testDissolveGridCoversEveryBlockTheShaderReads() {
        XCTAssertEqual(MemoryLayout<LidDissolve.Grid>.size, 20, "four ints and a float, as LidDissolveGrid")
        XCTAssertEqual(LidDissolve.gridProgressOffset, 16)
        XCTAssertTrue(LidShaders.source.contains("sizeof(LidDissolveGrid) == \(LidDissolve.gridLength)"),
                      "the shader's static_assert reads the Swift size")
        XCTAssertTrue(LidShaders.source.contains("progress) == \(LidDissolve.gridProgressOffset)"),
                      "and the Swift offset of progress")
        for resolution in [SIMD2<Float>(2940, 1912), SIMD2<Float>(1470, 956), SIMD2<Float>(1280, 800)] {
            let grid = LidDissolve.grid(resolution: resolution, progress: 0.5)
            let unit = resolution.y / 1912
            let anchor = SIMD2((0.5 * resolution.x).rounded(.down), resolution.y)
            let block = 48 * unit
            for p in stride(from: Float(0), through: 1, by: 0.05) {
                let size = 1 + 47 * p * unit
                let reach = min(12, Int(0.3 * p * resolution.y / block) + 1)
                for x in [Float(0.5), resolution.x / 2, resolution.x - 0.5] {
                    for y in [Float(0.5), resolution.y / 2, resolution.y - 0.5] {
                        let cx = anchor.x + (((x - anchor.x) / size).rounded(.down) + 0.5) * size
                        let cy = anchor.y + (((y - anchor.y) / size).rounded(.down) + 0.5) * size
                        let bx = Int32(((cx - anchor.x) / block).rounded(.down))
                        let by = Int32(((cy - anchor.y) / block).rounded(.down))
                        XCTAssertTrue(bx >= grid.firstColumn && bx < grid.firstColumn + grid.columns)
                        XCTAssertTrue(by - Int32(reach) >= grid.firstRow && by < 0, "rows \(by) - \(reach)")
                    }
                }
            }
        }
    }

    /// `--render-lid-frames`' optional progress list: numbers only, each clamped to 0...1, so an
    /// image path (the other optional argument) is never taken for one.
    func testFrameDumpProgressList() {
        XCTAssertEqual(LidFrameDump.progressList("0.15,0.4,0.7,0.95"), [0.15, 0.4, 0.7, 0.95])
        XCTAssertEqual(LidFrameDump.progressList(" 0.2 , 0.6 "), [0.2, 0.6])
        XCTAssertEqual(LidFrameDump.progressList("0.5"), [0.5])
        XCTAssertNil(LidFrameDump.progressList("a,0.5"), "every item must be a number")
        XCTAssertNil(LidFrameDump.progressList(""), "an empty list isn't a list")
        XCTAssertNil(LidFrameDump.progressList(","))
        XCTAssertNil(LidFrameDump.progressList("0.5,nan"), "not finite")
        XCTAssertEqual(LidFrameDump.progressList("-0.5,1.5,0.25"), [0, 1, 0.25], "out-of-range values are clamped")
        XCTAssertNil(LidFrameDump.progressList("/Users/me/Pictures/desk.png"), "an image path is left alone")
        XCTAssertNil(LidFrameDump.progressList("~/shots/frame,1.png"))
        XCTAssertNil(LidFrameDump.progressList("desk.jpg"))
    }

    // MARK: - Helpers

    /// `pyramidLevelsNeeded` mirrors each shader's blur math; if it ever says fewer levels than a
    /// shader reads, that shader's blur is cut short (sampling clamps to the last level built).
    /// So every effect that reads the pyramid, drawn with the levels it asks for, must match the
    /// same frame drawn with every level, at a few progress values, blur and defocus on, from a
    /// fine checkerboard (where any missing level shows) at a quarter of the source's size (so the
    /// minification bounds count too). Below `minimumPyramidSigma` no level is built by design and
    /// the shader's LOD of at most 0.1 reads the sharp source instead: a little more slack there.
    func testPyramidLevelsNeededCoversWhatEachShaderReads() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let width = 1470, height = 956
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width where (x / 3 + y / 3) % 2 == 0 {
                let i = (y * width + x) * 4
                bytes[i] = 255; bytes[i + 1] = 230; bytes[i + 2] = 200; bytes[i + 3] = 255
            }
            for x in 0..<width where (x / 3 + y / 3) % 2 == 1 { bytes[(y * width + x) * 4 + 3] = 255 }
        }
        let source = try makeTexture(device, .bgra8Unorm, width, height, bytes: bytes, bytesPerPixel: 4)
        let effects = LidEffect.allCases.filter { LidRenderer.usesPyramid($0, blur: LidRenderer.blurSoftness) }
        XCTAssertGreaterThanOrEqual(effects.count, 10)
        var worst: (effect: LidEffect, p: Double, diff: Int)?
        for effect in effects {
            for p in [0.1, 0.3, 0.5, 0.7, 0.9] {
                func render(all: Bool) throws -> (bytes: [UInt8], levels: Int) {
                    let scratch = LidRenderScratch()
                    if all { scratch.minimumLevels = LidRenderer.pyramidLevels }
                    let out = try renderer.renderOffscreen(source: source, effect: effect, progress: p, blur: true,
                                                           defocus: min(1, p * 1.2), width: 368, height: 239,
                                                           scratch: scratch)
                    return (readBytes(out, bytesPerPixel: 4), scratch.builtLevels)
                }
                let asked = try render(all: false), reference = try render(all: true)
                var diff = 0
                for i in asked.bytes.indices { diff = max(diff, abs(Int(asked.bytes[i]) - Int(reference.bytes[i]))) }
                if diff > (worst?.diff ?? 0) { worst = (effect, p, diff) }
                XCTAssertLessThanOrEqual(diff, asked.levels == 0 ? 8 : 3,
                                         "\(effect.name) at p = \(p): fewer levels (\(asked.levels)) than the shader reads")
            }
        }
        if let worst { print("pyramid tie: worst \(worst.effect.name) p=\(worst.p) diff=\(worst.diff)/255") }
    }

    private func makeTexture(_ device: MTLDevice, _ format: MTLPixelFormat, _ width: Int, _ height: Int,
                             bytes: [UInt8], bytesPerPixel: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        bytes.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: width * bytesPerPixel)
        }
        return texture
    }

    private func readBytes(_ texture: MTLTexture, bytesPerPixel: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * bytesPerPixel)
        bytes.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: texture.width * bytesPerPixel,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        return bytes
    }
}
