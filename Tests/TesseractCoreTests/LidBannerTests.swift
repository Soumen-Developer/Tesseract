import XCTest
@testable import TesseractCore

final class LidBannerTests: XCTestCase {
    func testWallpaperOnlyNeverWarns() {
        for allowed in [false, true] {
            for failure in [nil, LidCaptureFailure.permission, .error] {
                XCTAssertEqual(LidBanner.make(requested: .wallpaperOnly, screenCaptureAllowed: allowed, failure: failure), .none)
            }
        }
    }

    func testWholeDesktopWithoutPermissionAsksForIt() {
        XCTAssertEqual(LidBanner.make(requested: .fullDesktop, screenCaptureAllowed: false, failure: nil), .needsScreenRecording)
        XCTAssertEqual(LidBanner.make(requested: .fullDesktop, screenCaptureAllowed: false, failure: .error), .needsScreenRecording)
    }

    func testWholeDesktopAllowedIsQuiet() {
        XCTAssertEqual(LidBanner.make(requested: .fullDesktop, screenCaptureAllowed: true, failure: nil), .none)
    }

    func testAllowedButCaptureDeniedStillAsks() {
        // macOS says allowed, but the capture was denied (the grant takes effect after a relaunch).
        XCTAssertEqual(LidBanner.make(requested: .fullDesktop, screenCaptureAllowed: true, failure: .permission),
                       .needsScreenRecording)
    }

    func testAllowedCaptureErrorShowsFailure() {
        XCTAssertEqual(LidBanner.make(requested: .fullDesktop, screenCaptureAllowed: true, failure: .error), .captureFailed)
    }

    func testFailureDroppedWhenLeavingWholeDesktop() {
        XCTAssertFalse(LidBanner.keepsFailure(requested: .wallpaperOnly, wasAllowed: false, isAllowed: false))
        XCTAssertFalse(LidBanner.keepsFailure(requested: .wallpaperOnly, wasAllowed: true, isAllowed: true))
    }

    func testFailureDroppedWhenPermissionArrives() {
        XCTAssertFalse(LidBanner.keepsFailure(requested: .fullDesktop, wasAllowed: false, isAllowed: true))
    }

    func testFailureKeptOtherwise() {
        XCTAssertTrue(LidBanner.keepsFailure(requested: .fullDesktop, wasAllowed: true, isAllowed: true))
        XCTAssertTrue(LidBanner.keepsFailure(requested: .fullDesktop, wasAllowed: false, isAllowed: false))
        XCTAssertTrue(LidBanner.keepsFailure(requested: .fullDesktop, wasAllowed: true, isAllowed: false))
    }
}
