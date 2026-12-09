import Metal
import XCTest
@testable import LidRender
import TesseractCore

/// The renderer's contract: the uniform layout, the per-effect pipelines, identity at p = 0 and
/// Duo's hinge-anchored expansion. The Metal tests skip without a device.
final class LidRendererTests: XCTestCase {
    func testUniformLayoutMatchesShader() throws {
        // float progress, blur, time, defocus; float2 resolution, sourceSize → 32 bytes.
        XCTAssertEqual(MemoryLayout<LidUniforms>.stride, 32)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.progress), 0)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.blur), 4)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.time), 8)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.defocus), 12)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.resolution), 16)
        XCTAssertEqual(MemoryLayout<LidUniforms>.offset(of: \.sourceSize), 24)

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
        XCTAssertEqual(try renderer.reflectedUniformSize(), MemoryLayout<LidUniforms>.stride)
    }

    func testAllPipelinesBuild() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        XCTAssertFalse(renderer.isPrepared)
        try renderer.prepareNow()
        XCTAssertTrue(renderer.isPrepared)
        for effect in [LidEffect.duo, .fade, .iris, .tilt] {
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

    func testEveryEffectIsIdentityAtZero() throws {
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
                var worst = 0
                for i in 0..<result.count where i % 4 != 3 {
                    worst = max(worst, abs(Int(result[i]) - Int(pixels[i])))
                }
                XCTAssertLessThanOrEqual(worst, 1, "\(effect.name) blur=\(blur) at p = 0 differs by \(worst)/255")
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
        for effect in LidRenderer.implementedEffects where effect != .tilt {
            let output = try renderer.renderOffscreen(source: source, effect: effect, progress: 1, blur: true,
                                                      width: size, height: size)
            let result = readBytes(output, bytesPerPixel: 4)
            let brightest = stride(from: 0, to: result.count, by: 4).map { max(result[$0], result[$0 + 1], result[$0 + 2]) }.max() ?? 255
            XCTAssertEqual(brightest, 0, "\(effect.name) is black at p = 1")
        }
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

    func testEveryEffectFadesInOverTheFirstFivePercent() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let size = 32
        let pixels = [UInt8](repeating: 200, count: size * size * 4)
        let source = try makeTexture(device, .bgra8Unorm, size, size, bytes: pixels, bytesPerPixel: 4)
        // smoothstep(0, 0.05, p) of the effect over the plain capture: at p = 0.002 the effect has
        // under 1 % strength, so even Duo's black feathered top row is still the picture.
        for effect in LidEffect.allCases {
            let output = try renderer.renderOffscreen(source: source, effect: effect, progress: 0.002, blur: true,
                                                      width: size, height: size)
            let result = readBytes(output, bytesPerPixel: 4)
            var worst = 0
            for i in 0..<result.count where i % 4 != 3 { worst = max(worst, abs(Int(result[i]) - 200)) }
            XCTAssertLessThanOrEqual(worst, 3, "\(effect.name) at p = 0.002 differs by \(worst)/255")
        }
        // Fade mixes 200 toward black by p: at p = 0.05 the full effect (190), halfway in at
        // p = 0.025 (the effect's 195 at half strength: 197.5).
        func fade(_ p: Double) throws -> Int {
            let output = try renderer.renderOffscreen(source: source, effect: .fade, progress: p, blur: false,
                                                      width: size, height: size)
            return Int(readBytes(output, bytesPerPixel: 4)[(size * size / 2 + size / 2) * 4 + 1])
        }
        XCTAssertEqual(Double(try fade(0.05)), 190, accuracy: 1)
        XCTAssertEqual(Double(try fade(0.025)), 197.5, accuracy: 1)
        XCTAssertEqual(Double(try fade(0.5)), 100, accuracy: 1)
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

    // MARK: - Helpers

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
