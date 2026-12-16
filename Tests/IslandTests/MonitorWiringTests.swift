import XCTest
import CoreGraphics
import TesseractCore
@testable import Island

/// A monitor that records start and stop and never touches the system.
@MainActor
class FakeMonitor: IslandAlertMonitor {
    private(set) var starts = 0
    private(set) var stops = 0
    var isRunning: Bool { starts > stops }
    func start() { starts += 1 }
    func stop() { stops += 1 }
}

@MainActor
final class FakeBluetoothMonitor: FakeMonitor, IslandBluetoothMonitoring {
    var currentAccess: BluetoothMonitor.Access = .unknown
}

/// Fake factories: they keep what they made and the callbacks they were handed, so a test can feed
/// readings, Wi-Fi changes and Bluetooth events by hand.
@MainActor
final class FakeMonitors {
    private(set) var power: FakeMonitor?
    private(set) var wifi: FakeMonitor?
    private(set) var bluetooth: FakeBluetoothMonitor?
    private(set) var powerMade = 0, wifiMade = 0, bluetoothMade = 0
    var bluetoothAccess: BluetoothMonitor.Access = .unknown

    private(set) var onReading: (BatteryReading) -> Void = { _ in }
    private(set) var onWiFi: (Bool) -> Void = { _ in }
    private(set) var onBluetooth: (Bool, String, UInt32, UInt32) -> Void = { _, _, _, _ in }

    var monitors: IslandMonitors {
        IslandMonitors(
            power: { [unowned self] onReading in
                self.powerMade += 1
                self.onReading = onReading
                let m = FakeMonitor()
                self.power = m
                return m
            },
            wifi: { [unowned self] onChange in
                self.wifiMade += 1
                self.onWiFi = onChange
                let m = FakeMonitor()
                self.wifi = m
                return m
            },
            bluetooth: { [unowned self] onEvent in
                self.bluetoothMade += 1
                self.onBluetooth = onEvent
                let m = FakeBluetoothMonitor()
                m.currentAccess = self.bluetoothAccess
                self.bluetooth = m
                return m
            })
    }
}

extension IslandMonitors {
    /// For tests that don't look at alerts: nothing is made that touches the system.
    @MainActor static var inert: IslandMonitors {
        IslandMonitors(power: { _ in FakeMonitor() },
                       wifi: { _ in FakeMonitor() },
                       bluetooth: { _ in FakeBluetoothMonitor() })
    }
}

@MainActor
final class MonitorWiringTests: XCTestCase {
    private let ownerMac = IslandScreen(
        id: "built-in",
        frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
        visibleFrame: CGRect(x: 0, y: 51, width: 1470, height: 872),
        leftArea: CGRect(x: 0, y: 924, width: 645.5, height: 32),
        rightArea: CGRect(x: 824.5, y: 924, width: 645.5, height: 32),
        safeTop: 32, isBuiltIn: true, isMain: true)

    private var fakes: FakeMonitors!

    private func makeController() -> IslandController {
        let screens = [ownerMac]
        let fakes = FakeMonitors()
        self.fakes = fakes
        let c = IslandController(helperLocation: nil, screens: { screens }, monitors: fakes.monitors)
        c.ordersPanelsFront = false
        addTeardownBlock { @MainActor in
            var off = IslandSettings()
            off.enabled = false
            c.apply(off)
        }
        return c
    }

    private func onAC(_ percent: Int) -> BatteryReading {
        BatteryReading(percent: percent, onAC: true, isCharging: true, isCharged: false)
    }

    private func onBattery(_ percent: Int) -> BatteryReading {
        BatteryReading(percent: percent, onAC: false, isCharging: false, isCharged: false)
    }

    // MARK: - Starting and stopping

