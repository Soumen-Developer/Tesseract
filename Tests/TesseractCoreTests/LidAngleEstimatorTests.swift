import XCTest
@testable import TesseractCore

final class LidAngleEstimatorTests: XCTestCase {
    private struct Frame {
        var t: Double
        var estimate: Double
        var truth: Double
        var reading: Double
    }

    /// Feeds whole-degree readings polled at 60 Hz (the sensor rounds) and samples the estimate
    /// at 60 Hz presentation times that are offset from the polls by `frameOffset`.
    private func simulate(duration: Double, frameOffset: Double = 0.008,
                          estimator: inout LidAngleEstimator,
                          truth: (Double) -> Double) -> [Frame] {
        let poll = 1.0 / 60
        var frames: [Frame] = []
        var nextPoll = 0
        var reading = truth(0).rounded()
        var k = 0
        while true {
            let t = Double(k) * poll + frameOffset
            if t > duration { break }
            while Double(nextPoll) * poll <= t {
                let pt = Double(nextPoll) * poll
                reading = truth(pt).rounded()
                estimator.observe(reading, at: pt)
                nextPoll += 1
            }
            if let e = estimator.estimate(at: t) {
                frames.append(Frame(t: t, estimate: e, truth: truth(t), reading: reading))
            }
            k += 1
        }
        return frames
    }

    private func cv(_ values: [Double]) -> Double {
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)
        return variance.squareRoot() / abs(mean)
    }

    func testSteadyMotionIsSmooth() {
        for offset in [0.002, 0.008, 0.015] {
            var est = LidAngleEstimator()
            let frames = simulate(duration: 4, frameOffset: offset, estimator: &est) { 130 - 12.5 * $0 }
            let settled = frames.filter { $0.t >= 0.3 }
            XCTAssertGreaterThan(settled.count, 200)
            let deltas = zip(settled.dropFirst(), settled).map { $0.estimate - $1.estimate }
            let c = cv(deltas)
            XCTAssertLessThan(c, 0.15, "per-frame delta CV at offset \(offset)")
            for f in settled {
                XCTAssertEqual(f.estimate, f.truth, accuracy: 0.5, "at t=\(f.t), offset \(offset)")
            }
        }
    }

    func testStillLidSettlesToReading() {
        var est = LidAngleEstimator()
        XCTAssertNil(est.estimate(at: 0))
        est.observe(100, at: 0)
        XCTAssertEqual(est.estimate(at: 0), 100)
        XCTAssertEqual(est.estimate(at: 2), 100)

        // A lid that closes from 110 to 100 and then stops settles exactly on the reading.
        est = LidAngleEstimator()
        let frames = simulate(duration: 3, estimator: &est) { t in max(100, 110 - 12.5 * t) }
        let stoppedAt = 10 / 12.5
        for f in frames where f.t > stoppedAt + 0.6 {
            XCTAssertEqual(f.estimate, 100, accuracy: 1e-9, "at t=\(f.t)")
        }
        // An abrupt stop may run past the window by at most one read interval of travel, then eases back.
        for f in frames { XCTAssertGreaterThanOrEqual(f.estimate, 99.5 - 12.5 / 60 - 1e-9) }

        est.reset()
        XCTAssertNil(est.estimate(at: 3))
    }

    func testLargeJumpSnapsWithoutOvershoot() {
        var est = LidAngleEstimator()
        let poll = 1.0 / 60
        // Closing steadily toward 120 at 12.5 deg/s, so the tracker has a real velocity.
        var t = 0.0
        while 130 - 12.5 * t > 120 {
            est.observe((130 - 12.5 * t).rounded(), at: t)
            t += poll
        }
        est.observe(120, at: t)
        t += poll
        // A dropped run of reads: the next reading is 30 degrees lower.
        est.observe(90, at: t)
        let next = est.estimate(at: t + 0.008)!
        XCTAssertTrue((89.5...90.5).contains(next), "next frame estimate \(next)")
        var lowest = next
        for i in 1...120 {
            let pt = t + Double(i) * poll
            est.observe(90, at: pt)
            lowest = min(lowest, est.estimate(at: pt + 0.008)!)
        }
        XCTAssertGreaterThanOrEqual(lowest, 89.5)
        XCTAssertEqual(est.estimate(at: t + 3), 90)
    }

    func testReversalDoesNotOvershootPastWindow() {
        var est = LidAngleEstimator()
        // Closes from 120 at 12.5 deg/s for 1 s, then opens again at the same speed.
        let truth: (Double) -> Double = { t in t < 1 ? 120 - 12.5 * t : 107.5 + 12.5 * (t - 1) }
        let frames = simulate(duration: 2.5, estimator: &est, truth: truth)
        // The window is the latest reading +-0.5, widened only by the travel in one read interval
        // (the reading is up to one interval old when a frame is drawn).
        let travel = 12.5 / 60 + 1e-9
        let lowestReading = frames.map(\.reading).min()!
        var lowest = Double.infinity
        for f in frames {
            XCTAssertGreaterThanOrEqual(f.estimate, f.reading - 0.5 - travel, "at t=\(f.t)")
            XCTAssertLessThanOrEqual(f.estimate, f.reading + 0.5 + travel, "at t=\(f.t)")
            lowest = min(lowest, f.estimate)
        }
        XCTAssertGreaterThanOrEqual(lowest, lowestReading - 0.5 - travel)
        XCTAssertGreaterThanOrEqual(lowest, 107.5 - 0.5, "turned without overshooting the real turning point")
        // Half a degree of rounding plus one read interval of travel, on each side of the reading.
        for f in frames where f.t >= 0.3 {
            XCTAssertEqual(f.estimate, f.truth, accuracy: 1.0 + 2 * travel, "at t=\(f.t)")
        }
        // Back to smooth opening within half a second of the turn.
        let after = frames.filter { $0.t >= 1.5 }
        let deltas = zip(after.dropFirst(), after).map { $0.estimate - $1.estimate }
        XCTAssertLessThan(cv(deltas), 0.15)
    }

    func testVelocityIsClamped() {
        var est = LidAngleEstimator()
        // Whole-degree steps every 2 ms would be 500 deg/s; the extrapolation must not exceed 200 deg/s.
        for i in 0...5 { est.observe(100 - Double(i), at: Double(i) * 0.002) }
        let a = est.estimate(at: 0.010)!
        let b = est.estimate(at: 0.012)!
        XCTAssertLessThanOrEqual(abs(b - a), 200 * 0.002 + 1e-9)
    }
}
