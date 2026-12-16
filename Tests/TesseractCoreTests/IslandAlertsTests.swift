import XCTest
@testable import TesseractCore

final class IslandAlertsTests: XCTestCase {
    private func r(_ p: Int, ac: Bool = false, charged: Bool = false) -> BatteryReading {
        BatteryReading(percent: p, onAC: ac, isCharging: ac && !charged, isCharged: charged)
    }
    private let t = Date(timeIntervalSince1970: 1_000)

    func testBatteryBaselineSilent() {
        var d = BatteryAlertDetector()
        XCTAssertNil(d.observe(r(50, ac: true)))
        XCTAssertNil(d.observe(r(50, ac: true)))
    }

    func testPlugAndUnplug() {
        var d = BatteryAlertDetector()
        _ = d.observe(r(50))
        XCTAssertEqual(d.observe(r(50, ac: true)), .pluggedIn(percent: 50))
        XCTAssertEqual(d.observe(r(51)), .unplugged(percent: 51))
    }

    func testFullyChargedOnce() {
        var d = BatteryAlertDetector()
        _ = d.observe(r(99, ac: true))
        XCTAssertEqual(d.observe(r(100, ac: true, charged: true)), .fullyCharged)
        XCTAssertNil(d.observe(r(100, ac: true, charged: true)))
        XCTAssertNil(d.observe(r(99, ac: true)))
        XCTAssertEqual(d.observe(r(100, ac: true, charged: true)), .fullyCharged)
    }

    func testLowAt20And10OncePerDischarge() {
        var d = BatteryAlertDetector()
        _ = d.observe(r(22))
        XCTAssertNil(d.observe(r(21)))
        XCTAssertEqual(d.observe(r(20)), .lowBattery(percent: 20))
        XCTAssertNil(d.observe(r(19)))
        XCTAssertNil(d.observe(r(11)))
        XCTAssertEqual(d.observe(r(10)), .lowBattery(percent: 10))
        XCTAssertNil(d.observe(r(9)))
        XCTAssertEqual(d.observe(r(9, ac: true)), .pluggedIn(percent: 9))
        XCTAssertEqual(d.observe(r(15)), .unplugged(percent: 15))
        XCTAssertEqual(d.observe(r(14)), .lowBattery(percent: 20))
    }

    func testLowBaselineCountsAsFired() {
        var d = BatteryAlertDetector()
        XCTAssertNil(d.observe(r(18)))
        XCTAssertNil(d.observe(r(17)))
        XCTAssertEqual(d.observe(r(10)), .lowBattery(percent: 10))
    }

    func testNoLowWhileOnAC() {
        var d = BatteryAlertDetector()
        _ = d.observe(r(30, ac: true))
        XCTAssertNil(d.observe(r(15, ac: true)))
    }

    func testPriorityPlugOverFullyCharged() {
        var d = BatteryAlertDetector()
        _ = d.observe(r(100))
        XCTAssertEqual(d.observe(r(100, ac: true, charged: true)), .pluggedIn(percent: 100))
    }

    func testWiFiBaselineSilent() {
        var f = WiFiAlertFilter()
        f.observe(connected: true, at: t)
        XCTAssertNil(f.settleDeadline)
        XCTAssertNil(f.settle(now: t.addingTimeInterval(10)))
    }

    func testWiFiChangeReported() {
        var f = WiFiAlertFilter()
        f.observe(connected: true, at: t)
        f.observe(connected: false, at: t.addingTimeInterval(1))
        XCTAssertEqual(f.settleDeadline, t.addingTimeInterval(4))
        XCTAssertNil(f.settle(now: t.addingTimeInterval(3.9)))
        XCTAssertEqual(f.settle(now: t.addingTimeInterval(4)), .wifiDisconnected)
        XCTAssertNil(f.settle(now: t.addingTimeInterval(5)))
    }

    func testWiFiFlapIgnored() {
        var f = WiFiAlertFilter()
        f.observe(connected: true, at: t)
        f.observe(connected: false, at: t.addingTimeInterval(1))
        f.observe(connected: true, at: t.addingTimeInterval(2))
        XCTAssertEqual(f.settleDeadline, t.addingTimeInterval(5))
        XCTAssertNil(f.settle(now: t.addingTimeInterval(5)))
        XCTAssertNil(f.settleDeadline)
    }

    func testWakeSuppressesWiFiChange() {
        var f = WiFiAlertFilter()
        f.observe(connected: true, at: t)
        f.suppress(until: t.addingTimeInterval(10))
        f.observe(connected: false, at: t.addingTimeInterval(2))
        XCTAssertNil(f.settleDeadline)
        XCTAssertNil(f.settle(now: t.addingTimeInterval(20)))
        f.observe(connected: true, at: t.addingTimeInterval(30))
        XCTAssertEqual(f.settle(now: t.addingTimeInterval(33)), .wifiConnected)
    }

    /// A change seen just before sleep is dropped by the wake suppression, and the baseline becomes
    /// what was last seen; so the next real change after wake is reported, not swallowed.
    func testWakeSuppressionTakesTheLatestStateAsBaseline() {
        var f = WiFiAlertFilter()
        f.observe(connected: false, at: t)
        f.observe(connected: true, at: t.addingTimeInterval(1))   // pending when the Mac sleeps
        f.suppress(until: t.addingTimeInterval(7))
        XCTAssertNil(f.settle(now: t.addingTimeInterval(8)), "the pending change is dropped, silently")
        f.observe(connected: false, at: t.addingTimeInterval(20))   // a real disconnect later on
        XCTAssertEqual(f.settle(now: t.addingTimeInterval(23)), .wifiDisconnected)
    }

    /// Without the new baseline, a later flap (down and straight back up) would end on a state that
    /// differs from the stale baseline and pop up a spurious "connected".
    func testWakeSuppressionThenFlapIsSilent() {
        var f = WiFiAlertFilter()
        f.observe(connected: false, at: t)
        f.observe(connected: true, at: t.addingTimeInterval(1))   // pending when the Mac sleeps
        f.suppress(until: t.addingTimeInterval(7))
        f.observe(connected: false, at: t.addingTimeInterval(20))
        f.observe(connected: true, at: t.addingTimeInterval(21))   // a 1 s flap
        XCTAssertNil(f.settle(now: t.addingTimeInterval(24)))
    }

    func testWakeSuppressesBluetoothBurst() {
        var g = BluetoothAlertGate()
        g.started(at: t)
        XCTAssertFalse(g.allows(at: t.addingTimeInterval(4)))
        XCTAssertTrue(g.allows(at: t.addingTimeInterval(6)))
    }

    func testBluetoothKinds() {
        for m: UInt32 in [0x01, 0x02, 0x06] { XCTAssertEqual(BluetoothAlertGate.kind(major: 0x04, minor: m), .headphones) }
        XCTAssertEqual(BluetoothAlertGate.kind(major: 0x04, minor: 0x05), .speaker)
        XCTAssertEqual(BluetoothAlertGate.kind(major: 0x04, minor: 0x0A), .generic)
        XCTAssertEqual(BluetoothAlertGate.kind(major: 0x05, minor: 0x10), .keyboard)
        XCTAssertEqual(BluetoothAlertGate.kind(major: 0x05, minor: 0x20), .mouse)
        XCTAssertEqual(BluetoothAlertGate.kind(major: 0x05, minor: 0x02), .gameController)
        XCTAssertEqual(BluetoothAlertGate.kind(major: 0x05, minor: 0x00), .generic)
        XCTAssertEqual(BluetoothAlertGate.kind(major: 0x02, minor: 0x02), .generic)
    }
}
