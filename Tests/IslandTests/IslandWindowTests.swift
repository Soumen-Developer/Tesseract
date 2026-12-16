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