    func testBatteryOffDoesNotStartMonitor() {
        let c = makeController()
        var s = IslandSettings()
        s.batteryAlerts = false
        c.apply(s)
        XCTAssertEqual(fakes.powerMade, 0, "no power-source monitor while battery alerts are off")

        s.batteryAlerts = true
        c.apply(s)
        XCTAssertEqual(fakes.powerMade, 1)
        XCTAssertEqual(fakes.power?.isRunning, true)
        c.apply(s)   // the same settings again change nothing
        XCTAssertEqual(fakes.powerMade, 1)
        XCTAssertEqual(fakes.power?.starts, 1)

        s.batteryAlerts = false
        c.apply(s)
        XCTAssertEqual(fakes.power?.isRunning, false, "switching battery alerts off stops the monitor")
    }

    func testIslandOffStartsNoMonitors() {
        let c = makeController()
        var s = IslandSettings()
        s.enabled = false
        s.bluetoothAlerts = true
        c.apply(s)
        XCTAssertEqual(fakes.powerMade + fakes.wifiMade + fakes.bluetoothMade, 0)

        s.enabled = true
        c.apply(s)
        XCTAssertEqual(fakes.power?.isRunning, true)
        XCTAssertEqual(fakes.wifi?.isRunning, true)
        XCTAssertEqual(fakes.bluetooth?.isRunning, true)

        s.enabled = false
        c.apply(s)
        XCTAssertEqual(fakes.power?.isRunning, false, "turning the island off stops every monitor")
        XCTAssertEqual(fakes.wifi?.isRunning, false)
        XCTAssertEqual(fakes.bluetooth?.isRunning, false)
    }

    func testBluetoothOffByDefaultNotStarted() {
        let c = makeController()
        fakes.bluetoothAccess = .denied
        c.apply(IslandSettings())
        XCTAssertEqual(fakes.bluetoothMade, 0, "Bluetooth is off by default: nothing Bluetooth is made")
        XCTAssertEqual(c.bluetoothAccess, .unknown, "and its access isn't read")

        var s = IslandSettings()
        s.bluetoothAlerts = true
        c.apply(s)
        XCTAssertEqual(fakes.bluetoothMade, 1)
        XCTAssertEqual(fakes.bluetooth?.isRunning, true)
        XCTAssertEqual(c.bluetoothAccess, .denied, "access is read when the switch is turned on")

        s.bluetoothAlerts = false
        c.apply(s)
        XCTAssertEqual(fakes.bluetooth?.isRunning, false)
        XCTAssertEqual(c.bluetoothAccess, .unknown, "not known while off")
    }

    func testRefreshBluetoothAccessReadsOnlyWhileSwitchedOn() {
        let c = makeController()
        c.apply(IslandSettings())
        c.refreshBluetoothAccess()
        XCTAssertEqual(fakes.bluetoothMade, 0, "with Bluetooth alerts off, a refresh makes nothing Bluetooth")
        XCTAssertEqual(c.bluetoothAccess, .unknown, "and reads nothing")

        var s = IslandSettings()
        s.bluetoothAlerts = true
        c.apply(s)
        XCTAssertEqual(c.bluetoothAccess, .unknown, "not decided yet at switch-on")
        fakes.bluetooth?.currentAccess = .denied   // the user answered the prompt
        c.refreshBluetoothAccess()
        XCTAssertEqual(c.bluetoothAccess, .denied, "the page's refresh picks up the answer")

        s.enabled = false
        c.apply(s)
        fakes.bluetooth?.currentAccess = .allowed
        c.refreshBluetoothAccess()
        XCTAssertEqual(c.bluetoothAccess, .unknown, "with the island off, a refresh reads nothing")
        XCTAssertEqual(fakes.bluetoothMade, 1)
    }

    // MARK: - Alerts

    func testUnpluggedReadingQueuesAlert() {
        let c = makeController()
        c.apply(IslandSettings())
        fakes.onReading(onAC(80))   // the baseline: no alert
        XCTAssertEqual(c.model.presentation, .hidden)
        fakes.onReading(onBattery(80))
        XCTAssertEqual(c.model.presentation, .popup(.unplugged(percent: 80)))
    }

