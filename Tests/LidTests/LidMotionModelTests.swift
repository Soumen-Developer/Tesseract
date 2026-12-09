import LidRender
import XCTest
@testable import Lid
import TesseractCore

/// The motion model behind `LidController.motionSnapshot()`, driven with synthetic times.
final class LidMotionModelTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: CFTimeInterval = 1000
        var now: CFTimeInterval {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); value = newValue; lock.unlock() }
        }
    }

    private func settings() -> LidSettings {
        var s = LidSettings()
        s.useFixedStart = true
        s.thresholdDegrees = 140
        s.clearSeconds = 5
        return s
    }

    /// Whole-degree readings at 60 Hz of a lid closing at 25°/s, read at each refresh's tick time
    /// (the surface takes the display lead off the presentation time).
    func testProgressAdvancesEveryRefreshAtTickTimes() {
        let clock = Clock()
        let model = LidMotionModel()
        model.beginSession(effect: .duo, blur: true)
        let start = clock.now
        var shown: [Double] = []
        for i in 0..<180 {
            clock.now = start + Double(i) / 60
            let angle = (130 - 25 * (clock.now - start)).rounded()
            _ = model.ingest(angle, at: clock.now, settings: settings())
            shown.append(model.snapshot().progressAt(clock.now))
        }
        let steps = zip(shown.dropFirst(30), shown.dropFirst(31)).map { $1 - $0 }
        XCTAssertTrue(steps.allSatisfy { $0 > 0 }, "never a held frame while the lid closes: \(steps.filter { $0 <= 0 }.count) held")
        let mean = steps.reduce(0, +) / Double(steps.count)
        let windows = stride(from: 0, to: steps.count - 30, by: 30).map { Array(steps[$0..<$0 + 30]) }
        for window in windows {
            let m = window.reduce(0, +) / Double(window.count)
            let sd = (window.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(window.count)).squareRoot()
            XCTAssertLessThan(sd / m, 0.15, "velocity CV per 0.5 s window (mean step \(mean))")
        }
    }

    func testEndedSessionHoldsWhatItShowedAndReadsInactive() {
        let clock = Clock()
        let model = LidMotionModel()
        model.beginSession(effect: .iris, blur: false)
        // From above the fixed threshold: a first reading below it would be the start itself.
        _ = model.ingest(150, at: clock.now - 2, settings: settings())
        _ = model.ingest(60, at: clock.now, settings: settings())
        let shown = model.visual(at: clock.now).progress
        XCTAssertGreaterThan(shown, 0.3)
        model.endSession(at: clock.now)
        model.reset()
        let snapshot = model.snapshot()
        XCTAssertFalse(snapshot.active)
        XCTAssertNotNil(snapshot.stateAt, "progress and defocus come from one locked read")
        XCTAssertEqual(snapshot.effect, .iris)
        XCTAssertEqual(snapshot.progressAt(clock.now + 1), shown, accuracy: 1e-12, "held for the surface's own end ramp")
        XCTAssertEqual(model.visual(at: clock.now).progress, 0, "the live state is free for the next session")
    }

    func testGateClosingEasesOutAndMovingAgainTakesTheLarger() {
        let clock = Clock()
        let model = LidMotionModel()
        model.beginSession(effect: .duo, blur: true)
        // From above the fixed threshold: a first reading below it would be the start itself.
        _ = model.ingest(150, at: clock.now - 2, settings: settings())
        _ = model.ingest(60, at: clock.now, settings: settings())
        let before = model.visual(at: clock.now)
        model.closeGate(at: clock.now)
        XCTAssertEqual(model.visual(at: clock.now), before, "no step when the gate closes")
        XCTAssertEqual(model.visual(at: clock.now + 0.3).progress, before.progress * 0.5, accuracy: 1e-9)
        XCTAssertEqual(model.visual(at: clock.now + 0.6), .clear)
        XCTAssertEqual(model.clearEnd ?? 0, clock.now + 0.6, accuracy: 1e-9)
        // Moving again mid-clear (fresh engine: from the threshold): the larger of the two shows.
        _ = model.ingest(130, at: clock.now + 0.1, settings: settings())
        let mixed = model.visual(at: clock.now + 0.1).progress
        XCTAssertEqual(mixed, before.clearing(elapsed: 0.1).progress, accuracy: 1e-9)
    }
}
