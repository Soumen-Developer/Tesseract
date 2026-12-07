import XCTest
@testable import TesseractCore

final class LidPollingPolicyTests: XCTestCase {
    func testDisabledIsZero() {
        var p = LidPollingPolicy()
        XCTAssertEqual(p.rate(angle: 50, at: 0, enabled: false), 0)
    }

    func testStableIsFour() {
        var p = LidPollingPolicy()
        XCTAssertEqual(p.rate(angle: 50, at: 0, enabled: true), 4)
        XCTAssertEqual(p.rate(angle: 50, at: 0.25, enabled: true), 4)
        XCTAssertEqual(p.rate(angle: nil, at: 0.5, enabled: true), 4)
    }

    func testMoveIsSixty() {
        var p = LidPollingPolicy()
        _ = p.rate(angle: 50, at: 0, enabled: true)
        XCTAssertEqual(p.rate(angle: 52, at: 0.25, enabled: true), 60)
    }

    func testDropsBackAfter1500ms() {
        var p = LidPollingPolicy()
        _ = p.rate(angle: 50, at: 0, enabled: true)
        XCTAssertEqual(p.rate(angle: 52, at: 1, enabled: true), 60)
        XCTAssertEqual(p.rate(angle: 52, at: 2.4, enabled: true), 60)
        XCTAssertEqual(p.rate(angle: 52, at: 2.6, enabled: true), 4)
    }

    func testSubDegreeJitterStaysFour() {
        var p = LidPollingPolicy()
        _ = p.rate(angle: 50, at: 0, enabled: true)
        XCTAssertEqual(p.rate(angle: 50.6, at: 0.25, enabled: true), 4)
        XCTAssertEqual(p.rate(angle: 49.5, at: 0.5, enabled: true), 4)
    }

    func testDisablingResets() {
        var p = LidPollingPolicy()
        _ = p.rate(angle: 50, at: 0, enabled: true)
        XCTAssertEqual(p.rate(angle: 60, at: 0.1, enabled: true), 60)
        XCTAssertEqual(p.rate(angle: 60, at: 0.2, enabled: false), 0)
        XCTAssertEqual(p.rate(angle: 60, at: 0.3, enabled: true), 4)
    }

    func testNilHoldsSixtyWhileActive() {
        var p = LidPollingPolicy()
        _ = p.rate(angle: 50, at: 0, enabled: true)
        XCTAssertEqual(p.rate(angle: 52, at: 1, enabled: true), 60)
        XCTAssertEqual(p.rate(angle: nil, at: 1.5, enabled: true), 60)
        XCTAssertEqual(p.rate(angle: nil, at: 2.6, enabled: true), 4)
    }
}
