import XCTest
@testable import TesseractCore

final class PolicyTests: XCTestCase {
    private func clear() -> PlaybackConditions {
        PlaybackConditions(userPaused: false, asleepOrLocked: false, anyWindowVisible: true,
                           lowPowerMode: false, onBattery: false)
    }

    func testPlaysWhenAllClear() {
        XCTAssertTrue(PlaybackPolicy.shouldPlay(clear(), rules: PauseRules(), wallpaperEnabled: true))
    }

    func testUserPauseWins() {
        var c = clear(); c.userPaused = true
        XCTAssertFalse(PlaybackPolicy.shouldPlay(c, rules: PauseRules(), wallpaperEnabled: true))
    }

    func testDisabledNeverPlays() {
        XCTAssertFalse(PlaybackPolicy.shouldPlay(clear(), rules: PauseRules(), wallpaperEnabled: false))
    }

    func testCoveredPausesOnlyIfRuleOn() {
        var c = clear(); c.anyWindowVisible = false
        XCTAssertFalse(PlaybackPolicy.shouldPlay(c, rules: PauseRules(), wallpaperEnabled: true))
        var r = PauseRules(); r.whenCovered = false
        XCTAssertTrue(PlaybackPolicy.shouldPlay(c, rules: r, wallpaperEnabled: true))
    }

    func testAsleepRule() {
        var c = clear(); c.asleepOrLocked = true
        XCTAssertFalse(PlaybackPolicy.shouldPlay(c, rules: PauseRules(), wallpaperEnabled: true))
        var r = PauseRules(); r.whenAsleep = false
        XCTAssertTrue(PlaybackPolicy.shouldPlay(c, rules: r, wallpaperEnabled: true))
    }

    func testLowPowerRule() {
        var c = clear(); c.lowPowerMode = true
        XCTAssertFalse(PlaybackPolicy.shouldPlay(c, rules: PauseRules(), wallpaperEnabled: true))
        var r = PauseRules(); r.inLowPower = false
        XCTAssertTrue(PlaybackPolicy.shouldPlay(c, rules: r, wallpaperEnabled: true))
    }

    func testBatteryRuleOffByDefault() {
        var c = clear(); c.onBattery = true
        XCTAssertTrue(PlaybackPolicy.shouldPlay(c, rules: PauseRules(), wallpaperEnabled: true))
        var r = PauseRules(); r.onBattery = true
        XCTAssertFalse(PlaybackPolicy.shouldPlay(c, rules: r, wallpaperEnabled: true))
    }
}
