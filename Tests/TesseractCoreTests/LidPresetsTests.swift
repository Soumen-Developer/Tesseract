import XCTest
@testable import TesseractCore

final class LidPresetsTests: XCTestCase {
    func testIdentityAtZero() {
        for p in WallpaperLidPreset.allCases {
            XCTAssertEqual(LidTransform.make(p, progress: 0, blur: true), .identity)
        }
    }

    func testDuoAtOne() {
        let t = LidTransform.make(.duo, progress: 1, blur: true)
        XCTAssertEqual(t.rotationXDegrees, -60, accuracy: 1e-9)
        XCTAssertEqual(t.scale, 1.15, accuracy: 1e-9)
        XCTAssertEqual(t.opacity, 0.4, accuracy: 1e-9)
        XCTAssertEqual(t.blurRadius, 12, accuracy: 1e-9)
        XCTAssertEqual(t.irisFraction, 1, accuracy: 1e-9)
    }

    func testFadeTiltIrisAtOne() {
        let f = LidTransform.make(.fade, progress: 1, blur: true)
        XCTAssertEqual(f, LidTransform(rotationXDegrees: 0, scale: 1, opacity: 0, blurRadius: 0, irisFraction: 1))
        let t = LidTransform.make(.tilt, progress: 1, blur: true)
        XCTAssertEqual(t.rotationXDegrees, -75, accuracy: 1e-9)
        XCTAssertEqual(t.opacity, 0.7, accuracy: 1e-9)
        XCTAssertEqual(t.blurRadius, 6, accuracy: 1e-9)
        let i = LidTransform.make(.iris, progress: 1, blur: true)
        XCTAssertEqual(i, LidTransform(rotationXDegrees: 0, scale: 1, opacity: 1, blurRadius: 0, irisFraction: 0))
    }

    func testBlurOffZeroesBlur() {
        for p in WallpaperLidPreset.allCases {
            XCTAssertEqual(LidTransform.make(p, progress: 1, blur: false).blurRadius, 0)
        }
    }

    func testProgressClamped() {
        for p in WallpaperLidPreset.allCases {
            XCTAssertEqual(LidTransform.make(p, progress: 2, blur: true), LidTransform.make(p, progress: 1, blur: true))
            XCTAssertEqual(LidTransform.make(p, progress: -1, blur: true), .identity)
        }
    }

    func testDesktopUniformsIndices() {
        XCTAssertEqual(DesktopFoldUniforms.make(.duo, progress: 0.5, blur: true).effect, 0)
        XCTAssertEqual(DesktopFoldUniforms.make(.fade, progress: 0.5, blur: true).effect, 1)
        XCTAssertEqual(DesktopFoldUniforms.make(.iris, progress: 0.5, blur: false).effect, 2)
        XCTAssertEqual(DesktopFoldUniforms.make(.iris, progress: 0.5, blur: false).blur, 0)
        XCTAssertEqual(DesktopFoldUniforms.make(.iris, progress: 0.5, blur: true).blur, 1)
    }

    func testTitlesAndSymbolsNonEmpty() {
        for m in LidMode.allCases { XCTAssertFalse(m.title.isEmpty); XCTAssertFalse(m.symbol.isEmpty) }
        for m in WallpaperLidPreset.allCases { XCTAssertFalse(m.title.isEmpty); XCTAssertFalse(m.symbol.isEmpty) }
        for m in DesktopLidPreset.allCases { XCTAssertFalse(m.title.isEmpty); XCTAssertFalse(m.symbol.isEmpty) }
    }
}
