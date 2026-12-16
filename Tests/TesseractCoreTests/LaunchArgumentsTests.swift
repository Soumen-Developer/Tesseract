import XCTest
@testable import TesseractCore

final class LaunchArgumentsTests: XCTestCase {
    private let app = "/Applications/Tesseract.app/Contents/MacOS/Tesseract"

    /// What the installer, the perf script and a login launch pass is never rejected.
    func testInstallerAndLoginLaunchesPass() {
        XCTAssertEqual(LaunchArguments.unknownFlags([app]), [])
        XCTAssertEqual(LaunchArguments.unknownFlags([app, "--background"]), [])
        XCTAssertEqual(LaunchArguments.unknownFlags([app, "--background", "--lid-perf", "--lid-demo", "shatter",
                                                     "--lid-demo-duration", "10", "--lid-demo-mode", "desktop"]), [])
        XCTAssertEqual(LaunchArguments.unknownFlags([app, "-NSDocumentRevisionsDebugMode", "YES", "-psn_0_12345"]), [],
                       "the system's single-dash arguments pass")
        XCTAssertEqual(LaunchArguments.unknownFlags([app, "--render-lid-frames", "warp", "/tmp/x", "0.2,0.5"]), [])
        XCTAssertFalse(LaunchArguments.isOneShot([app, "--background"]))
        XCTAssertFalse(LaunchArguments.wantsHelp([app, "--background"]))
    }

    func testHelpUnknownAndOneShot() {
        XCTAssertTrue(LaunchArguments.wantsHelp([app, "--help"]))
        XCTAssertTrue(LaunchArguments.wantsHelp([app, "-h"]))
        XCTAssertFalse(LaunchArguments.wantsHelp(["-h"]), "the program's own path doesn't count")
        XCTAssertEqual(LaunchArguments.unknownFlags([app, "--backgruond", "--background", "--x"]), ["--backgruond", "--x"])
        XCTAssertTrue(LaunchArguments.isOneShot([app, "--render-lid-frames", "duo", "/tmp/x"]))
        XCTAssertTrue(LaunchArguments.isOneShot([app, "--restore-wallpaper-and-quit"]))
        XCTAssertTrue(LaunchArguments.isOneShot([app, "--lid-diagnostics"]))
        XCTAssertTrue(LaunchArguments.known.contains("--now-playing-check"))
        XCTAssertTrue(LaunchArguments.isOneShot([app, "--now-playing-check"]))
        XCTAssertEqual(LaunchArguments.unknownFlags([app, "--now-playing-check"]), [])
        XCTAssertTrue(LaunchArguments.isOneShot([app, "--render-screenshots", "/tmp/s"]))
        for flag in LaunchArguments.known where flag != "--help" {
            XCTAssertTrue(LaunchArguments.help.contains(flag), "\(flag) is in --help")
        }
    }
}
