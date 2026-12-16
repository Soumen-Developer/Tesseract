import XCTest
import TesseractCore
@testable import Island

@MainActor
final class NowPlayingServiceTests: XCTestCase {
    private func line(bundle: String, title: String = "T", playing: Bool = true) -> String {
        let payload: [String: Any] = [
            "title": title, "playing": playing, "parentApplicationBundleIdentifier": bundle,
            "playbackRate": playing ? 1 : 0,
        ]
        let obj: [String: Any] = ["type": "data", "diff": false, "payload": payload]
        return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }

    private func fallbackService(
        verify: TimeInterval = 0.05,
        script: @escaping (String) async -> Bool = { _ in true }
    ) -> NowPlayingService {
        NowPlayingService(helperLocation: nil, timings: .init(verifyWindow: verify), runScript: script)
    }

    private func allAppsService() -> NowPlayingService {
        let s = fallbackService()
        s.adoptAllAppsForTesting()
        return s
    }

    private func brokenHelperService(restartDelays: [TimeInterval] = [0.01, 0.01, 0.01]) -> NowPlayingService {
        let missing = URL(fileURLWithPath: "/nonexistent/tesseract-test/mediaremote-adapter.pl")
        let location = HelperLocation(script: missing, framework: missing, testClient: missing)
        return NowPlayingService(
            helperLocation: location,
            timings: .init(verifyWindow: 0.01, restartDelays: restartDelays, selfTestRetryDelay: 0.01),
            runScript: { _ in true })
    }