    func testLowBatteryShowsCurrentPercent() {
        let c = makeController()
        c.apply(IslandSettings())
        fakes.onReading(onAC(30))
        fakes.onReading(onBattery(18))
        XCTAssertEqual(c.model.presentation, .popup(.unplugged(percent: 18)))
        c.islandClicked()   // a click dismisses the pop-up
        XCTAssertEqual(c.model.presentation, .hidden)
        fakes.onReading(onBattery(17))
        XCTAssertEqual(c.model.presentation, .popup(.lowBattery(percent: 20)))
        XCTAssertEqual(c.viewState.batteryPercent, 17, "the view shows the current percent")
        XCTAssertEqual(AlertView.content(for: .lowBattery(percent: 20), batteryPercent: 17).text,
                       "Battery low · 17 %")
    }

    func testSwitchingWiFiOffDropsQueued() throws {
        let c = makeController()
        var s = IslandSettings()
        c.apply(s)
        fakes.onReading(onAC(50))
        fakes.onWiFi(true)            // the first update is the current state
        fakes.onWiFi(false)
        let deadline = try XCTUnwrap(c.wifiSettleDeadlineForTesting, "one one-shot timer for the settle deadline")
        fakes.onReading(onBattery(50))   // shown first
        c.wifiSettleTimerFired(now: deadline)
        XCTAssertEqual(c.model.presentation, .popup(.unplugged(percent: 50)), "Wi-Fi waits behind the shown pop-up")
        XCTAssertNil(c.wifiSettleDeadlineForTesting)

        s.wifiAlerts = false
        c.apply(s)
        XCTAssertEqual(fakes.wifi?.isRunning, false)
        c.islandClicked()
        XCTAssertEqual(c.model.presentation, .hidden, "the queued Wi-Fi pop-up was dropped")
    }

    func testWiFiShownAfterSettle() throws {
        let c = makeController()
        c.apply(IslandSettings())
        fakes.onWiFi(false)
        fakes.onWiFi(true)
        let deadline = try XCTUnwrap(c.wifiSettleDeadlineForTesting)
        c.wifiSettleTimerFired(now: deadline)
        XCTAssertEqual(c.model.presentation, .popup(.wifiConnected))
    }

    func testWiFiSettleHeldUpBySleepIsQuiet() throws {
        let c = makeController()
        c.apply(IslandSettings())
        fakes.onWiFi(true)
        fakes.onWiFi(false)
        let deadline = try XCTUnwrap(c.wifiSettleDeadlineForTesting)
        c.wifiSettleTimerFired(now: deadline.addingTimeInterval(600))   // the Mac slept past the deadline
        XCTAssertEqual(c.model.presentation, .hidden)
        fakes.onWiFi(false)   // the same state again is no change
        if let again = c.wifiSettleDeadlineForTesting { c.wifiSettleTimerFired(now: again) }
        XCTAssertEqual(c.model.presentation, .hidden, "the change across sleep became the baseline")
    }

    func testPopupDropsBelowNotchButNotPill() {
        let notch = IslandLayout(placement: .notch(screenID: "n", rect: CGRect(x: 0, y: 924, width: 179, height: 32)))
        XCTAssertEqual(notch.size(for: .popup), CGSize(width: 179 + 2 * IslandLayout.popupSide, height: 32 + IslandLayout.popupDrop))
        let pill = IslandLayout(placement: .pill(screenID: "p", topCenter: .zero))
        XCTAssertEqual(pill.size(for: .popup).height, IslandLayout.pillBase.height)
    }

    func testWakeSuppressesWiFiChange() {
        let c = makeController()
        c.apply(IslandSettings())
        fakes.onWiFi(true)
        c.systemDidWake()
        fakes.onWiFi(false)
        XCTAssertNil(c.wifiSettleDeadlineForTesting, "a change right after wake updates the baseline silently")
        XCTAssertEqual(c.model.presentation, .hidden)
    }

