import XCTest
import CoreGraphics
import TesseractCore
@testable import Island

@MainActor
final class IslandControllerTests: XCTestCase {
    /// The owner's Mac: 1470 × 956 pt with a 179 × 32 pt notch.
    private let ownerMac = IslandScreen(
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

    private let ownerNotch = CGRect(x: 645.5, y: 924, width: 179, height: 32)

    /// No helper (the fallback source, no process) and panels never ordered front.
    private func makeController(_ screens: @escaping () -> [IslandScreen]) -> IslandController {
        let c = IslandController(helperLocation: nil, screens: screens, monitors: .inert)
        c.ordersPanelsFront = false
        addTeardownBlock { @MainActor in
            var off = IslandSettings()
            off.enabled = false
            c.apply(off)
        }
        return c
    }

    func testDisabledHasNoPanels() {
        let screens = [ownerMac]
        let c = makeController { screens }
        var s = IslandSettings()
        s.enabled = false
        c.apply(s)
        XCTAssertEqual(c.panelCount, 0)
        XCTAssertEqual(c.placements, [])
        XCTAssertEqual(c.nowPlaying.source, .off)

        s.enabled = true
        c.apply(s)
        XCTAssertEqual(c.panelCount, 1)
        s.enabled = false
        c.apply(s)
        XCTAssertEqual(c.panelCount, 0, "turning the island off closes its panels")
        XCTAssertEqual(c.nowPlaying.source, .off, "and stops Now Playing")
        XCTAssertEqual(c.model.presentation, .hidden)
    }

    func testOwnerMacGivesOneNotchPanel() {
        let screens = [ownerMac, external(isMain: false)]
        let c = makeController { screens }
        c.apply(IslandSettings())
        XCTAssertEqual(c.placements, [.notch(screenID: "built-in", rect: ownerNotch)])
        XCTAssertEqual(c.panelCount, 1)
    }

    func testRebuildKeepsOnePanelPerPlacement() {
        var screens = [ownerMac, external(isMain: false)]
        let c = makeController { screens }
        c.apply(IslandSettings())
        XCTAssertEqual(c.panelCount, 1)

        screens = [external(isMain: true)]   // clamshell: the built-in screen is gone
        c.screensChanged()
        XCTAssertEqual(c.panelCount, 1)
        XCTAssertEqual(c.placements, [.pill(screenID: "external", topCenter: CGPoint(x: -960, y: 1039))])

        c.screensChanged()   // a second notification with nothing new changes nothing
        XCTAssertEqual(c.panelCount, 1)

        var all = IslandSettings()
        all.screen = .all
        screens = [ownerMac, external(isMain: false)]
        c.apply(all)
        XCTAssertEqual(c.panelCount, 2)
        XCTAssertEqual(c.placements.count, 2)
    }

    func testApplyIsIdempotent() {
        let screens = [ownerMac]
        let c = makeController { screens }
        let s = IslandSettings()
        c.apply(s)
        let first = c.panelIdentities
        c.apply(s)
        c.apply(s)
        XCTAssertEqual(c.panelCount, 1)
        XCTAssertEqual(c.panelIdentities, first, "the same settings keep the same panel")
        XCTAssertEqual(c.placements, [.notch(screenID: "built-in", rect: ownerNotch)])
    }

    func testNowPlayingOffStopsService() {
        let screens = [ownerMac]
        let c = makeController { screens }
        c.apply(IslandSettings())
        XCTAssertNotEqual(c.nowPlaying.source, .off)
        var s = IslandSettings()
        s.nowPlaying = false
        c.apply(s)
        XCTAssertEqual(c.nowPlaying.source, .off)
        XCTAssertEqual(c.panelCount, 1, "the island itself stays")
    }

    private func wait(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func testHoverOpensAfterDelayAndClosesAfterLeaving() {
        let screens = [ownerMac]
        let c = makeController { screens }
        var s = IslandSettings()
        s.hoverDelay = 0.1   // the timer setting is on, so the island can open with nothing playing
        c.apply(s)
        c.hoverChanged(true)
        XCTAssertEqual(c.model.presentation, .hidden, "opening waits for the hover delay")
        wait(0.25)
        XCTAssertEqual(c.model.presentation, .expanded)
        c.hoverChanged(false)
        c.hoverChanged(true)   // back in before 0.3 s: stays open
        wait(0.45)
        XCTAssertEqual(c.model.presentation, .expanded)
        c.hoverChanged(false)
        wait(0.45)
        XCTAssertEqual(c.model.presentation, .hidden)
    }

    func testSeekDragHoldsOffTheHoverOutCollapse() {
        let screens = [ownerMac]
        let c = makeController { screens }
        var s = IslandSettings()
        s.hoverDelay = 0.1
        c.apply(s)
        c.islandClicked()
        XCTAssertEqual(c.model.presentation, .expanded)
        c.viewState.onSeekDrag(true)
        c.hoverChanged(false)   // the knob was dragged past the island's edge
        wait(0.45)
        XCTAssertEqual(c.model.presentation, .expanded, "no collapse while the seek drag is on")
        c.viewState.onSeekDrag(false)   // released outside: now it closes after the usual delay
        XCTAssertEqual(c.model.presentation, .expanded)
        wait(0.45)
        XCTAssertEqual(c.model.presentation, .hidden)
    }

    func testSeekDragEndingInsideKeepsTheIslandOpen() {
        let screens = [ownerMac]
        let c = makeController { screens }
        c.apply(IslandSettings())
        c.islandClicked()
        c.viewState.onSeekDrag(true)
        c.hoverChanged(false)
        c.hoverChanged(true)   // back inside before the release
        c.viewState.onSeekDrag(false)
        wait(0.45)
        XCTAssertEqual(c.model.presentation, .expanded)
    }

    func testStopForQuitStopsNowPlaying() {
        let screens = [ownerMac]
        let c = makeController { screens }
        c.apply(IslandSettings())
        XCTAssertEqual(c.nowPlaying.source, .spotifyAndMusic, "no helper here: the fallback runs")
        c.stopForQuit()
        XCTAssertEqual(c.nowPlaying.source, .off)
        XCTAssertNil(c.nowPlaying.helperPID)
    }

    func testClickTogglesWhenHoverOpeningIsOff() {
        let screens = [ownerMac]
        let c = makeController { screens }
        var s = IslandSettings()
        s.openOnHover = false
        s.hoverDelay = 0.1
        c.apply(s)
        c.hoverChanged(true)
        wait(0.25)
        XCTAssertEqual(c.model.presentation, .hidden, "hovering alone doesn't open it")
        c.islandClicked()
        XCTAssertEqual(c.model.presentation, .expanded)
        c.islandClicked()
        XCTAssertEqual(c.model.presentation, .hidden)
    }

    func testNothingToOpenWithTimerAndTrackOff() {
        let screens = [ownerMac]
        let c = makeController { screens }
        var s = IslandSettings()
        s.timer = false
        s.openOnHover = false
        c.apply(s)
        c.islandClicked()
        XCTAssertEqual(c.model.presentation, .hidden, "nothing playing and no timer: the island doesn't open")
    }

    // MARK: - Layout and full screen (pure)

    func testNotchLayoutAnchorsAtNotchTopCentre() {
        let layout = IslandLayout(placement: .notch(screenID: "built-in", rect: ownerNotch))
        XCTAssertEqual(layout.frame(for: .notch), ownerNotch, "hidden is exactly the notch")
        XCTAssertLessThanOrEqual(layout.size(for: .compact).width, ownerNotch.width + 80)
        let expanded = layout.size(for: .expanded)
        for state in [IslandShapeState.notch, .compact, .popup, .expanded] {
            let frame = layout.frame(for: state)
            XCTAssertEqual(frame.midX, ownerNotch.midX, "\(state) is centred on the notch")
            XCTAssertEqual(frame.maxY, ownerNotch.maxY, "\(state) hangs from the top edge")
            XCTAssertLessThanOrEqual(frame.width, expanded.width)
            XCTAssertLessThanOrEqual(frame.height, expanded.height)
        }
    }

    func testPillLayoutHangsBelowAnchor() {
        let anchor = CGPoint(x: -960, y: 1039)
        let layout = IslandLayout(placement: .pill(screenID: "external", topCenter: anchor))
        for state in [IslandShapeState.compact, .popup, .expanded] {
            XCTAssertEqual(layout.frame(for: state).midX, anchor.x)
            XCTAssertEqual(layout.frame(for: state).maxY, anchor.y)
        }
        XCTAssertTrue(layout.isPill)
    }

    func testDrawnStateHidesCompactInFullScreen() {
        XCTAssertEqual(IslandShapeState.drawn(.hidden, isPill: false, fullScreen: false), .notch)
        XCTAssertEqual(IslandShapeState.drawn(.hidden, isPill: true, fullScreen: false), .none)
        XCTAssertEqual(IslandShapeState.drawn(.compact(.nowPlaying), isPill: false, fullScreen: true), .none)
        XCTAssertEqual(IslandShapeState.drawn(.compact(.timer), isPill: true, fullScreen: false), .compact)
        XCTAssertEqual(IslandShapeState.drawn(.popup(.wifiConnected), isPill: false, fullScreen: true), .popup,
                       "pop-ups still show over a full-screen app")
        XCTAssertEqual(IslandShapeState.drawn(.expanded, isPill: true, fullScreen: false), .expanded)
    }

    func testFullScreenWindowMatchesScreenFrame() {
        // CG coordinates: origin at the primary screen's top-left, y down.
        let screens = [ownerMac, external(isMain: false)]
        func window(_ r: CGRect, layer: Int = 0) -> [String: Any] {
            [kCGWindowLayer as String: layer, kCGWindowAlpha as String: 1.0, kCGWindowOwnerPID as String: Int32(100),
             kCGWindowBounds as String: r.dictionaryRepresentation as NSDictionary]
        }
        let regular: (pid_t) -> Bool = { $0 == 100 }
        let externalCG = CGRect(x: -1920, y: 956 - 1045, width: 1920, height: 1080)
        let full = FullScreenDetector.fullScreenIDs(
            windows: [window(CGRect(x: 0, y: 0, width: 1470, height: 956)),
                      window(externalCG, layer: 25)],
            screens: screens, isRegularApp: regular)
        XCTAssertEqual(full, ["built-in"], "only layer-0 windows count")
        let ext = FullScreenDetector.fullScreenIDs(windows: [window(externalCG)], screens: screens, isRegularApp: regular)
        XCTAssertEqual(ext, ["external"])
    }

    func testFullScreenAppBelowTheNotchIsMatched() {
        let screens = [ownerMac, external(isMain: false)]
        func window(_ r: CGRect, pid: Int32 = 100) -> [String: Any] {
            [kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1.0, kCGWindowOwnerPID as String: pid,
             kCGWindowBounds as String: r.dictionaryRepresentation as NSDictionary]
        }
        let regular: (pid_t) -> Bool = { $0 == 100 }
        func ids(_ r: CGRect, pid: Int32 = 100) -> Set<String> {
            FullScreenDetector.fullScreenIDs(windows: [window(r, pid: pid)], screens: screens, isRegularApp: regular)
        }
        // On a notched screen macOS places a full-screen app below the notch: the screen minus safeTop.
        XCTAssertEqual(ids(CGRect(x: 0, y: 32, width: 1470, height: 924)), ["built-in"])
        XCTAssertEqual(ids(CGRect(x: 0, y: 32, width: 1470, height: 924), pid: 200), [],
                       "only a regular (Dock) app other than Tesseract counts")
        // A window zoomed to fill the space under the menu bar (33 pt here, a point taller than the
        // notch) isn't full screen: the menu bar is still there.
        XCTAssertEqual(ids(CGRect(x: 0, y: 33, width: 1470, height: 923)), [])
        XCTAssertEqual(ids(CGRect(x: 0, y: 33, width: 1470, height: 872)), [])
        // No notch, no below-the-notch rule: a window under a 32 pt strip of the external screen isn't matched.
        XCTAssertEqual(ids(CGRect(x: -1920, y: 956 - 1045 + 32, width: 1920, height: 1048)), [])
    }

    /// The Window Server's menu bar on a screen, as `CGWindowListCopyWindowInfo` lists it.
    private func menuBar(_ r: CGRect) -> [String: Any] {
        [kCGWindowLayer as String: 24, kCGWindowAlpha as String: 1.0, kCGWindowOwnerPID as String: Int32(300),
         kCGWindowOwnerName as String: "Window Server",
         kCGWindowBounds as String: r.dictionaryRepresentation as NSDictionary]
    }

    /// A window filling the space under the notch matches only while that screen shows no menu bar:
    /// the menu bar is a point taller than the notch, within the match's tolerance. (With the menu
    /// bar set to hide "Always" its window is never listed, so a zoomed window there still matches:
    /// a known limit.)
    func testBelowTheNotchNeedsTheMenuBarGone() {
        let screens = [ownerMac, external(isMain: false)]
        let regular: (pid_t) -> Bool = { $0 == 100 }
        let zoomed: [String: Any] = [
            kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1.0, kCGWindowOwnerPID as String: Int32(100),
            kCGWindowBounds as String: CGRect(x: 0, y: 32, width: 1470, height: 924).dictionaryRepresentation as NSDictionary]
        let builtInBar = menuBar(CGRect(x: 0, y: 0, width: 1470, height: 33))
        let externalBar = menuBar(CGRect(x: -1920, y: 956 - 1045, width: 1920, height: 25))
        XCTAssertEqual(FullScreenDetector.fullScreenIDs(windows: [builtInBar, zoomed], screens: screens,
                                                        isRegularApp: regular), [],
                       "the menu bar is showing: a zoomed window, not a full-screen app")
        XCTAssertEqual(FullScreenDetector.fullScreenIDs(windows: [zoomed], screens: screens, isRegularApp: regular),
                       ["built-in"], "no menu bar: full screen")
        XCTAssertEqual(FullScreenDetector.fullScreenIDs(windows: [externalBar, zoomed], screens: screens,
                                                        isRegularApp: regular),
                       ["built-in"], "another screen's menu bar doesn't count")
        let full: [String: Any] = [
            kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1.0, kCGWindowOwnerPID as String: Int32(100),
            kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 1470, height: 956).dictionaryRepresentation as NSDictionary]
        XCTAssertEqual(FullScreenDetector.fullScreenIDs(windows: [builtInBar, full], screens: screens,
                                                        isRegularApp: regular),
                       ["built-in"], "the full-frame rule is unchanged")
    }

    /// Only a visible, menu-bar-sized Window Server window at the top counts as the menu bar.
    func testOnlyAVisibleMenuBarSizedWindowCountsAsTheMenuBar() {
        let screens = [ownerMac]
        let regular: (pid_t) -> Bool = { $0 == 100 }
        let zoomed: [String: Any] = [
            kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1.0, kCGWindowOwnerPID as String: Int32(100),
            kCGWindowBounds as String: CGRect(x: 0, y: 32, width: 1470, height: 924).dictionaryRepresentation as NSDictionary]
        var clearBar = menuBar(CGRect(x: 0, y: 0, width: 1470, height: 33))
        clearBar[kCGWindowAlpha as String] = 0.0
        let tall = menuBar(CGRect(x: 0, y: 0, width: 1470, height: 956))
        let thin = menuBar(CGRect(x: 0, y: 0, width: 1470, height: 4))
        for (bar, why) in [(clearBar, "a clear window"), (tall, "a screen-sized window"), (thin, "a 4 pt strip")] {
            XCTAssertEqual(FullScreenDetector.fullScreenIDs(windows: [bar, zoomed], screens: screens, isRegularApp: regular),
                           ["built-in"], "\(why) isn't the menu bar")
        }
        XCTAssertEqual(FullScreenDetector.fullScreenIDs(windows: [menuBar(CGRect(x: 0, y: 0, width: 1470, height: 24)), zoomed],
                                                        screens: screens, isRegularApp: regular),
                       [], "a 24 pt menu bar (no notch height) still counts")
    }
}
