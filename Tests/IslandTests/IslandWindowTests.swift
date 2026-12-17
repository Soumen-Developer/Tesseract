import XCTest
import AppKit
import SwiftUI
import TesseractCore
@testable import Island

/// The panels themselves: drawing, sizing to the shape, hover tracking, clicks. Panels are made but
/// never ordered front.
@MainActor
final class IslandWindowTests: XCTestCase {
    private let ownerMac = IslandScreen(
        id: "1", frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
        visibleFrame: CGRect(x: 0, y: 51, width: 1470, height: 872),
        leftArea: CGRect(x: 0, y: 924, width: 645.5, height: 32),
        rightArea: CGRect(x: 824.5, y: 924, width: 645.5, height: 32),
        safeTop: 32, isBuiltIn: true, isMain: true)
    private let ownerNotch = CGRect(x: 645.5, y: 924, width: 179, height: 32)

    private func external(isMain: Bool) -> IslandScreen {
        let f = CGRect(x: -1920, y: -35, width: 1920, height: 1080)
        return IslandScreen(id: "3", frame: f, visibleFrame: f, leftArea: nil, rightArea: nil,
                            safeTop: 0, isBuiltIn: false, isMain: isMain)
    }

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

    private func playTrack(_ c: IslandController, playing: Bool = true) {
        c.nowPlaying.adoptAllAppsForTesting()
        let payload: [String: Any] = ["title": "T", "playing": playing,
                                      "parentApplicationBundleIdentifier": "com.spotify.client",
                                      "playbackRate": playing ? 1 : 0]
        let obj: [String: Any] = ["type": "data", "diff": false, "payload": payload]
        c.nowPlaying.ingest(line: String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self))
    }

    private func wait(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    // MARK: - Now Playing reaches the model (hypothesis F)

    func testTrackReachesModel() {
        let screens = [ownerMac]
        let c = makeController { screens }
        c.apply(IslandSettings())
        playTrack(c)
        XCTAssertEqual(c.model.presentation, .compact(.nowPlaying))
        playTrack(c, playing: false)
        XCTAssertEqual(c.model.presentation, .compact(.nowPlaying), "paused: the 10 s grace keeps it")
        XCTAssertNotNil(c.model.pausedGraceDeadline)
    }

    // MARK: - Drawing (offscreen, no window server needed)

    /// Alpha at a point given in points from the view's top-left.
    private func alphas(of view: NSView, at points: [CGPoint]) -> [CGFloat] {
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        return points.map { p in
            let x = min(Int(p.x * scale), rep.pixelsWide - 1), y = min(Int(p.y * scale), rep.pixelsHigh - 1)
            return rep.colorAt(x: x, y: y)?.alphaComponent ?? -1
        }
    }

    private func blackness(of view: NSView, at p: CGPoint) -> CGFloat {
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let c = rep.colorAt(x: Int(p.x * scale), y: Int(p.y * scale))?.usingColorSpace(.deviceRGB)
        return c.map { max($0.redComponent, $0.greenComponent, $0.blueComponent) } ?? -1
    }

    func testCompactAndExpandedAreDrawnBlackInsideAndClearOutside() {
        let actions = IslandViewState()
        let wc = IslandWindowController(placement: .notch(screenID: "1", rect: ownerNotch),
                                        actions: actions, orderFront: false)
        for shape in [IslandShapeState.compact, .expanded] {
            wc.show(shape, animated: false)
            let size = wc.host.bounds.size
            XCTAssertEqual(size, wc.layout.size(for: shape))
            let a = alphas(of: wc.host, at: [
                CGPoint(x: size.width / 2, y: size.height / 2),   // centre
                CGPoint(x: 1, y: 1),                               // top-left: square against the screen edge
                CGPoint(x: 0.5, y: size.height - 0.5),             // bottom-left: outside the rounded corner
                CGPoint(x: size.width - 0.5, y: size.height - 0.5),
            ])
            XCTAssertEqual(a[0], 1, "\(shape): opaque inside")
            XCTAssertEqual(a[1], 1, "\(shape): the notch shape is square at the top")
            XCTAssertEqual(a[2], 0, "\(shape): clear outside the lower corner")
            XCTAssertEqual(a[3], 0, "\(shape): clear outside the lower corner")
            XCTAssertEqual(blackness(of: wc.host, at: CGPoint(x: 3, y: size.height / 2)), 0, "\(shape): black")
        }
        wc.close()
    }

    /// Hidden is the notch itself and draws nothing: a black block would show in screenshots,
    /// recordings, screen sharing and mirroring. Hover and clicks don't need pixels (the tracking
    /// area and the panel's rect take them).
    func testHiddenNotchIsFullyTransparent() {
        let actions = IslandViewState()
        let wc = IslandWindowController(placement: .notch(screenID: "1", rect: ownerNotch),
                                        actions: actions, orderFront: false)
        wc.show(.notch, animated: false)
        let size = wc.host.bounds.size
        XCTAssertEqual(size, wc.layout.size(for: .notch))
        var points: [CGPoint] = []
        for fx in stride(from: 0.0, through: 1.0, by: 0.25) {
            for fy in stride(from: 0.0, through: 1.0, by: 0.25) {
                points.append(CGPoint(x: min(size.width - 0.5, size.width * fx), y: min(size.height - 0.5, size.height * fy)))
            }
        }
        let a = alphas(of: wc.host, at: points)
        XCTAssertEqual(a, Array(repeating: 0, count: points.count), "hidden: every pixel clear")
        XCTAssertNotNil(wc.host.hoverArea, "the hover area is there without any drawing")
        wc.close()
    }

    // MARK: - The panel is sized to the shape (fallback C)

    func testPanelFollowsTheShape() {
        let screens = [ownerMac]
        let c = makeController { screens }
        c.apply(IslandSettings())
        assertFrame(c.panelFramesForTesting[0], ownerNotch, "hidden: exactly the notch")
        playTrack(c)
        let compact = CGRect(x: ownerNotch.minX - 40, y: ownerNotch.minY, width: ownerNotch.width + 80,
                             height: ownerNotch.height)
        assertFrame(c.panelFramesForTesting[0], compact, "compact: 40 pt each side, nothing below")
        c.islandClicked()
        XCTAssertEqual(c.model.presentation, .expanded)
        let expanded = CGRect(x: ownerNotch.midX - 180, y: ownerNotch.maxY - 152, width: 360, height: 152)
        assertFrame(c.panelFramesForTesting[0], expanded, "expanded: 360 × (notch + 120), centred on the notch")
    }

    /// A window that isn't on a screen is placed on whole points (1×); on the 2× notch screens the
    /// half-point notch edge is kept. So compare to within half a point.
    private func assertFrame(_ frame: CGRect?, _ expected: CGRect, _ message: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        guard let frame else { return XCTFail("\(message): not shown", file: file, line: line) }
        for (a, b) in [(frame.minX, expected.minX), (frame.minY, expected.minY),
                       (frame.width, expected.width), (frame.height, expected.height)] {
            XCTAssertEqual(a, b, accuracy: 0.5, "\(message): \(frame) vs \(expected)", file: file, line: line)
        }
    }

    func testHiddenPillIsOrderedOut() {
        let screens = [external(isMain: true)]
        let c = makeController { screens }
        c.apply(IslandSettings())
        XCTAssertEqual(c.panelCount, 1)
        XCTAssertEqual(c.panelFramesForTesting, [nil], "a pill with nothing to show isn't on screen")
        playTrack(c)
        let frame = c.panelFramesForTesting[0]
        XCTAssertEqual(frame?.midX, -960)
        XCTAssertEqual(frame?.maxY, 1039)
        XCTAssertEqual(frame?.height, 32)
    }

    // MARK: - Hover through a tracking area (fallback D)

    func testHoverUsesAnAlwaysActiveTrackingArea() {
        var events: [Bool] = []
        let actions = IslandViewState()
        actions.onHover = { events.append($0) }
        let wc = IslandWindowController(placement: .notch(screenID: "1", rect: ownerNotch),
                                        actions: actions, orderFront: false)
        wc.show(.notch, animated: false)
        let area = wc.host.trackingAreas.first { $0.owner === wc.host && $0.options.contains(.activeAlways) }
        XCTAssertNotNil(area)
        XCTAssertTrue(area!.options.contains(.mouseEnteredAndExited))
        XCTAssertTrue(area!.options.contains(.inVisibleRect))
        let enter = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0,
                                           userData: nil)!
        let exit = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0,
                                          userData: nil)!
        wc.host.mouseEntered(with: enter)
        wc.host.mouseExited(with: exit)
        XCTAssertEqual(events, [true, false])
        wc.close()
    }

    // MARK: - Controller rulings (E)

    func testClickOpensAtOnceEvenWithHoverOpening() {
        let screens = [ownerMac]
        let c = makeController { screens }
        c.apply(IslandSettings())   // open on hover is on by default
        c.islandClicked()
        XCTAssertEqual(c.model.presentation, .expanded)
    }

    func testTrackAloneMakesTheIslandExpandable() {
        // With the timer off, only the track makes the island openable; `$info` publishes before the
        // property changes, so reading `nowPlaying.info` there would be one update late.
        let screens = [ownerMac]
        let c = makeController { screens }
        var s = IslandSettings()
        s.timer = false
        c.apply(s)
        playTrack(c)
        c.islandClicked()
        XCTAssertEqual(c.model.presentation, .expanded)
    }

    func testPendingHoverOpenIsDroppedWhenTheShapeChanges() {
        let screens = [ownerMac]
        let c = makeController { screens }
        var s = IslandSettings()
        s.hoverDelay = 0.2
        c.apply(s)
        playTrack(c)
        XCTAssertEqual(c.model.presentation, .compact(.nowPlaying))
        c.hoverChanged(true)
        c.nowPlaying.stop()   // the track goes away: compact -> hidden while the hover delay runs
        XCTAssertEqual(c.model.presentation, .hidden)
        wait(0.4)
        XCTAssertEqual(c.model.presentation, .hidden, "the hover was over a shape that is gone")
    }

    func testShrinkReplacesTheHoverArea() {
        let wc = IslandWindowController(placement: .notch(screenID: "1", rect: ownerNotch),
                                        actions: IslandViewState(), orderFront: false)
        wc.show(.expanded, animated: false)
        let before = wc.host.hoverArea
        wc.show(.compact, animated: true)   // not on screen: resized at once
        XCTAssertNotNil(wc.host.hoverArea)
        XCTAssertFalse(wc.host.hoverArea === before, "a fresh area after shrinking")
        XCTAssertTrue(wc.host.trackingAreas.contains { $0 === wc.host.hoverArea })
        XCTAssertFalse(wc.host.trackingAreas.contains { $0 === before })
        let grown = wc.host.hoverArea
        wc.show(.expanded, animated: false)
        XCTAssertTrue(wc.host.hoverArea === grown, "growing keeps the area (the cursor may be inside)")
        wc.close()
    }

    // MARK: - Spring transitions (ruling R9)

    /// A window controller whose transitions run without ordering the panel front.
    /// The cursor is far from the island unless a test moves it (`mouse`).
    private func animatedWindow(_ placement: IslandPlacement? = nil, reduceMotion: Bool = false,
                                actions: IslandViewState? = nil) -> IslandWindowController {
        let wc = IslandWindowController(placement: placement ?? .notch(screenID: "1", rect: ownerNotch),
                                        actions: actions ?? IslandViewState(), orderFront: false)
        wc.animatesOffscreenForTesting = true
        wc.reduceMotion = { reduceMotion }
        wc.host.mouseLocation = { CGPoint(x: 100, y: 100) }
        addTeardownBlock { @MainActor in wc.close() }
        return wc
    }

    private let enterEvent = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0,
                                                    userData: nil)!
    private let exitEvent = NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0,
                                                   userData: nil)!

    /// A window whose hover reports are recorded; `mouse` moves the cursor (screen coordinates).
    private func hoverWindow() -> (IslandWindowController, () -> [Bool], (CGPoint) -> Void) {
        var events: [Bool] = []
        var mouse = CGPoint(x: 100, y: 100)
        let actions = IslandViewState()
        actions.onHover = { events.append($0) }
        let wc = animatedWindow(actions: actions)
        wc.host.mouseLocation = { mouse }
        return (wc, { events }, { mouse = $0 })
    }

    /// A pop-up arrives while the cursor rests in the menu bar beside the compact island: the panel
    /// briefly covers that spot (the union and the overshoot room), but the cursor isn't over the
    /// pop-up, so the enter is ignored and nothing arms the hover-open.
    func testPopupArrivingBesideTheCursorDoesNotCountAsHover() {
        let (wc, events, move) = hoverWindow()
        wc.show(.compact, animated: false)
        wc.show(.popup, presentation: .popup(.wifiConnected), animated: true)
        let popup = wc.layout.frame(for: .popup)
        let beside = CGPoint(x: popup.maxX + 6, y: popup.maxY - 10)
        XCTAssertTrue(wc.shownFrame!.contains(beside), "inside the panel during the transition")
        move(beside)
        wc.host.mouseEntered(with: enterEvent)
        XCTAssertEqual(events(), [], "beside the pop-up: not a hover")
        wait(IslandMotion.expand.settle + 0.15)
        XCTAssertEqual(events(), [], "still nothing after the settle")
        wc.host.mouseExited(with: exitEvent)
        XCTAssertEqual(events(), [], "no exit for an enter that wasn't reported")
    }

    func testEnterOverTheTargetDuringATransitionCounts() {
        let (wc, events, move) = hoverWindow()
        wc.show(.compact, animated: false)
        wc.show(.popup, presentation: .popup(.wifiConnected), animated: true)
        let popup = wc.layout.frame(for: .popup)
        move(CGPoint(x: popup.midX, y: popup.minY + 4))
        wc.host.mouseEntered(with: enterEvent)
        XCTAssertEqual(events(), [true])
    }

    /// The cursor just left the open island and comes back into its old frame while it collapses:
    /// that space is no longer the island, so it doesn't re-open it.
    func testReEnteringTheOldFrameDuringACollapseIsNotAHover() {
        let (wc, events, move) = hoverWindow()
        wc.show(.expanded, animated: false)
        let expanded = wc.layout.frame(for: .expanded)
        move(CGPoint(x: expanded.midX, y: expanded.minY + 20))
        wc.host.mouseEntered(with: enterEvent)
        move(CGPoint(x: expanded.midX, y: expanded.minY - 20))
        wc.host.mouseExited(with: exitEvent)
        XCTAssertEqual(events(), [true, false])
        wc.show(.compact, animated: true)
        move(CGPoint(x: expanded.midX, y: expanded.minY + 20))   // in the old frame, below compact
        wc.host.mouseEntered(with: enterEvent)
        XCTAssertEqual(events(), [true, false], "ignored mid-collapse")
        wait(IslandMotion.collapse.settle + 0.15)
        XCTAssertEqual(events(), [true, false], "the settle agrees: outside")
    }

    /// An ignored enter in the transition's extra space, then the cursor moves onto the shape without
    /// leaving the panel (no new event): the settle reports it.
    func testEverySettleReconcilesHoverWithTheCursor() {
        let (wc, events, move) = hoverWindow()
        wc.show(.notch, animated: false)
        wc.show(.expanded, animated: true)
        let expanded = wc.layout.frame(for: .expanded)
        move(CGPoint(x: expanded.minX - 4, y: expanded.midY))   // the overshoot room
        wc.host.mouseEntered(with: enterEvent)
        XCTAssertEqual(events(), [])
        move(CGPoint(x: expanded.midX, y: expanded.midY))
        wait(IslandMotion.expand.settle + 0.15)
        XCTAssertEqual(events(), [true], "reported at the settle")
    }

    /// The usual way to hover the notch: the cursor pinned to the screen's top row, where
    /// `NSEvent.mouseLocation.y` is the screen's (and the island's) `maxY`. That is over the island:
    /// for an enter during a transition, and for the settle's and a jump's check.
    func testTheScreensTopEdgeCountsAsOverTheIsland() {
        let (wc, events, move) = hoverWindow()
        wc.show(.compact, animated: false)
        let compact = wc.layout.frame(for: .compact)
        move(CGPoint(x: compact.midX, y: compact.maxY))
        wc.host.mouseEntered(with: enterEvent)
        XCTAssertEqual(events(), [true])
        wc.show(.expanded, animated: false)   // a jump: still over it
        XCTAssertEqual(events(), [true], "no hover-out at the top edge after a jump")
        wc.show(.compact, animated: true)
        wait(IslandMotion.collapse.settle + 0.15)
        XCTAssertEqual(events(), [true], "no hover-out at the top edge after a settle")
    }

    func testAnEnterAtTheTopEdgeDuringATransitionCounts() {
        let (wc, events, move) = hoverWindow()
        wc.show(.notch, animated: false)
        wc.show(.compact, animated: true)
        let compact = wc.layout.frame(for: .compact)
        move(CGPoint(x: compact.midX, y: compact.maxY))
        wc.host.mouseEntered(with: enterEvent)
        XCTAssertEqual(events(), [true])
    }

    func testAJumpReconcilesHoverToo() {
        let (wc, events, move) = hoverWindow()
        wc.show(.expanded, animated: false)
        let expanded = wc.layout.frame(for: .expanded)
        move(CGPoint(x: expanded.midX, y: expanded.minY + 20))
        wc.host.mouseEntered(with: enterEvent)
        wc.show(.compact, animated: false)
        XCTAssertEqual(events(), [true, false], "the panel shrank out from under the cursor")
    }

    func testTransitionHoldsTheUnionThenSettlesOnTheShape() {
        let wc = animatedWindow()
        wc.show(.compact, animated: false)
        wc.show(.expanded, animated: true)
        let plan = IslandTransitionPlan.plan(panel: wc.layout.frame(for: .compact), from: wc.layout.frame(for: .compact),
                                             to: wc.layout.frame(for: .expanded), reduceMotion: false)
        assertFrame(wc.shownFrame, plan.transitionFrame, "during: the union plus the overshoot room, no window animation")
        XCTAssertEqual(wc.content.size, wc.layout.size(for: .expanded), "the shape heads for the target")
        wait(IslandMotion.expand.settle + 0.15)
        assertFrame(wc.shownFrame, wc.layout.frame(for: .expanded), "after the settle: exactly the shape")
    }

    func testTheShapeIsDrawnTopCentredDuringATransitionAndFillsThePanelAfter() {
        let wc = animatedWindow()
        wc.show(.compact, animated: false)
        wc.show(.expanded, animated: true)
        let size = wc.host.bounds.size
        let m = IslandMotion.expand.overshootMargin
        let during = alphas(of: wc.host, at: [CGPoint(x: size.width / 2, y: 2),     // the notch strip
                                              CGPoint(x: 1, y: size.height - 1),    // the overshoot room
                                              CGPoint(x: size.width - 1, y: size.height - 1),
                                              CGPoint(x: m / 2, y: 2)])
        XCTAssertEqual(during, [1, 0, 0, 0], "black from the top centre, clear around it")
        wait(IslandMotion.expand.settle + 0.15)
        let settled = wc.host.bounds.size
        XCTAssertEqual(settled, wc.layout.size(for: .expanded))
        XCTAssertEqual(alphas(of: wc.host, at: [CGPoint(x: 1, y: 1), CGPoint(x: settled.width - 1, y: 1),
                                                CGPoint(x: settled.width / 2, y: settled.height - 1)]),
                       [1, 1, 1], "the shape fills the settled panel")
    }

    func testCollapseKeepsTheLargerPanelUntilTheSettleAndThenReplacesTheHoverArea() {
        let wc = animatedWindow()
        wc.show(.expanded, animated: false)
        let area = wc.host.hoverArea
        wc.show(.compact, animated: true)
        assertFrame(wc.shownFrame, wc.layout.frame(for: .expanded), "the open island's frame while it shrinks")
        XCTAssertTrue(wc.host.hoverArea === area, "the hover area is kept until the settle")
        wait(IslandMotion.collapse.settle + 0.15)
        assertFrame(wc.shownFrame, wc.layout.frame(for: .compact), "settled")
        XCTAssertFalse(wc.host.hoverArea === area, "a fresh area for the smaller panel")
    }

    func testInterruptedTransitionGrowsFromTheCurrentPanel() {
        let wc = animatedWindow()
        wc.show(.notch, animated: false)
        wc.show(.expanded, animated: true)
        let during = wc.shownFrame!
        wait(0.2)
        wc.show(.popup, animated: true)
        XCTAssertTrue(wc.shownFrame!.insetBy(dx: -0.5, dy: -0.5).contains(during), "no jump: the panel never shrinks mid-flight")
        wait(IslandMotion.expand.settle + 0.15)
        assertFrame(wc.shownFrame, wc.layout.frame(for: .popup), "settled on the last target")
    }

    /// The hidden notch turns clear only when a shrink into it has really finished: a shrink that is
    /// re-targeted before its settle (and its old settle time passing) mustn't clear the shape.
    func testHiddenTurnsClearOnlyAfterItsOwnSettle() {
        let wc = animatedWindow()
        wc.show(.expanded, animated: false)
        wc.show(.notch, animated: true)
        XCTAssertFalse(wc.content.clear, "black while it shrinks into the notch")
        wait(0.3)
        wc.show(.compact, animated: true)
        wait(0.4)   // past the first shrink's settle
        XCTAssertFalse(wc.content.clear, "re-targeted: still black")
        wc.show(.notch, animated: true)
        wait(0.3)
        XCTAssertFalse(wc.content.clear)
        wait(IslandMotion.collapse.settle)
        XCTAssertTrue(wc.content.clear, "clear once the last shrink settled")
        assertFrame(wc.shownFrame, ownerNotch, "and exactly the notch")
    }

    func testHiddenPillOrdersOutAfterItsCollapse() {
        let wc = animatedWindow(.pill(screenID: "3", topCenter: CGPoint(x: -960, y: 1039)))
        wc.show(.compact, animated: false)
        wc.show(.none, animated: true)
        XCTAssertNotNil(wc.shownFrame, "still on screen while it shrinks and fades")
        XCTAssertEqual(wc.content.opacity, 0)
        wait(IslandMotion.collapse.settle + 0.15)
        XCTAssertNil(wc.shownFrame, "ordered out once the collapse finished")
        wc.show(.compact, animated: true)
        XCTAssertNotNil(wc.shownFrame, "back, growing from the pill")
        XCTAssertEqual(wc.content.opacity, 1)
    }

    func testReduceMotionSettlesQuicklyWithoutOvershootRoom() {
        let wc = animatedWindow(reduceMotion: true)
        wc.show(.notch, animated: false)
        let area = wc.host.hoverArea
        wc.show(.expanded, animated: true)
        assertFrame(wc.shownFrame, wc.layout.frame(for: .expanded), "the target itself: no room for a bounce")
        wait(IslandMotion.reduced.settle + 0.15)
        assertFrame(wc.shownFrame, wc.layout.frame(for: .expanded), "settled")
        XCTAssertTrue(wc.host.hoverArea === area, "growing keeps the hover area (the cursor at the notch stays inside)")
    }

    func testContentSwapInTheSameShapeKeepsTheFrame() {
        let wc = animatedWindow()
        let battery = IslandPresentation.popup(.fullyCharged)
        wc.show(.popup, presentation: battery, animated: false)
        wc.show(.popup, presentation: .popup(.wifiConnected), animated: true)
        XCTAssertEqual(wc.content.presentation, .popup(.wifiConnected))
        assertFrame(wc.shownFrame, wc.layout.frame(for: .popup), "same shape: the panel doesn't move")
    }

    func testRebuildCancelsPendingHover() {
        var screens = [ownerMac]
        let c = makeController { screens }
        var s = IslandSettings()
        s.hoverDelay = 0.1
        c.apply(s)
        c.hoverChanged(true)
        screens = [external(isMain: true)]
        c.screensChanged()
        wait(0.3)
        XCTAssertEqual(c.model.presentation, .hidden, "the hover belonged to a panel that is gone")
    }

    // MARK: - Full-screen detection

    func testBackgroundOverlayIsNotFullScreen() {
        // Seen on the owner's Mac: a background-only app (com.trycua.driver) keeps a clear layer-0
        // window exactly covering every screen.
        let window: [String: Any] = [
            kCGWindowLayer as String: 0, kCGWindowAlpha as String: 1.0, kCGWindowOwnerPID as String: Int32(7968),
            kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 1470, height: 956).dictionaryRepresentation as NSDictionary,
        ]
        XCTAssertEqual(FullScreenDetector.fullScreenIDs(windows: [window], screens: [ownerMac],
                                                        isRegularApp: { _ in false }), [])
        XCTAssertEqual(FullScreenDetector.fullScreenIDs(windows: [window], screens: [ownerMac],
                                                        isRegularApp: { _ in true }), ["1"])
    }
}
