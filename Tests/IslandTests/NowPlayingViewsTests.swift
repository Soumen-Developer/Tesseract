import XCTest
import Combine
import AppKit
import SwiftUI
import TesseractCore
@testable import Island

/// The Now Playing views: which controls show, time labels, what the controller hands the views,
/// and offscreen drawing (panels are never ordered front).
@MainActor
final class NowPlayingViewsTests: XCTestCase {
    private let ownerMac = IslandScreen(
        id: "1", frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
        visibleFrame: CGRect(x: 0, y: 51, width: 1470, height: 872),
        leftArea: CGRect(x: 0, y: 924, width: 645.5, height: 32),
        rightArea: CGRect(x: 824.5, y: 924, width: 645.5, height: 32),
        safeTop: 32, isBuiltIn: true, isMain: true)
    private let ownerNotch = CGRect(x: 645.5, y: 924, width: 179, height: 32)

    // MARK: - Controls (pure)

    func testControlsFollowCommandsAndHidden() {
        var info = NowPlayingInfo(title: "T", isPlaying: true, commands: [.previous, .next, .pause, .play, .toggle])
        XCTAssertEqual(NowPlayingControls.playPause(for: info, hidden: []), .pause)
        XCTAssertEqual(NowPlayingControls.playPause(for: info, hidden: [.pause]), .toggle, "falls back to toggle")
        XCTAssertNil(NowPlayingControls.playPause(for: info, hidden: [.pause, .toggle]))
        info.isPlaying = false
        XCTAssertEqual(NowPlayingControls.playPause(for: info, hidden: []), .play)
        XCTAssertTrue(NowPlayingControls.shows(.next, for: info, hidden: []))
        XCTAssertFalse(NowPlayingControls.shows(.next, for: info, hidden: [.next]), "failed for this player")
        info.commands = [.toggle]
        XCTAssertFalse(NowPlayingControls.shows(.previous, for: info, hidden: []), "not offered by the player")
        XCTAssertEqual(NowPlayingControls.playPause(for: info, hidden: []), .toggle)
    }

    func testSeekDraggableOnlyWhenSupportedAndLengthKnown() {
        var info = NowPlayingInfo(title: "T", duration: 200, canSeek: true)
        XCTAssertTrue(NowPlayingControls.canDrag(info, seekHidden: false))
        XCTAssertFalse(NowPlayingControls.canDrag(info, seekHidden: true))
        info.duration = nil   // a live stream
        XCTAssertFalse(NowPlayingControls.canDrag(info, seekHidden: false))
        info.duration = 200; info.canSeek = false
        XCTAssertFalse(NowPlayingControls.canDrag(info, seekHidden: false))
    }

    func testTimeLabels() {
        XCTAssertEqual(NowPlayingControls.time(0), "0:00")
        XCTAssertEqual(NowPlayingControls.time(7.9), "0:07")
        XCTAssertEqual(NowPlayingControls.time(187), "3:07")
        XCTAssertEqual(NowPlayingControls.time(3723), "1:02:03")
        XCTAssertEqual(NowPlayingControls.time(-4), "0:00")
        XCTAssertEqual(NowPlayingControls.time(.nan), "0:00")
    }

    // MARK: - The controller hands the views what they need

