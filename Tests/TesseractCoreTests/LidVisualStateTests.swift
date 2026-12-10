import XCTest
@testable import TesseractCore

/// Mac Duo's split between fold progress and optical defocus (`FoldVisualState.at`), and its
/// 0.6 s eased clear (`FoldVisualAnimation.sample`).
final class LidVisualStateTests: XCTestCase {
    private func ease(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        return t * t * (3 - 2 * t)
    }

    func testAtOrAboveTheReferenceIsClear() {
        XCTAssertEqual(LidVisualState.at(angle: 105, reference: 105), .clear)
        XCTAssertEqual(LidVisualState.at(angle: 120, reference: 105), .clear)
        XCTAssertEqual(LidVisualState.at(angle: .nan, reference: 105), .clear)
        XCTAssertEqual(LidVisualState.at(angle: 50, reference: .infinity), .clear)
    }

    func testDefocusFollowsMacDuosCurve() {
        // Reference 105: span 100. defocus = 0.16·ease(Δ/15)·ease(Δ/6) + 0.84·ease((Δ−15)/85).
        for delta in [0.5, 1, 3, 6, 10, 15, 20, 40, 70, 100] {
            let state = LidVisualState.at(angle: 105 - delta, reference: 105)
            let expected = 0.16 * ease(delta / 15) * ease(delta / 6) + 0.84 * ease((delta - 15) / 85)
            XCTAssertEqual(state.defocus, min(1, expected), accuracy: 1e-12, "Δ = \(delta)")
            XCTAssertEqual(state.progress, ease(delta / 100), accuracy: 1e-12, "Δ = \(delta)")
        }
    }

    func testMostOfTheDefocusArrivesLaterThanTheOldPowerCurve() {
        // The renderer used pow(p, 0.7) before. Mac Duo's curve allows a faint 0.16 of blur over the
        // first 15° (up to 0.12 at 10°), then holds the rest back: from 20° on it stays below the
        // old curve, by about a third at 40°.
        XCTAssertLessThanOrEqual(LidVisualState.at(angle: 95, reference: 105).defocus, 0.16)
        XCTAssertEqual(LidVisualState.at(angle: 90, reference: 105).defocus, 0.16, accuracy: 1e-12)
        for delta in stride(from: 20.0, through: 90, by: 5) {
            let state = LidVisualState.at(angle: 105 - delta, reference: 105)
            XCTAssertLessThan(state.defocus, pow(state.progress, 0.7), "Δ = \(delta)")
        }
        let at40 = LidVisualState.at(angle: 65, reference: 105)
        XCTAssertLessThan(at40.defocus, 0.75 * pow(at40.progress, 0.7))
    }

    func testLowReferenceKeepsTheTwentyDegreeSpanAndTenDegreeDefocusRamp() {
        // Reference 20: span max(20, 15) = 20; the defocus tail spans max(10, 5) = 10, so the
        // deepest fold (Δ 20) reaches 0.16 + 0.84·ease(0.5) = 0.58.
        let state = LidVisualState.at(angle: 0, reference: 20)
        XCTAssertEqual(state.progress, 1, accuracy: 1e-12)
        XCTAssertEqual(state.defocus, 0.58, accuracy: 1e-12)
        let mid = LidVisualState.at(angle: 0, reference: 15)
        XCTAssertEqual(mid.progress, ease(15.0 / 20), accuracy: 1e-12)
        XCTAssertEqual(mid.defocus, 0.16, accuracy: 1e-12)
    }

    func testReferenceIsClampedLikeMacDuo() {
        XCTAssertEqual(LidVisualState.at(angle: 100, reference: 170), LidVisualState.at(angle: 100, reference: 140))
        XCTAssertEqual(LidVisualState.at(angle: 1, reference: 2), LidVisualState.at(angle: 1, reference: 5))
        XCTAssertEqual(LidVisualState.at(angle: 1, reference: 2).progress, ease(4.0 / 20), accuracy: 1e-12,
                       "reference raised to 5: angle 1 is Δ 4 of a 20° span")
    }

    func testProgressMatchesRestProgress() {
        for rest in stride(from: 20.0, through: 140, by: 10) {
            for angle in stride(from: 0.0, through: 140, by: 2.5) {
                XCTAssertEqual(LidVisualState.at(angle: angle, reference: rest).progress,
                               LidMath.restProgress(angle: angle, rest: rest), accuracy: 1e-12)
            }
        }
    }

    func testDefocusIsMonotonicWhileClosing() {
        var last = 0.0
        for angle in stride(from: 105.0, through: 0, by: -0.25) {
            let d = LidVisualState.at(angle: angle, reference: 105).defocus
            XCTAssertGreaterThanOrEqual(d, last - 1e-12)
            XCTAssertLessThanOrEqual(d, 1)
            last = d
        }
    }

    // MARK: - Tilt and reference (Ghost)