    private func waitUntil(_ timeout: TimeInterval = 10, _ condition: @MainActor () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testCommandIsHiddenAfterTwoFailuresInARow() {
        let s = allAppsService()
        s.ingest(line: line(bundle: "com.spotify.client"))
        s.commandFinished(.next, succeeded: true, player: "com.spotify.client")
        XCTAssertTrue(s.hiddenCommands.isEmpty)
        s.commandFinished(.next, succeeded: false, player: "com.spotify.client")
        XCTAssertTrue(s.hiddenCommands.isEmpty, "one failure isn't enough: a press can be missed")
        s.commandFinished(.next, succeeded: false, player: "com.spotify.client")
        XCTAssertEqual(s.hiddenCommands, [.next])
    }

    func testSuccessBreaksTheFailureRun() {
        let s = allAppsService()
        s.ingest(line: line(bundle: "com.spotify.client"))
        s.commandFinished(.toggle, succeeded: false, player: "com.spotify.client")
        s.commandFinished(.toggle, succeeded: true, player: "com.spotify.client")
        s.commandFinished(.toggle, succeeded: false, player: "com.spotify.client")
        XCTAssertTrue(s.hiddenCommands.isEmpty, "failures must be in a row")
        s.commandFinished(.next, succeeded: false, player: "com.spotify.client")
        XCTAssertTrue(s.hiddenCommands.isEmpty, "each command counts its own failures")
    }

    func testFailureRunStartsAgainForAnotherPlayer() {
        let s = allAppsService()
        s.ingest(line: line(bundle: "com.spotify.client"))
        s.commandFinished(.next, succeeded: false, player: "com.spotify.client")
        s.ingest(line: line(bundle: "com.apple.Music"))
        s.commandFinished(.next, succeeded: false, player: "com.apple.Music")
        XCTAssertTrue(s.hiddenCommands.isEmpty, "Spotify's failure doesn't count against Music")
    }

    func testReplacedPressIsNotChecked() {
        let s = allAppsService()
        s.ingest(line: line(bundle: "com.spotify.client", playing: true))
        let before = s.info!
        let first = s.pressBegan()
        let second = s.pressBegan()
        // Both presses saw no change; only the later one is judged.
        s.verifyReaction(.toggle, press: first, before: before, player: "com.spotify.client")
        s.verifyReaction(.toggle, press: first, before: before, player: "com.spotify.client")
        XCTAssertTrue(s.hiddenCommands.isEmpty, "a press that a later one replaced is never judged")
        s.verifyReaction(.toggle, press: second, before: before, player: "com.spotify.client")
        s.verifyReaction(.toggle, press: second, before: before, player: "com.spotify.client")
        XCTAssertEqual(s.hiddenCommands, [.toggle])
    }

    func testHiddenCommandsResetOnPlayerChange() {
        let s = allAppsService()
        s.ingest(line: line(bundle: "com.spotify.client"))
        s.commandFinished(.next, succeeded: false, player: "com.spotify.client")
        s.commandFinished(.next, succeeded: false, player: "com.spotify.client")
        s.ingest(line: line(bundle: "com.spotify.client", title: "Other"))
        XCTAssertEqual(s.hiddenCommands, [.next], "same player keeps the command hidden")
        s.ingest(line: line(bundle: "com.apple.Safari"))
        XCTAssertTrue(s.hiddenCommands.isEmpty)
        XCTAssertFalse(s.seekHidden)
    }

    func testSeekFailureHidesSeek() {
        let s = allAppsService()
        s.ingest(line: line(bundle: "com.spotify.client"))
        s.seekFinished(succeeded: true, player: "com.spotify.client")
        XCTAssertFalse(s.seekHidden)
        s.seekFinished(succeeded: false, player: "com.spotify.client")
        XCTAssertTrue(s.seekHidden)
        s.ingest(line: line(bundle: "org.mozilla.firefox"))
        XCTAssertFalse(s.seekHidden)
    }

    func testToggleThatDoesNotFlipTwiceIsHidden() async {
        let s = fallbackService()
        s.start()
        XCTAssertEqual(s.source, .spotifyAndMusic)
        s.ingestFallback(userInfo: ["Name": "S", "Duration": 1000, "Player State": "Playing"], player: .spotify)
        await s.perform(.toggle)
        XCTAssertTrue(s.hiddenCommands.isEmpty, "one missed press keeps the button")
        await s.perform(.toggle)
        XCTAssertEqual(s.hiddenCommands, [.toggle])
        s.stop()
    }

    /// Pause, then resume before the first press's check: by then the state has flipped back, which
    /// must not count against the toggle (the fallback's only play/pause control).
    func testQuickPauseAndResumeKeepsToggle() async {
        var service: NowPlayingService!
        var playing = true
        service = fallbackService(verify: 0.3) { _ in
            playing.toggle()
            let state = playing ? "Playing" : "Paused"
            await MainActor.run {
                service.ingestFallback(userInfo: ["Name": "S", "Duration": 1000, "Player State": state], player: .spotify)
            }
            return true
        }
        service.start()
        service.ingestFallback(userInfo: ["Name": "S", "Duration": 1000, "Player State": "Playing"], player: .spotify)
        for _ in 0..<2 {
            let pause = Task { await service.perform(.toggle) }
            await waitUntil { service.info?.isPlaying == false }
            await service.perform(.toggle)
            await pause.value
        }
        XCTAssertTrue(service.hiddenCommands.isEmpty)
        service.stop()
    }

    func testToggleThatFlipsIsKept() async {
        var service: NowPlayingService!
        service = fallbackService { _ in
            await MainActor.run {
                service.ingestFallback(userInfo: ["Name": "S", "Duration": 1000, "Player State": "Paused"], player: .spotify)
            }
            return true
        }
        service.start()
        service.ingestFallback(userInfo: ["Name": "S", "Duration": 1000, "Player State": "Playing"], player: .spotify)
        await service.perform(.toggle)
        XCTAssertTrue(service.hiddenCommands.isEmpty)
        service.stop()
    }

    func testNextThatKeepsTitleAndPositionTwiceIsHidden() async {
        let s = fallbackService()
        s.start()
        s.ingestFallback(userInfo: ["Name": "S", "Player State": "Playing"], player: .music)
        await s.perform(.next)
        XCTAssertTrue(s.hiddenCommands.isEmpty)
        await s.perform(.next)
        XCTAssertEqual(s.hiddenCommands, [.next])
        s.stop()
    }

    /// Previous partway into a song restarts it (Spotify and Music both do): same title, but the
    /// position jumped back. That is a reaction.
    func testPreviousThatRestartsTheSongIsKept() async {
        var service: NowPlayingService!
        service = fallbackService { _ in
            await MainActor.run {
                service.ingestFallback(userInfo: ["Name": "S", "Duration": 200000, "Playback Position": 0.2,
                                                  "Player State": "Playing"], player: .spotify)
            }
            return true
        }
        service.start()
        for _ in 0..<2 {
            service.ingestFallback(userInfo: ["Name": "S", "Duration": 200000, "Playback Position": 60.0,
                                              "Player State": "Playing"], player: .spotify)
            await service.perform(.previous)
        }
        XCTAssertTrue(service.hiddenCommands.isEmpty)
        service.stop()
    }

    func testPositionMovingForwardIsNoReactionToPrevious() {
        let t = Date(timeIntervalSince1970: 1000)
        var before = NowPlayingInfo(title: "S", elapsed: 60, timestamp: t, rate: 1, isPlaying: true, bundleID: "b")
        var after = before
        after.elapsed = 60.9; after.timestamp = t.addingTimeInterval(1)   // a fresh reading, still playing on
        XCTAssertFalse(NowPlayingService.reacted(to: .previous, before: before, after: after, now: t.addingTimeInterval(1)))
        after.elapsed = 0.5
        XCTAssertTrue(NowPlayingService.reacted(to: .previous, before: before, after: after, now: t.addingTimeInterval(1)))
        XCTAssertTrue(NowPlayingService.reacted(to: .next, before: before, after: after, now: t.addingTimeInterval(1)))
        before.elapsed = nil; after.elapsed = nil
        XCTAssertFalse(NowPlayingService.reacted(to: .next, before: before, after: after, now: t.addingTimeInterval(1)),
                       "no position and the same title: no reaction")
    }

    func testScriptFailingTwiceHides() async {
        let s = fallbackService { _ in false }
        s.start()
        s.ingestFallback(userInfo: ["Name": "S", "Player State": "Playing"], player: .spotify)
        await s.perform(.previous)
        XCTAssertTrue(s.hiddenCommands.isEmpty)
        await s.perform(.previous)
        XCTAssertEqual(s.hiddenCommands, [.previous])
        s.stop()
    }

    func testStopClearsState() {
        let s = fallbackService()
        s.start()
        s.ingestFallback(userInfo: ["Name": "S", "Player State": "Playing"], player: .spotify)
        XCTAssertNotNil(s.info)
        s.stop()
        XCTAssertNil(s.info)
        XCTAssertEqual(s.source, .off)
        XCTAssertNil(s.helperPID)
    }

    func testRestartPolicyBackoffThenFallback() {
        var p = HelperRestartPolicy(delays: [1, 5, 30], window: 600, maxExits: 4)
        let t = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(p.exited(at: t), .restart(after: 1))
        XCTAssertEqual(p.exited(at: t.addingTimeInterval(10)), .restart(after: 5))
        XCTAssertEqual(p.exited(at: t.addingTimeInterval(20)), .restart(after: 30))
        XCTAssertEqual(p.exited(at: t.addingTimeInterval(60)), .fallback)
    }

    func testRestartPolicyForgetsOldExits() {
        var p = HelperRestartPolicy(delays: [1, 5, 30], window: 600, maxExits: 4)
        let t = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(p.exited(at: t), .restart(after: 1))
        XCTAssertEqual(p.exited(at: t.addingTimeInterval(10)), .restart(after: 5))
        XCTAssertEqual(p.exited(at: t.addingTimeInterval(700)), .restart(after: 1))
    }

    // MARK: Orchestration

    func testSelfTestFailingTwiceFallsBack() async {
        let s = brokenHelperService()
        s.start()
        await waitUntil { s.source == .spotifyAndMusic }
        XCTAssertEqual(s.source, .spotifyAndMusic)
        XCTAssertNil(s.helperPID)
        s.stop()
    }

    func testStopRightAfterStartStaysOff() async {
        let s = brokenHelperService()
        s.start()
        s.stop()
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(s.source, .off, "no late flip to the fallback")
        XCTAssertNil(s.info)
    }

    func testLinesAfterStopAreIgnored() {
        let s = allAppsService()
        s.ingest(line: line(bundle: "com.spotify.client"))
        XCTAssertNotNil(s.info)
        s.stop()
        s.ingest(line: line(bundle: "com.spotify.client", title: "Late"))
        XCTAssertNil(s.info)
        XCTAssertEqual(s.source, .off)
    }

    func testFallbackInputAfterStopIsIgnored() {
        let s = fallbackService()
        s.start()
        s.stop()
        s.ingestFallback(userInfo: ["Name": "S", "Player State": "Playing"], player: .spotify)
        XCTAssertNil(s.info)
    }

    func testHelperLinesAfterFallbackSwitchAreIgnored() {
        let s = allAppsService()
        for _ in 0..<4 { s.streamExited(1) }
        XCTAssertEqual(s.source, .spotifyAndMusic)
        s.ingest(line: line(bundle: "com.apple.Safari"))
        XCTAssertNil(s.info, "helper data must not mix into the fallback state")
    }

    func testStartTwiceIsIdempotent() async {
        let s = brokenHelperService()
        s.start()
        s.start()
        await waitUntil { s.source == .spotifyAndMusic }
        XCTAssertEqual(s.source, .spotifyAndMusic)
        s.start()
        XCTAssertEqual(s.source, .spotifyAndMusic)
        s.stop()
    }

    func testFourthExitFallsBackAndStaysUntilRelaunch() {
        let s = allAppsService()
        for _ in 0..<3 {
            s.streamExited(1)
            XCTAssertEqual(s.source, .allApps)
        }
        s.streamExited(1)
        XCTAssertEqual(s.source, .spotifyAndMusic)
        s.stop()
        XCTAssertEqual(s.source, .off)
        s.start()  // goes straight to the fallback: no self-test, no helper
        XCTAssertEqual(s.source, .spotifyAndMusic)
        XCTAssertNil(s.helperPID)
        s.stop()
    }

    func testGivingUpAfterFailedSelfTestSurvivesRestart() async {
        let s = brokenHelperService()
        s.start()
        await waitUntil { s.source == .spotifyAndMusic }
        s.stop()
        s.start()
        XCTAssertEqual(s.source, .spotifyAndMusic, "no new self-test until the next launch")
        s.stop()
    }

    // MARK: Fallback seek

    func testFallbackSpotifySeekUsesScript() async {
        var scripts: [String] = []
        let s = fallbackService { scripts.append($0); return true }
        s.start()
        s.ingestFallback(userInfo: ["Name": "S", "Duration": 200000, "Playback Position": 1.0, "Player State": "Playing"], player: .spotify)
        await s.seek(toSeconds: 42.5)
        XCTAssertEqual(scripts, ["tell application id \"com.spotify.client\" to set player position to 42.500"])
        XCTAssertFalse(s.seekHidden)
        s.stop()
    }

    func testFallbackSeekFailureHidesSeek() async {
        let s = fallbackService { _ in false }
        s.start()
        s.ingestFallback(userInfo: ["Name": "S", "Duration": 200000, "Playback Position": 1.0, "Player State": "Playing"], player: .spotify)
        await s.seek(toSeconds: 10)
        XCTAssertTrue(s.seekHidden)
        s.stop()
    }

    func testFallbackMusicSeekRunsNothing() async {
        var scripts: [String] = []
        let s = fallbackService { scripts.append($0); return true }
        s.start()
        s.ingestFallback(userInfo: ["Name": "M", "Total Time": 1000, "Player State": "Playing"], player: .music)
        await s.seek(toSeconds: 10)
        XCTAssertTrue(scripts.isEmpty)
        s.stop()
    }
}
