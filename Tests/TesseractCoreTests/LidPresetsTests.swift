import XCTest
@testable import TesseractCore

final class LidPresetsTests: XCTestCase {
    /// The stage-2 presets migrate to the effects with the same shader index they had then
    /// (duo 0, fade 1, iris 2, tilt 3), so a saved choice looks the same after the update.
    func testLegacyPresetsKeepTheirShaderIndex() {
        XCTAssertEqual(DesktopLidPreset.allCases.map { LidEffect($0).rawValue }, [0, 1, 2])
        XCTAssertEqual(WallpaperLidPreset.allCases.map { LidEffect($0).rawValue }, [0, 1, 3, 2])
    }

    func testModeTitlesAndSymbolsNonEmpty() {
        for m in LidMode.allCases { XCTAssertFalse(m.title.isEmpty); XCTAssertFalse(m.symbol.isEmpty) }
    }
}