    func testBluetoothBurstAtStartSuppressed() {
        let c = makeController()
        var s = IslandSettings()
        s.bluetoothAlerts = true
        c.apply(s)
        fakes.onBluetooth(true, "AirPods", 0x04, 0x01)   // already connected: reported at registration
        XCTAssertEqual(c.model.presentation, .hidden, "devices connected at start don't pop up")

        c.bluetoothGateStartedForTesting(at: Date().addingTimeInterval(-10))
        fakes.onBluetooth(true, "AirPods", 0x04, 0x01)
        XCTAssertEqual(c.model.presentation, .popup(.bluetoothConnected(name: "AirPods", kind: .headphones)))

        s.bluetoothAlerts = false
        c.apply(s)
        XCTAssertEqual(c.model.presentation, .hidden, "switching Bluetooth off drops its shown pop-up")
    }

    func testWakeRestartsBluetoothQuietPeriod() {
        let c = makeController()
        var s = IslandSettings()
        s.bluetoothAlerts = true
        c.apply(s)
        c.bluetoothGateStartedForTesting(at: Date().addingTimeInterval(-10))
        fakes.bluetoothAccess = .allowed
        fakes.bluetooth?.currentAccess = .allowed
        c.systemDidWake()
        XCTAssertEqual(c.bluetoothAccess, .allowed, "access is read again on wake")
        fakes.onBluetooth(true, "Keyboard", 0x05, 0x40)
        XCTAssertEqual(c.model.presentation, .hidden, "reconnects at wake don't pop up")
    }

    // MARK: - Alert view

    func testAlertContent() {
        func c(_ a: IslandAlert, _ p: Int? = nil) -> AlertView.Content { AlertView.content(for: a, batteryPercent: p) }
        XCTAssertEqual(c(.pluggedIn(percent: 42)).text, "Charging · 42 %")
        XCTAssertEqual(c(.unplugged(percent: 42)).text, "On battery · 42 %")
        XCTAssertEqual(c(.fullyCharged).text, "Fully charged")
        XCTAssertEqual(c(.lowBattery(percent: 10)).text, "Battery low · 10 %", "without a reading, the alert's own percent")
        XCTAssertEqual(c(.bluetoothConnected(name: "AirPods", kind: .headphones)).text, "AirPods connected")
        XCTAssertEqual(c(.bluetoothDisconnected(name: "Mouse", kind: .mouse)).text, "Mouse disconnected")
        XCTAssertEqual(c(.wifiConnected).text, "Wi-Fi connected")
        XCTAssertEqual(c(.wifiDisconnected).text, "Wi-Fi disconnected")
        XCTAssertEqual(c(.wifiDisconnected).symbol, "wifi.slash")
        XCTAssertEqual(c(.bluetoothConnected(name: "X", kind: .speaker)).symbol, "hifispeaker.fill")
        XCTAssertEqual(c(.bluetoothConnected(name: "X", kind: .gameController)).symbol, "gamecontroller.fill")
        XCTAssertEqual(c(.bluetoothConnected(name: "X", kind: .generic)).symbol, "dot.radiowaves.left.and.right")
        XCTAssertEqual(c(.pluggedIn(percent: 1)).symbol, "battery.100.bolt")
        // Every symbol used must exist (all are from SF Symbols 3 or earlier, so macOS 12+).
        let all: [IslandAlert] = [.pluggedIn(percent: 5), .unplugged(percent: 5), .unplugged(percent: 60),
                                  .unplugged(percent: 90), .fullyCharged, .lowBattery(percent: 10), .wifiConnected,
                                  .wifiDisconnected, .timerDone]
            + [BluetoothKind.headphones, .speaker, .keyboard, .mouse, .gameController, .generic]
                .flatMap { [IslandAlert.bluetoothConnected(name: "x", kind: $0), .bluetoothDisconnected(name: "x", kind: $0)] }
        for alert in all {
            let symbol = AlertView.content(for: alert, batteryPercent: nil).symbol
            XCTAssertNotNil(NSImage(systemSymbolName: symbol, accessibilityDescription: nil), symbol)
        }
    }