    func testTiltIsTheRotationFromTheRestingPlaneInRadiansCappedAt85Degrees() {
        // Mac Duo: tilt = min(85, Δ)·π/180, independent of the eased progress.
        for delta in [0.5, 1, 10, 30, 60, 84, 85, 100] {
            let state = LidVisualState.at(angle: 105 - delta, reference: 105)
            XCTAssertEqual(state.tilt, min(85, delta) * .pi / 180, accuracy: 1e-12, "Δ = \(delta)")
        }
        // Linear in Δ while the progress eases: at Δ 25 of a 100° span the tilt is a quarter of
        // 100°, the progress well below a quarter.
        let quarter = LidVisualState.at(angle: 80, reference: 105)
        XCTAssertEqual(quarter.tilt, 25 * .pi / 180, accuracy: 1e-12)
        XCTAssertLessThan(quarter.progress, 0.25)
        XCTAssertEqual(LidVisualState.at(angle: 0, reference: 140).tilt, 85 * .pi / 180, accuracy: 1e-12)
    }

    func testReferenceAngleIsTheClampedReference() {
        XCTAssertEqual(LidVisualState.at(angle: 90, reference: 110).referenceAngle, 110)
        XCTAssertEqual(LidVisualState.at(angle: 90, reference: 170).referenceAngle, 140, "clamped to 140")
        XCTAssertEqual(LidVisualState.at(angle: 1, reference: 2).referenceAngle, 5, "clamped to 5")
        // At rest (and for bad input) the state is .clear, with Mac Duo's default reference.
        XCTAssertEqual(LidVisualState.clear.tilt, 0)
        XCTAssertEqual(LidVisualState.clear.referenceAngle, 105)
        XCTAssertEqual(LidVisualState.at(angle: 120, reference: 110), .clear)
    }

    func testTiltIsMonotonicWhileClosing() {
        var last = 0.0
        for angle in stride(from: 120.0, through: 0, by: -0.5) {
            let tilt = LidVisualState.at(angle: angle, reference: 120).tilt
            XCTAssertGreaterThanOrEqual(tilt, last)
            last = tilt
        }
    }

    func testStateAtProgressInvertsTheEasedProgress() {
        for reference in [40.0, 105, 140] {
            for p in [0.01, 0.1, 0.25, 0.5, 0.75, 0.9, 1] {
                let state = LidVisualState.at(progress: p, reference: reference)
                XCTAssertEqual(state.progress, p, accuracy: 1e-9, "p = \(p), reference \(reference)")
                XCTAssertEqual(state.referenceAngle, reference)
                // The same state as the angle it stands for.
                let span = max(20, reference - 5)
                let delta = state.tilt * 180 / .pi
                if delta < 85 {
                    let byAngle = LidVisualState.at(angle: reference - delta, reference: reference)
                    XCTAssertEqual(state.progress, byAngle.progress, accuracy: 1e-9)
                    XCTAssertEqual(state.defocus, byAngle.defocus, accuracy: 1e-9)
                }
                XCTAssertLessThanOrEqual(delta, span + 1e-9)
            }
        }
        XCTAssertEqual(LidVisualState.at(progress: 0), .clear)
        XCTAssertEqual(LidVisualState.at(progress: .nan), .clear)
        XCTAssertEqual(LidVisualState.at(progress: 0.5).referenceAngle, 105, "Mac Duo's default reference")
    }

    // MARK: - Clear

    func testClearEasesBothChannelsToZeroOverSixTenthsOfASecond() {
        XCTAssertEqual(LidVisualState.clearDuration, 0.6)
        let from = LidVisualState(progress: 0.8, defocus: 0.5, tilt: 0.7, referenceAngle: 118)
        XCTAssertEqual(from.clearing(elapsed: 0), from)
        XCTAssertEqual(from.clearing(elapsed: -1), from, "a time before the clear holds the start")
        let mid = from.clearing(elapsed: 0.3)
        XCTAssertEqual(mid.progress, 0.8 * (1 - ease(0.5)), accuracy: 1e-12)
        XCTAssertEqual(mid.defocus, 0.5 * (1 - ease(0.5)), accuracy: 1e-12)
        XCTAssertEqual(mid.tilt, 0.7 * (1 - ease(0.5)), accuracy: 1e-12, "the tilt eases out with the rest")
        XCTAssertEqual(mid.referenceAngle, 118, "the plane's reference is held while it clears")
        XCTAssertEqual(from.clearing(elapsed: 0.6), .clear)
        XCTAssertEqual(from.clearing(elapsed: 5), .clear)
        // Starts gently: no step on the first frame.
        XCTAssertGreaterThan(from.clearing(elapsed: 1.0 / 60).progress, 0.79)
    }

    func testClearingNeverIncreases() {
        let from = LidVisualState(progress: 1, defocus: 1, tilt: 1.2)
        var last = from
        for i in 1...40 {
            let next = from.clearing(elapsed: Double(i) / 60)
            XCTAssertLessThanOrEqual(next.progress, last.progress)
            XCTAssertLessThanOrEqual(next.defocus, last.defocus)
            XCTAssertLessThanOrEqual(next.tilt, last.tilt)
            last = next
        }
    }
}
