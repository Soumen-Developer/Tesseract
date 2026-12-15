import Metal
import XCTest
@testable import LidRender
import TesseractCore

/// A report-only GPU benchmark: each effect drawn at the M3 Air's 2940×1912 from a picture of the
/// same size, timed from the command buffers' GPU start and end. Prints `lid-gpu …` lines
/// (p50/p95 in ms) and asserts nothing about the times (the budget is 4 ms p95 at 60 Hz; a
/// loaded machine or CI runner would make an assertion flaky). Skips without Metal, on CI (the `CI`
/// environment variable, set by GitHub Actions) and on a virtual machine's paravirtual GPU: there
/// the numbers mean nothing and the ~60 s of full-resolution draws only risk the job's timeout.
final class LidEffectBenchmarkTests: XCTestCase {
    /// Why the benchmark doesn't run here, or nil to run it.
    static func skipReason(environment: [String: String], deviceName: String) -> String? {
        if let ci = environment["CI"], !ci.isEmpty, ci.lowercased() != "false", ci != "0" {
            return "report-only GPU benchmark: skipped on CI"
        }
        if deviceName.localizedCaseInsensitiveContains("paravirtual") {
            return "report-only GPU benchmark: skipped on a paravirtual GPU (\(deviceName))"
        }
        return nil
    }

    func testSkipsOnCIAndVirtualGPUs() {
        XCTAssertNotNil(Self.skipReason(environment: ["CI": "true"], deviceName: "Apple M3"))
        XCTAssertNotNil(Self.skipReason(environment: [:], deviceName: "Apple Paravirtual device"))
        XCTAssertNil(Self.skipReason(environment: [:], deviceName: "Apple M3"))
        XCTAssertNil(Self.skipReason(environment: ["CI": "false"], deviceName: "Apple M3"))
    }

    func testEveryEffectIsBenchmarked() {
        XCTAssertEqual(Set(Self.effects), Set(LidEffect.allCases))
    }

    static let effects: [LidEffect] = [.warp, .hologram, .blinds, .eventHorizon, .tesseractFold, .glassPlane, .duo, .tilt,
                                       .ghost, .roll, .shutter, .flex,
                                       .matrixRain, .pixelDissolve, .melt, .ripple, .shatter, .curtain, .fade, .iris]

    func testReportGPUTimePerEffect() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        if let reason = Self.skipReason(environment: ProcessInfo.processInfo.environment, deviceName: device.name) {
            throw XCTSkip(reason)
        }
        let renderer = try LidRenderer(device: device)
        try renderer.prepareNow()
        let width = LidFrameDump.size.width, height = LidFrameDump.size.height
        let source = try LidFrameDump.makeTestPicture(device: device, width: width, height: height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: LidRenderer.pixelFormat, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .private
        let target = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let frames = 90
        let effects = Self.effects
        // Bring the GPU's clocks up before the first effect is timed (half a second of frames),
        // so it isn't measured on a cold GPU.
        let warmUp = LidRenderScratch()
        let warmUntil = Date().addingTimeInterval(0.5)
        while Date() < warmUntil {
            let commandBuffer = try XCTUnwrap(renderer.queue.makeCommandBuffer())
            _ = renderer.encode(into: commandBuffer, source: source, sourceChanged: true, target: target, effect: .duo,
                                uniforms: LidUniforms(progress: 0.5, blur: LidRenderer.blurSoftness, time: 0,
                                                      resolution: SIMD2(Float(width), Float(height)),
                                                      sourceSize: SIMD2(Float(width), Float(height))),
                                scratch: warmUp)
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
        }
        for effect in effects {
            // Two cases: every frame a new picture (the pyramid rebuilt each frame: the worst
            // case, above the surface's 30 Hz rebuild cap) and a still picture (built once).
            for rebuild in [true, false] {
                let scratch = LidRenderScratch()
                var times: [Double] = []
                for frame in 0..<(frames + 5) {
                    let p = 0.05 + 0.9 * Float(frame % frames) / Float(frames - 1)
                    let uniforms = LidUniforms(progress: p, blur: LidRenderer.blurSoftness, time: Float(frame) / 60,
                                               resolution: SIMD2(Float(width), Float(height)),
                                               sourceSize: SIMD2(Float(width), Float(height)),
                                               perspective: LidRenderer.perspective(for: effect))
                    let commandBuffer = try XCTUnwrap(renderer.queue.makeCommandBuffer())
                    XCTAssertTrue(renderer.encode(into: commandBuffer, source: source, sourceChanged: rebuild || frame == 0,
                                                  target: target, effect: effect, uniforms: uniforms, scratch: scratch))
                    commandBuffer.commit()
                    commandBuffer.waitUntilCompleted()
                    XCTAssertNil(commandBuffer.error)
                    // The first frames warm caches and clocks up.
                    if frame >= 5 { times.append((commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000) }
                }
                times.sort()
                let p50 = times[times.count / 2]
                let p95 = times[min(times.count - 1, Int((Double(times.count) * 0.95).rounded(.up)) - 1)]
                print(String(format: "lid-gpu effect=%@ pyramid=%@ p50=%.2fms p95=%.2fms max=%.2fms",
                             effect.name, rebuild ? "every-frame" : "once", p50, p95, times.last ?? 0))
            }
        }
    }
}
