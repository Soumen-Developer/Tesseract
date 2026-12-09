import XCTest
@testable import TesseractCore

final class LidPresetsTests: XCTestCase {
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
