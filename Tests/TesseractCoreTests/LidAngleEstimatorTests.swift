import XCTest
@testable import TesseractCore

final class LidAngleEstimatorTests: XCTestCase {
    private struct Frame {
        var t: Double
        var estimate: Double
        var truth: Double
        var reading: Double
    }

    /// Feeds whole-degree readings polled at 60 Hz (the sensor rounds), each read time moved by up to
    /// `pollJitter` seconds either way (deterministic), and samples the estimate at 60 Hz
    /// presentation times that are offset from the nominal polls by `frameOffset`.
    private func simulate(duration: Double, frameOffset: Double = 0.008, pollJitter: Double = 0,
                          estimator: inout LidAngleEstimator,
                          truth: (Double) -> Double) -> [Frame] {
        let poll = 1.0 / 60
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func jitter() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (Double(seed >> 11) / Double(1 << 53) * 2 - 1) * pollJitter
        }
        var frames: [Frame] = []
        var nextPoll = 0
        var nextPollTime = 0.0
        var reading = truth(0).rounded()
        var k = 0
        while true {
            let t = Double(k) * poll + frameOffset
            if t > duration { break }
            while nextPollTime <= t {
                reading = truth(nextPollTime).rounded()
                estimator.observe(reading, at: nextPollTime)
                nextPoll += 1
                nextPollTime = max(nextPollTime + 0.001, Double(nextPoll) * poll + jitter())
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
        // 4, 12.5 and 60 deg/s; read times exact or jittered by +-3 ms; 60 Hz frames at three phases.
        for speed in [4.0, 12.5, 60.0] {
            for jitter in [0.0, 0.003] {
                for offset in [0.002, 0.008, 0.015] {
                    var est = LidAngleEstimator()
                    let duration = min(4, 100 / speed)
                    let frames = simulate(duration: duration, frameOffset: offset, pollJitter: jitter,
                                          estimator: &est) { 130 - speed * $0 }
                    // The two-point start needs two changes of the reading.
                    let warmUp = max(0.3, 2.5 / speed)
                    let settled = frames.filter { $0.t >= warmUp }
                    let label = "\(speed) deg/s, jitter \(jitter), offset \(offset)"
                    XCTAssertGreaterThan(settled.count, 60, label)
                    let deltas = zip(settled.dropFirst(), settled).map { $0.estimate - $1.estimate }
                    XCTAssertLessThan(cv(deltas), 0.15, "per-frame delta CV, \(label)")
                    let worst = settled.map { abs($0.estimate - $0.truth) }.max() ?? 0
                    XCTAssertLessThanOrEqual(worst, 0.3, "error, \(label)")
                }
            }
        }
    }

    func testSlowCloseIsMonotonic() {
        // A slow, steady lid never makes the estimate step back, closing or opening.
        for speed in [3.0, 1.0] {
            for direction in [-1.0, 1.0] {
                var est = LidAngleEstimator()
                let frames = simulate(duration: 20 / speed + 1, estimator: &est) { 100.2 + direction * speed * $0 }
                for (b, a) in zip(frames.dropFirst(), frames) {
                    XCTAssertGreaterThanOrEqual((b.estimate - a.estimate) * direction, -1e-9,
                                                "\(speed) deg/s, direction \(direction), t=\(b.t)")
                }
                XCTAssertEqual(frames.last!.estimate, frames.last!.truth, accuracy: 0.5)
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
        // Whole-degree steps every 2 ms would be 500 deg/s; the filter's velocity stops at 200 deg/s.
        for i in 0...5 { est.observe(100 - Double(i), at: Double(i) * 0.002) }
        XCTAssertEqual(est.velocity, -200)
        // The shown estimate adds at most a blend of 0.75 x |v| on top.
        let a = est.estimate(at: 0.010)!
        let b = est.estimate(at: 0.012)!
        XCTAssertLessThanOrEqual(abs(b - a), 1.75 * 200 * 0.002 + 1e-9)
    }

    func testTimeGoingBackwardsRestarts() {
        var est = LidAngleEstimator()
        for i in 0...30 { est.observe(100 - Double(i / 5), at: 1 + Double(i) / 60) }
        // A read stamped before the last one (a clock change) starts afresh at that reading.
        est.observe(90, at: 0.5)
        XCTAssertEqual(est.estimate(at: 0.5), 90)
        XCTAssertEqual(est.estimate(at: 0.6), 90)
        est.observe(90, at: 0.6)
        est.observe(89, at: 0.62)
        XCTAssertTrue((88.5...89.5).contains(est.estimate(at: 0.63)!))
    }

    func testNonFiniteInputIsIgnored() {
        var est = LidAngleEstimator()
        est.observe(.nan, at: 0)
        XCTAssertNil(est.estimate(at: 0))
        est.observe(100, at: 0)
        est.observe(.nan, at: 0.1)
        est.observe(.infinity, at: 0.1)
        est.observe(99, at: .nan)
        est.observe(99, at: .infinity)
        XCTAssertEqual(est.reading, 100)
        XCTAssertEqual(est.estimate(at: 0.2), 100)
        XCTAssertEqual(est.estimate(at: .nan), 100)
        XCTAssertEqual(est.estimate(at: .infinity), 100)
        // Still tracks normally afterwards.
        est.observe(99, at: 0.3)
        XCTAssertEqual(est.reading, 99)
    }

    func testJitterBetweenTwoReadingsStaysPut() {
        // A lid resting on the 100/101 boundary: the reading flickers 100, 101, 100, ...
        var est = LidAngleEstimator()
        var t = 0.0
        for i in 0..<40 {
            est.observe(i % 2 == 0 ? 100 : 101, at: t)
            for f in 1...3 {
                let e = est.estimate(at: t + Double(f) / 180)!
                XCTAssertTrue((99.5...101.5).contains(e), "at t=\(t), estimate \(e)")
                XCTAssertEqual(e, 100.5, accuracy: 0.5 + 1e-9)
            }
            t += 1.0 / 60
        }
        // Then it settles on 100.
        est.observe(100, at: t)
        for i in 1...60 { est.observe(100, at: t + Double(i) / 60) }
        XCTAssertEqual(est.estimate(at: t + 1), 100)
    }

    func testTenDegreesIsTrackedElevenSnaps() {
        var tracked = LidAngleEstimator()
        tracked.observe(100, at: 0)
        tracked.observe(90, at: 1.0 / 60)
        // Tracked: placed on the edge of the new window it came from.
        XCTAssertEqual(tracked.estimate(at: 1.0 / 60), 90.5)

        var snapped = LidAngleEstimator()
        snapped.observe(100, at: 0)
        snapped.observe(89, at: 1.0 / 60)
        // Snapped: exactly the new reading, no velocity.
        XCTAssertEqual(snapped.estimate(at: 1.0 / 60), 89)
        XCTAssertEqual(snapped.estimate(at: 0.2), 89)
    }
}