    private func png(_ color: NSColor) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 300, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: 300, height: 300).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    private func makeController() -> IslandController {
        let screens = [ownerMac]
        let c = IslandController(helperLocation: nil, screens: { screens }, monitors: .inert)
        c.ordersPanelsFront = false
        addTeardownBlock { @MainActor in
            var off = IslandSettings()
            off.enabled = false
            c.apply(off)
        }
        return c
    }

    private func feed(_ c: IslandController, _ payload: [String: Any]) {
        c.nowPlaying.adoptAllAppsForTesting()
        let obj: [String: Any] = ["type": "data", "diff": false, "payload": payload]
        c.nowPlaying.ingest(line: String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self))
    }

    func testControllerPassesTrackAndScaledArtwork() {
        let c = makeController()
        c.apply(IslandSettings())
        feed(c, ["title": "Song", "artist": "Band", "playing": true, "playbackRate": 1,
                 "parentApplicationBundleIdentifier": "com.spotify.client",
                 "artworkData": png(.systemTeal).base64EncodedString()])
        XCTAssertEqual(c.viewState.player.track?.title, "Song")
        XCTAssertNil(c.viewState.player.track?.artworkData, "raw bytes stay out of the view state")
        let art = c.viewState.player.artwork
        XCTAssertNotNil(art)
        XCTAssertEqual(art?.size, NSSize(width: 64, height: 64))

        feed(c, ["title": "Song", "artist": "Band", "playing": false, "playbackRate": 0,
                 "parentApplicationBundleIdentifier": "com.spotify.client",
                 "artworkData": png(.systemTeal).base64EncodedString()])
        XCTAssertTrue(c.viewState.player.artwork === art, "same track, same art: not decoded again")
        XCTAssertEqual(c.viewState.player.track?.isPlaying, false)

        c.nowPlaying.stop()
        XCTAssertNil(c.viewState.player.track)
        XCTAssertNil(c.viewState.player.artwork)
    }

    func testTurningNowPlayingOffClearsTheViews() {
        let c = makeController()
        c.apply(IslandSettings())
        feed(c, ["title": "Song", "playing": true, "playbackRate": 1])
        XCTAssertNotNil(c.viewState.player.track)
        var s = IslandSettings()
        s.nowPlaying = false
        c.apply(s)
        XCTAssertNil(c.viewState.player.track)
    }

    func testElapsedOnlyUpdateDoesNotRepublishCompact() {
        let c = makeController()
        c.apply(IslandSettings())
        var compactPublishes = 0
        let sub = c.viewState.$compactTrack.dropFirst().sink { _ in compactPublishes += 1 }
        defer { sub.cancel() }
        let base: [String: Any] = ["title": "Song", "playing": true, "playbackRate": 1, "duration": 200,
                                   "parentApplicationBundleIdentifier": "com.spotify.client"]
        func with(_ extra: [String: Any]) -> [String: Any] { base.merging(extra) { $1 } }
        feed(c, with(["elapsedTime": 10, "timestamp": "2026-12-16T10:00:00Z"]))
        XCTAssertEqual(compactPublishes, 1)
        XCTAssertEqual(c.viewState.compactTrack, CompactTrack(title: "Song", isPlaying: true, artwork: nil))
        var playerPublishes = 0
        let psub = c.viewState.player.$track.dropFirst().sink { _ in playerPublishes += 1 }
        defer { psub.cancel() }
        feed(c, with(["elapsedTime": 70, "timestamp": "2026-12-16T10:01:00Z"]))   // a seek: elapsed only
        XCTAssertEqual(playerPublishes, 1, "the open island gets the new position")
        XCTAssertEqual(compactPublishes, 1, "compact shows no time, so it isn't told")
        feed(c, with(["elapsedTime": 70, "timestamp": "2026-12-16T10:01:00Z", "playing": false, "playbackRate": 0]))
        XCTAssertEqual(compactPublishes, 2, "play state is shown in compact")
        XCTAssertEqual(c.viewState.compactTrack?.isPlaying, false)
        c.nowPlaying.stop()
        XCTAssertNil(c.viewState.compactTrack)
    }

    func testOpenPlayerWithoutBundleIDDoesNothing() {
        let c = makeController()
        c.apply(IslandSettings())
        feed(c, ["title": "Song", "playing": true, "playbackRate": 1])
        XCTAssertNil(c.viewState.player.track?.bundleID)
        c.openPlayer()   // must not crash or activate anything
    }

    // MARK: - Drawing (offscreen)

    private func color(of view: NSView, at p: CGPoint) -> NSColor? {
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        return rep.colorAt(x: Int(p.x * scale), y: Int(p.y * scale))?.usingColorSpace(.deviceRGB)
    }

    private func brightness(_ c: NSColor?) -> CGFloat {
        c.map { max($0.redComponent, $0.greenComponent, $0.blueComponent) } ?? -1
    }

    private func region(of view: NSView, _ rect: CGRect) -> CGFloat {
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        var best: CGFloat = 0
        for y in stride(from: rect.minY, to: rect.maxY, by: 1) {
            for x in stride(from: rect.minX, to: rect.maxX, by: 1) {
                if let c = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.deviceRGB) {
                    best = max(best, c.redComponent, c.greenComponent, c.blueComponent)
                }
            }
        }
        return best
    }

    func testCompactDrawsArtLeftAndKeepsTheNotchBlack() {
        let state = IslandViewState()
        state.presentation = .compact(.nowPlaying)
        state.compactTrack = CompactTrack(title: "Song", isPlaying: true,
                                          artwork: ArtworkCache().image(for: png(.white), trackKey: "k"))
        let wc = IslandWindowController(placement: .notch(screenID: "1", rect: ownerNotch),
                                        actions: state, orderFront: false)
        wc.show(.compact, presentation: state.presentation, animated: false)
        let h = wc.host.bounds.height, w = wc.host.bounds.width
        XCTAssertGreaterThan(brightness(color(of: wc.host, at: CGPoint(x: 20, y: h / 2))), 0.9, "art in the left slot")
        XCTAssertEqual(brightness(color(of: wc.host, at: CGPoint(x: 3, y: h / 2))), 0, "black around the art")
        XCTAssertEqual(region(of: wc.host, CGRect(x: 45, y: 2, width: w - 90, height: h - 4)), 0,
                       "nothing drawn under the notch")
        XCTAssertGreaterThan(region(of: wc.host, CGRect(x: w - 32, y: 8, width: 24, height: h - 16)), 0.5,
                             "the glyph in the right slot")
        wc.close()
    }

    func testExpandedDrawsBelowTheNotchOnly() {
        let state = IslandViewState()
        state.presentation = .expanded
        state.player.track = NowPlayingInfo(title: "Song", artist: "Band", duration: 200, elapsed: 50, isPlaying: false,
                                     bundleID: "com.spotify.client", commands: [.play, .next, .previous],
                                     canSeek: true)
        let wc = IslandWindowController(placement: .notch(screenID: "1", rect: ownerNotch),
                                        actions: state, orderFront: false)
        wc.show(.expanded, animated: false)
        let size = wc.host.bounds.size
        XCTAssertEqual(size, CGSize(width: 360, height: 152))
        XCTAssertEqual(region(of: wc.host, CGRect(x: 0, y: 0, width: size.width, height: 30)), 0,
                       "the notch strip stays empty")
        XCTAssertGreaterThan(region(of: wc.host, CGRect(x: 20, y: 40, width: 320, height: 100)), 0.5,
                             "the player is drawn below the notch")
        wc.close()
    }

    func testExpandedWithoutTrackSaysNothingPlaying() {
        let state = IslandViewState()
        state.presentation = .expanded
        let wc = IslandWindowController(placement: .notch(screenID: "1", rect: ownerNotch),
                                        actions: state, orderFront: false)
        wc.show(.expanded, animated: false)
        let size = wc.host.bounds.size
        XCTAssertGreaterThan(region(of: wc.host, CGRect(x: 100, y: 60, width: 160, height: 70)), 0.3)
        XCTAssertEqual(region(of: wc.host, CGRect(x: 0, y: 0, width: size.width, height: 30)), 0)
        wc.close()
    }
}
