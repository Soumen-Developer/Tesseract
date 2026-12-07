import XCTest
@testable import TesseractCore

final class LidMathTests: XCTestCase {
    func testDecodeValid() {
        XCTAssertEqual(LidMath.decodeReport([1, 0x6E, 0x00]), 110)
    }

    func testDecodeRejects() {
        XCTAssertNil(LidMath.decodeReport([2, 10, 0]))
        XCTAssertNil(LidMath.decodeReport([1, 0xB5, 0]))
        XCTAssertNil(LidMath.decodeReport([1, 5]))
    }

    func testProgressEndpoints() {
        XCTAssertEqual(LidMath.progress(angle: 120, threshold: 100), 0)
        XCTAssertEqual(LidMath.progress(angle: 100, threshold: 100), 0)
        XCTAssertEqual(LidMath.progress(angle: 5, threshold: 100), 1)
        let t = 50.0 / 95.0
        XCTAssertEqual(LidMath.progress(angle: 50, threshold: 100), t * t * (3 - 2 * t), accuracy: 0.001)
    }

    func testThresholdClamped() {
        XCTAssertEqual(LidMath.progress(angle: 50, threshold: 200), LidMath.progress(angle: 50, threshold: 140))
        XCTAssertEqual(LidMath.progress(angle: 50, threshold: 10), LidMath.progress(angle: 50, threshold: 60))
    }

    func testNonFiniteIsZero() {
        XCTAssertEqual(LidMath.progress(angle: .nan, threshold: 100), 0)
        XCTAssertEqual(LidMath.smooth(current: .infinity, target: 1, dt: 0.016), 0)
    }

    func testSmoothApproachesAndSnaps() {
        let one = LidMath.smooth(current: 0, target: 1, dt: 0.045)
        XCTAssertEqual(one, 1 - exp(-1.0), accuracy: 0.01)
        var v = 0.0
        for _ in 0..<2000 { v = LidMath.smooth(current: v, target: 1, dt: 1.0 / 60) }
        XCTAssertEqual(v, 1)
    }
}
