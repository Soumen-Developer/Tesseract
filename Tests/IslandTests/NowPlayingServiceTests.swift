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

    func testFailedCommandIsHidden() {
        let s = allAppsService()
        s.ingest(line: line(bundle: "com.spotify.client"))
        s.commandFinished(.next, succeeded: true, player: "com.spotify.client")
        XCTAssertTrue(s.hiddenCommands.isEmpty)
        s.commandFinished(.next, succeeded: false, player: "com.spotify.client")
        XCTAssertEqual(s.hiddenCommands, [.next])
    }

    func testHiddenCommandsResetOnPlayerChange() {
        let s = allAppsService()
        s.ingest(line: line(bundle: "com.spotify.client"))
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

    func testToggleThatDoesNotFlipIsHidden() async {
        let s = fallbackService()
        s.start()
        XCTAssertEqual(s.source, .spotifyAndMusic)
        s.ingestFallback(userInfo: ["Name": "S", "Duration": 1000, "Player State": "Playing"], player: .spotify)
        await s.perform(.toggle)
        XCTAssertEqual(s.hiddenCommands, [.toggle])
        s.stop()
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

    func testNextThatKeepsTitleIsHidden() async {
        let s = fallbackService()
        s.start()
        s.ingestFallback(userInfo: ["Name": "S", "Player State": "Playing"], player: .music)
        await s.perform(.next)
        XCTAssertEqual(s.hiddenCommands, [.next])
        s.stop()
    }

    func testScriptFailureHidesImmediately() async {
        let s = fallbackService { _ in false }
        s.start()
        s.ingestFallback(userInfo: ["Name": "S", "Player State": "Playing"], player: .spotify)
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
