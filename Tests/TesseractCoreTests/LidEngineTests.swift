import XCTest
@testable import TesseractCore

final class LidEngineTests: XCTestCase {
    private let s = LidSettings()

    func testOpenLidIsClearTarget() {
        var e = LidEngine()
        XCTAssertEqual(e.observe(angle: 120, at: 0, settings: s).target, 0)
    }

    func testClosingRaisesTarget() {
        var e = LidEngine()
        let f = e.observe(angle: 50, at: 0, settings: s)
        XCTAssertEqual(f.target, LidMath.progress(angle: 50, threshold: 100), accuracy: 1e-12)
        XCTAssertTrue(f.isMoving)
        XCTAssertFalse(f.isCleared)
    }

    func testHoldClears() {
        var e = LidEngine()
        var f = LidFrame(target: 0, isMoving: false, isCleared: false)
        for i in 0...21 { f = e.observe(angle: 50, at: Double(i) * 0.1, settings: s) }
        XCTAssertTrue(f.isCleared)
        XCTAssertEqual(f.target, 0)
        XCTAssertFalse(f.isMoving)
    }

    func testMoveAfterClearResumes() {
        var e = LidEngine()
        for i in 0...21 { _ = e.observe(angle: 50, at: Double(i) * 0.1, settings: s) }
        let f = e.observe(angle: 53, at: 2.2, settings: s)
        XCTAssertFalse(f.isCleared)
        XCTAssertGreaterThan(f.target, 0)
    }

    func testNilReadingClears() {
        var e = LidEngine()
        _ = e.observe(angle: 50, at: 0, settings: s)
        let f = e.observe(angle: nil, at: 0.1, settings: s)
        XCTAssertEqual(f, LidFrame(target: 0, isMoving: false, isCleared: false))
    }

    func testGapResetsStillness() {
        var e = LidEngine()
        for i in 0...15 { _ = e.observe(angle: 50, at: Double(i) * 0.1, settings: s) }
        // 5 s gap, then same angle: stillness restarts, not cleared yet
        let f = e.observe(angle: 50, at: 6.5, settings: s)
        XCTAssertFalse(f.isCleared)
    }

    func testProgressClampedForAnyThreshold() {
        var e = LidEngine()
        var st = s
        _ = e.observe(angle: 90, at: 0, settings: st)
        st.thresholdDegrees = 140
        let f = e.observe(angle: 30, at: 0.1, settings: st)
        XCTAssertTrue((0.0...1.0).contains(f.target))
    }
}

final class LidModeResolverTests: XCTestCase {
    func testAllCombinations() {
        XCTAssertEqual(LidModeResolver.effectiveMode(requested: .wallpaperOnly, screenCaptureAllowed: false), .wallpaperOnly)
        XCTAssertEqual(LidModeResolver.effectiveMode(requested: .wallpaperOnly, screenCaptureAllowed: true), .wallpaperOnly)
        XCTAssertEqual(LidModeResolver.effectiveMode(requested: .fullDesktop, screenCaptureAllowed: false), .wallpaperOnly)
        XCTAssertEqual(LidModeResolver.effectiveMode(requested: .fullDesktop, screenCaptureAllowed: true), .fullDesktop)
    }
}

final class LidTargetsTests: XCTestCase {
    func testNoBuiltInScreenMeansNoTarget() {
        XCTAssertNil(LidTargets.builtInKey([("ext", false)]))
        XCTAssertNil(LidTargets.builtInKey([]))
    }
    func testFirstBuiltIn() {
        XCTAssertEqual(LidTargets.builtInKey([("ext", false), ("a", true), ("b", true)]), "a")
    }
}
