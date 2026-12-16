import XCTest
import CoreGraphics
@testable import TesseractCore

final class IslandGeometryTests: XCTestCase {
    private let builtIn = IslandScreen(
        id: "built-in",
        frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
        visibleFrame: CGRect(x: 0, y: 51, width: 1470, height: 872),
        leftArea: CGRect(x: 0, y: 924, width: 645.5, height: 32),
        rightArea: CGRect(x: 824.5, y: 924, width: 645.5, height: 32),
        safeTop: 32, isBuiltIn: true, isMain: true)

    private func external(isMain: Bool) -> IslandScreen {
        let f = CGRect(x: -1920, y: -35, width: 1920, height: 1080)
        return IslandScreen(id: "external", frame: f, visibleFrame: f, leftArea: nil, rightArea: nil,
                            safeTop: 0, isBuiltIn: false, isMain: isMain)
    }

    func testNotchRectOwnerMac() {
        XCTAssertEqual(IslandGeometry.notchRect(builtIn), CGRect(x: 645.5, y: 924, width: 179, height: 32))
    }

    func testNoNotchIsNil() {
        XCTAssertNil(IslandGeometry.notchRect(external(isMain: false)))
    }

    func testAutomaticPrefersBuiltInNotch() {
        let p = IslandGeometry.placements([builtIn, external(isMain: false)], choice: .automatic)
        XCTAssertEqual(p, [.notch(screenID: "built-in", rect: CGRect(x: 645.5, y: 924, width: 179, height: 32))])
    }

    func testClamshellMovesToMainExternalAsPill() {
        let p = IslandGeometry.placements([external(isMain: true)], choice: .automatic)
        XCTAssertEqual(p, [.pill(screenID: "external", topCenter: CGPoint(x: -960, y: 1039))])
    }

    func testPillBelowMenuBar() {
        let s = IslandScreen(id: "bar", frame: CGRect(x: 0, y: 0, width: 1000, height: 1080),
                             visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 1055),
                             leftArea: nil, rightArea: nil, safeTop: 0, isBuiltIn: false, isMain: true)
        XCTAssertEqual(IslandGeometry.placements([s], choice: .main),
                       [.pill(screenID: "bar", topCenter: CGPoint(x: 500, y: 1049))])
    }

    func testAllGivesOnePerScreen() {
        let p = IslandGeometry.placements([builtIn, external(isMain: false)], choice: .all)
        XCTAssertEqual(p.count, 2)
        guard case .notch = p[0], case .pill = p[1] else { return XCTFail("expected notch then pill") }
    }

    func testMainWithoutNotchIsPill() {
        let p = IslandGeometry.placements([builtIn, external(isMain: true)].map { s in
            s.id == "built-in"
                ? IslandScreen(id: s.id, frame: s.frame, visibleFrame: s.visibleFrame, leftArea: s.leftArea,
                               rightArea: s.rightArea, safeTop: s.safeTop, isBuiltIn: true, isMain: false)
                : s
        }, choice: .main)
        XCTAssertEqual(p, [.pill(screenID: "external", topCenter: CGPoint(x: -960, y: 1039))])
    }
}
