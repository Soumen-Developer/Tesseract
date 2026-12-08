import Metal
import XCTest
@testable import Lid
import TesseractCore

/// The fold shader compiles and its uniform layout matches the Metal struct (no capture needed).
@MainActor
final class FoldShaderTests: XCTestCase {
    func testUniformLayoutMatchesShaderStruct() {
        // uint, float, float, float padding, float2 → 24 bytes, resolution at offset 16.
        XCTAssertEqual(MemoryLayout<FoldShaderUniforms>.stride, 24)
        XCTAssertEqual(MemoryLayout<FoldShaderUniforms>.offset(of: \.resolution), 16)
        let u = FoldShaderUniforms(.make(.iris, progress: 0.5, blur: true), resolution: SIMD2(100, 50))
        XCTAssertEqual(u.effect, 2)
        XCTAssertEqual(u.progress, 0.5)
        XCTAssertEqual(u.blur, 1)
    }

    func testShaderCompilesAndPipelineBuilds() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try FoldRenderer(device: device)
        XCTAssertNoThrow(try renderer.prepareNow())
        XCTAssertTrue(renderer.isPrepared)
        XCTAssertNoThrow(try renderer.prepareNow(), "a second prepare reuses the pipeline")
    }

    func testWarmUpCompilesInTheBackground() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let renderer = try FoldRenderer(device: device)
        renderer.warmUp()
        XCTAssertFalse(renderer.isPrepared, "the warm-up doesn't block the caller")
        try await waitUntil(timeout: 10) { renderer.isPrepared }
        try await renderer.prepare()
        XCTAssertTrue(renderer.isPrepared)
    }
}
