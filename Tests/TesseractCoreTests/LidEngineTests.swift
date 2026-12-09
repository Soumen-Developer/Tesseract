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
        // Fixed start: any move off the clear resumes the effect measured from the threshold.
        var fixed = s
        fixed.useFixedStart = true
        var e = LidEngine()
        for i in 0...21 { _ = e.observe(angle: 50, at: Double(i) * 0.1, settings: fixed) }
        let f = e.observe(angle: 53, at: 2.2, settings: fixed)
        XCTAssertFalse(f.isCleared)
        XCTAssertGreaterThan(f.target, 0)

        // Resting start (default): the clear at 50 becomes the start, so closing further resumes
        // and opening above it shows nothing.
        var r = LidEngine()
        for i in 0...21 { _ = r.observe(angle: 50, at: Double(i) * 0.1, settings: s) }
        let closing = r.observe(angle: 47, at: 2.2, settings: s)
        XCTAssertFalse(closing.isCleared)
        XCTAssertGreaterThan(closing.target, 0)
        var o = LidEngine()
        for i in 0...21 { _ = o.observe(angle: 50, at: Double(i) * 0.1, settings: s) }
        let opening = o.observe(angle: 53, at: 2.2, settings: s)
        XCTAssertFalse(opening.isCleared)
        XCTAssertEqual(opening.target, 0)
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

final class LidRestingReferenceTests: XCTestCase {
    func testRestingReferenceStartsImmediately() {
        XCTAssertGreaterThan(LidMath.restProgress(angle: 130, rest: 132), 0)
        XCTAssertEqual(LidMath.restProgress(angle: 132, rest: 132), 0)
        XCTAssertEqual(LidMath.restProgress(angle: 140, rest: 132), 0)
        XCTAssertEqual(LidMath.restProgress(angle: 5, rest: 132), 1)
        // A low resting angle keeps a 20 degree span instead of compressing the effect.
        XCTAssertEqual(LidMath.restProgress(angle: 10, rest: 20), 0.5, accuracy: 1e-12)

        // Through the engine: hold at 132 until it clears, then close by 2 degrees.
        var e = LidEngine()
        let s = LidSettings()
        var f = LidFrame(target: 0, isMoving: false, isCleared: false)
        for i in 0...21 { f = e.observe(angle: 132, at: Double(i) * 0.1, settings: s) }
        XCTAssertTrue(f.isCleared)
        XCTAssertEqual(e.restingReference.restingAngle, 132)
        f = e.observe(angle: 130, at: 2.2, settings: s)
        XCTAssertTrue(f.isMoving)
        XCTAssertGreaterThan(f.target, 0)
        XCTAssertEqual(f.target, LidMath.restProgress(angle: 130, rest: 132), accuracy: 1e-12)
    }

    func testFixedStartStillWorks() {
        var e = LidEngine()
        var s = LidSettings()
        s.useFixedStart = true
        s.thresholdDegrees = 100
        for i in 0...21 { _ = e.observe(angle: 132, at: Double(i) * 0.1, settings: s) }
        let f = e.observe(angle: 130, at: 2.2, settings: s)
        XCTAssertEqual(f.target, 0)
        let g = e.observe(angle: 50, at: 2.3, settings: s)
        XCTAssertEqual(g.target, LidMath.progress(angle: 50, threshold: 100), accuracy: 1e-12)
    }

    func testReferenceCapsAndFallsBack() {
        var r = LidRestingReference()
        XCTAssertNil(r.restingAngle)
        XCTAssertEqual(r.reference(fallback: 100), 100)
        r.observe(angle: 150, isStill: false)
        XCTAssertNil(r.restingAngle)
        r.observe(angle: 150, isStill: true)
        XCTAssertEqual(r.restingAngle, 140)
        XCTAssertEqual(r.reference(fallback: 100), 140)
        // Jitter while still never walks the anchor; a new dwell replaces it in either direction.
        r.observe(angle: 139, isStill: true)
        XCTAssertEqual(r.restingAngle, 140)
        r.observe(angle: 90, isStill: false)
        r.observe(angle: 90, isStill: true)
        XCTAssertEqual(r.restingAngle, 90)
        r.observe(angle: nil, isStill: false)
        XCTAssertNil(r.restingAngle)
    }

    func testNilReadingClearsTheRestReference() {
        var e = LidEngine()
        let s = LidSettings()
        for i in 0...21 { _ = e.observe(angle: 132, at: Double(i) * 0.1, settings: s) }
        XCTAssertEqual(e.restingReference.restingAngle, 132)
        _ = e.observe(angle: nil, at: 2.2, settings: s)
        XCTAssertNil(e.restingReference.restingAngle)
        // Back to the threshold start until the lid rests again.
        let f = e.observe(angle: 130, at: 2.3, settings: s)
        XCTAssertEqual(f.target, 0)
        XCTAssertEqual(e.progress(angle: 50, settings: s), LidMath.progress(angle: 50, threshold: 100), accuracy: 1e-12)
    }

    func testEngineProgressHelperMatchesTarget() {
        var e = LidEngine()
        let s = LidSettings()
        for i in 0...21 { _ = e.observe(angle: 120, at: Double(i) * 0.1, settings: s) }
        let f = e.observe(angle: 80, at: 2.2, settings: s)
        XCTAssertEqual(e.progress(angle: 80, settings: s), f.target, accuracy: 1e-12)
        XCTAssertEqual(e.progress(angle: 79.4, settings: s), LidMath.restProgress(angle: 79.4, rest: 120), accuracy: 1e-12)
    }

    private let s = LidSettings()

    // MARK: - Visual state (progress + Mac Duo defocus)

    func testVisualStateProgressMatchesProgressInBothModes() {
        var fixed = s
        fixed.useFixedStart = true
        fixed.thresholdDegrees = 120
        var rested = LidEngine()
        for i in 0...21 { _ = rested.observe(angle: 110, at: Double(i) * 0.1, settings: s) }
        for angle in stride(from: 0.0, through: 140, by: 1.5) {
            let e = LidEngine()
            XCTAssertEqual(e.visualState(angle: angle, settings: s).progress, e.progress(angle: angle, settings: s),
                           accuracy: 1e-12, "no rest yet: from the threshold")
            XCTAssertEqual(e.visualState(angle: angle, settings: fixed).progress,
                           e.progress(angle: angle, settings: fixed), accuracy: 1e-12, "fixed start")
            XCTAssertEqual(rested.visualState(angle: angle, settings: s).progress,
                           rested.progress(angle: angle, settings: s), accuracy: 1e-12, "resting start")
        }
    }

    func testVisualStateDefocusIsMeasuredFromTheStart() {
        // Resting start: Δ from the resting angle.
        var rested = LidEngine()
        for i in 0...21 { _ = rested.observe(angle: 110, at: Double(i) * 0.1, settings: s) }
        XCTAssertEqual(rested.visualState(angle: 90, settings: s), LidVisualState.at(angle: 90, reference: 110))
        // Fixed start: Δ from the threshold (clamped to the slider's 60...140, as LidMath.progress).
        var fixed = s
        fixed.useFixedStart = true
        fixed.thresholdDegrees = 120
        XCTAssertEqual(rested.visualState(angle: 90, settings: fixed), LidVisualState.at(angle: 90, reference: 120))
    }
}
