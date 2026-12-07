import XCTest
@testable import TesseractCore

final class SettingsTests: XCTestCase {
    private var suites: [String] = []

    private func makeDefaults() -> UserDefaults {
        let name = UUID().uuidString
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    private func makeStore() -> SettingsStore {
        SettingsStore(defaults: makeDefaults())
    }

    override func tearDown() {
        for name in suites { UserDefaults().removePersistentDomain(forName: name) }
        suites.removeAll()
        super.tearDown()
    }

    func testDefaults() {
        let s = TesseractSettings()
        XCTAssertTrue(s.wallpaperEnabled)
        XCTAssertEqual(s.assignment, ScreenAssignment())
        XCTAssertNil(s.assignment.allScreensVideoID)
        XCTAssertTrue(s.assignment.perScreen.isEmpty)
        XCTAssertFalse(s.assignment.usePerScreen)
        XCTAssertEqual(s.fit, .fill)
        XCTAssertEqual(s.speed, 1.0)
        XCTAssertEqual(s.rotateMinutes, 0)
        XCTAssertTrue(s.matchLockScreen)
        XCTAssertTrue(s.optimizeOnImport)
        XCTAssertEqual(s.pause, PauseRules())
        XCTAssertTrue(s.pause.whenCovered)
        XCTAssertTrue(s.pause.whenAsleep)
        XCTAssertTrue(s.pause.inLowPower)
        XCTAssertFalse(s.pause.onBattery)
        XCTAssertFalse(s.userPaused)
        XCTAssertFalse(s.onboardingDone)
        XCTAssertTrue(s.savedSystemWallpapers.isEmpty)
        XCTAssertEqual(s.schemaVersion, 1)
    }

    func testRoundTrip() {
        let store = makeStore()
        var s = TesseractSettings()
        s.fit = .fit
        s.speed = 1.5
        s.rotateMinutes = 15
        s.userPaused = true
        s.pause.onBattery = true
        s.assignment.allScreensVideoID = UUID()
        s.assignment.perScreen["Built-in#1"] = UUID()
        s.assignment.usePerScreen = true
        s.savedSystemWallpapers["Built-in#1"] = URL(fileURLWithPath: "/tmp/wall.heic")
        store.save(s)
        XCTAssertEqual(store.load(), s)
    }

    func testUnknownAndMissingKeysFallBackPerField() throws {
        let json = Data(#"{"fit":"fit","futureKey":42}"#.utf8)
        let s = try JSONDecoder().decode(TesseractSettings.self, from: json)
        XCTAssertEqual(s.fit, .fit)
        XCTAssertEqual(s.speed, 1.0)
        XCTAssertFalse(s.pause.onBattery)
    }

    func testUnknownEnumCaseFallsBackOnlyThatField() throws {
        let json = Data(#"{"fit":"stretch","speed":1.5,"matchLockScreen":false}"#.utf8)
        let s = try JSONDecoder().decode(TesseractSettings.self, from: json)
        XCTAssertEqual(s.fit, .fill)
        XCTAssertEqual(s.speed, 1.5)
        XCTAssertFalse(s.matchLockScreen)
    }

    func testCorruptDataGivesDefaults() {
        let defaults = makeDefaults()
        defaults.set(Data("nope".utf8), forKey: "tesseract.settings")
        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.load(), TesseractSettings())
    }

    func testSpeedClamped() {
        let store = makeStore()
        var s = TesseractSettings()
        s.speed = 5
        XCTAssertEqual(s.speed, 2.0)
        store.save(s)
        XCTAssertEqual(store.load().speed, 2.0)
        let decoded = try? JSONDecoder().decode(TesseractSettings.self, from: Data(#"{"speed":0.1}"#.utf8))
        XCTAssertEqual(decoded?.speed, 0.5)
    }

    func testAssignmentResolve() {
        let all = UUID(), per = UUID()
        var a = ScreenAssignment()
        a.allScreensVideoID = all
        a.perScreen["Display#1"] = per
        XCTAssertEqual(a.resolve(screenKey: "Display#1"), all)
        a.usePerScreen = true
        XCTAssertEqual(a.resolve(screenKey: "Display#1"), per)
        XCTAssertEqual(a.resolve(screenKey: "Other#2"), all)
    }

    func testLidDefaults() {
        let l = TesseractSettings().lid
        XCTAssertFalse(l.enabled)
        XCTAssertEqual(l.mode, .wallpaperOnly)
        XCTAssertEqual(l.wallpaperPreset, .duo)
        XCTAssertEqual(l.desktopPreset, .duo)
        XCTAssertEqual(l.thresholdDegrees, 100)
        XCTAssertEqual(l.clearSeconds, 2)
        XCTAssertTrue(l.blur)
        let d = try? JSONDecoder().decode(TesseractSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(d?.lid, LidSettings())
    }

    func testLidClampAndTolerance() {
        let json = #"{"lid":{"thresholdDegrees":300,"clearSeconds":0,"mode":"warp"}}"#
        let d = try? JSONDecoder().decode(TesseractSettings.self, from: Data(json.utf8))
        XCTAssertEqual(d?.lid.thresholdDegrees, 140)
        XCTAssertEqual(d?.lid.clearSeconds, 1)
        XCTAssertEqual(d?.lid.mode, .wallpaperOnly)
        var l = LidSettings()
        l.thresholdDegrees = 10
        XCTAssertEqual(l.thresholdDegrees, 60)
    }
}