    // MARK: - Power source parsing

    func testPowerSourceDescriptionParsing() {
        let d: [String: Any] = ["Type": "InternalBattery", "Current Capacity": 42, "Max Capacity": 100,
                                "Power Source State": "AC Power", "Is Charging": true, "Is Charged": false]
        XCTAssertEqual(PowerSourceMonitor.reading(from: d),
                       BatteryReading(percent: 42, onAC: true, isCharging: true, isCharged: false))
        let battery: [String: Any] = ["Type": "InternalBattery", "Current Capacity": 3000, "Max Capacity": 6000,
                                      "Power Source State": "Battery Power", "Is Charging": false]
        XCTAssertEqual(PowerSourceMonitor.reading(from: battery),
                       BatteryReading(percent: 50, onAC: false, isCharging: false, isCharged: false))
        XCTAssertNil(PowerSourceMonitor.reading(from: ["Type": "UPS", "Current Capacity": 1, "Max Capacity": 2]),
                     "only the internal battery counts")
        XCTAssertNil(PowerSourceMonitor.reading(from: ["Type": "InternalBattery", "Max Capacity": 0]))
    }
}

/// A registration that records being withdrawn.
final class FakeToken: BluetoothNotificationToken {
    private(set) var unregistered = 0
    func unregister() { unregistered += 1 }
}

@MainActor
final class MonitorInternalsTests: XCTestCase {
    private let airPods = BluetoothMonitor.Device(key: "aa-bb", name: "AirPods", major: 0x04, minor: 0x01)

    /// IOBluetooth may report already-connected devices from inside the connect registration; those
    /// devices must still get a disconnect notification. No real Bluetooth: the registration is faked.
    func testDeviceReportedDuringStartGetsDisconnectRegistration() {
        var events: [Bool] = []
        let connectToken = FakeToken()
        var disconnectTokens: [FakeToken] = []
        let airPods = self.airPods
        let monitor = BluetoothMonitor(onEvent: { connected, _, _, _ in events.append(connected) },
                                       registerConnect: { monitor in
            monitor.connected(airPods) {
                let token = FakeToken()
                disconnectTokens.append(token)
                return token
            }
            return connectToken
        })
        monitor.start()
        XCTAssertEqual(monitor.disconnectRegistrationCount, 1, "the device connected at start can report its disconnect")
        XCTAssertEqual(events, [true])

        monitor.connected(airPods) { XCTFail("one disconnect notification per device"); return nil }
        monitor.disconnected(airPods)
        XCTAssertEqual(monitor.disconnectRegistrationCount, 0)
        XCTAssertEqual(events, [true, true, false])

        monitor.connected(airPods) {
            let token = FakeToken()
            disconnectTokens.append(token)
            return token
        }
        monitor.stop()
        XCTAssertEqual(connectToken.unregistered, 1, "stop unregisters the connect notification")
        XCTAssertEqual(disconnectTokens.last?.unregistered, 1, "and every disconnect notification")
        XCTAssertEqual(monitor.disconnectRegistrationCount, 0)
        monitor.connected(airPods) { XCTFail("nothing registers after stop"); return nil }
        XCTAssertEqual(events, [true, true, false, true], "and nothing is reported after stop")
    }

    /// NWPathMonitor also fires for DNS, gateway or address changes with the status unchanged; only
    /// status changes go on.
    func testWiFiForwardsOnlyStatusChanges() {
        var changes: [Bool] = []
        let monitor = WiFiMonitor(onChange: { changes.append($0) })
        monitor.pathUpdated(connected: true)
        monitor.pathUpdated(connected: true)
        monitor.pathUpdated(connected: false)
        monitor.pathUpdated(connected: false)
        monitor.pathUpdated(connected: true)
        XCTAssertEqual(changes, [true, false, true])
    }
}
