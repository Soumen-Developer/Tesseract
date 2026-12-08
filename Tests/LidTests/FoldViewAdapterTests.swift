import LidRender
import Metal
import XCTest
@testable import Lid
import TesseractCore

/// The overlay's bridge onto `LidRenderer`: the uniforms select the right effect and blur, and
/// the pipelines build (no capture needed).
@MainActor
final class FoldViewAdapterTests: XCTestCase {
    func testUniformsSelectEffectAndBlur() {
        XCTAssertEqual(FoldViewAdapter.effect(.make(.duo, progress: 0.5, blur: true)), .duo)
        XCTAssertEqual(FoldViewAdapter.effect(.make(.fade, progress: 0.5, blur: true)), .fade)
        XCTAssertEqual(FoldViewAdapter.effect(.make(.iris, progress: 0.5, blur: false)), .iris)
        XCTAssertEqual(FoldViewAdapter.softness(.make(.duo, progress: 0.5, blur: true)), LidRenderer.blurSoftness)
        XCTAssertEqual(FoldViewAdapter.softness(.make(.duo, progress: 0.5, blur: false)), 0)
    }

    func testShaderCompilesAndPipelineBuilds() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let adapter = try FoldViewAdapter(device: device)
        XCTAssertNoThrow(try adapter.prepareNow())
        XCTAssertTrue(adapter.isPrepared)
        XCTAssertNoThrow(try adapter.prepareNow(), "a second prepare reuses the pipelines")
    }

    func testWarmUpCompilesInTheBackground() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let adapter = try FoldViewAdapter(device: device)
        adapter.warmUp()
        XCTAssertFalse(adapter.isPrepared, "the warm-up doesn't block the caller")
        try await waitUntil(timeout: 10) { adapter.isPrepared }
        try await adapter.prepare()
        XCTAssertTrue(adapter.isPrepared)
    }
}
