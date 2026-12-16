import XCTest
@testable import TesseractCore

final class IslandSettingsTests: XCTestCase {
    func testDefaults() {
        let s = IslandSettings()
        XCTAssertTrue(s.enabled)
        XCTAssertEqual(s.screen, .automatic)
        XCTAssertTrue(s.openOnHover)
        XCTAssertEqual(s.hoverDelay, 0.3)
        XCTAssertTrue(s.nowPlaying)
        XCTAssertTrue(s.batteryAlerts)
        XCTAssertFalse(s.bluetoothAlerts)
        XCTAssertTrue(s.wifiAlerts)
        XCTAssertTrue(s.timer)
        XCTAssertEqual(TesseractSettings().island, s)
    }

    func testDecodesV02SettingsWithoutIsland() throws {
        var old = TesseractSettings()
        old.lid.enabled = true
        old.lid.clearSeconds = 4
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        XCTAssertNotNil(object["island"])
        object.removeValue(forKey: "island")
        let data = try JSONSerialization.data(withJSONObject: object)
        let s = try JSONDecoder().decode(TesseractSettings.self, from: data)
        XCTAssertEqual(s.island, IslandSettings())
        XCTAssertTrue(s.lid.enabled)
        XCTAssertEqual(s.lid.clearSeconds, 4)
    }

    func testOneBadFieldKeepsTheRest() throws {
        let json = #"{"enabled":false,"screen":"bogus","hoverDelay":0.5,"wifiAlerts":false}"#
        let s = try JSONDecoder().decode(IslandSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.screen, .automatic)
        XCTAssertFalse(s.enabled)
        XCTAssertEqual(s.hoverDelay, 0.5)
        XCTAssertFalse(s.wifiAlerts)
        XCTAssertTrue(s.batteryAlerts)
    }

    func testHoverDelayClamped() throws {
        var s = IslandSettings()
        s.hoverDelay = 5
        XCTAssertEqual(s.hoverDelay, 1)
        s.hoverDelay = 0
        XCTAssertEqual(s.hoverDelay, 0.1)
        let decoded = try JSONDecoder().decode(IslandSettings.self, from: Data(#"{"hoverDelay":5}"#.utf8))
        XCTAssertEqual(decoded.hoverDelay, 1)
    }

    func testRoundTrip() throws {
        var s = IslandSettings()
        s.enabled = false
        s.screen = .all
        s.openOnHover = false
        s.hoverDelay = 0.7
        s.nowPlaying = false
        s.batteryAlerts = false
        s.bluetoothAlerts = true
        s.wifiAlerts = false
        s.timer = false
        let back = try JSONDecoder().decode(IslandSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
        var all = TesseractSettings()
        all.island = s
        XCTAssertEqual(try JSONDecoder().decode(TesseractSettings.self, from: JSONEncoder().encode(all)), all)
    }
}
