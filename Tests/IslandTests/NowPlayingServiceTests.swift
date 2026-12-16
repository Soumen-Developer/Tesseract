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
        script: @escaping (FallbackPlayer, NowPlayingCommand) async -> Bool = { _, _ in true }
    ) -> NowPlayingService {
        NowPlayingService(helperLocation: nil, timings: .init(verifyWindow: verify), runScript: script)
    }

    func testFailedCommandIsHidden() {
        let s = fallbackService()
        s.ingest(line: line(bundle: "com.spotify.client"))
        s.commandFinished(.next, succeeded: true, player: "com.spotify.client")
        XCTAssertTrue(s.hiddenCommands.isEmpty)
        s.commandFinished(.next, succeeded: false, player: "com.spotify.client")
        XCTAssertEqual(s.hiddenCommands, [.next])
    }

    func testHiddenCommandsResetOnPlayerChange() {
        let s = fallbackService()
        s.ingest(line: line(bundle: "com.spotify.client"))
        s.commandFinished(.next, succeeded: false, player: "com.spotify.client")
        s.ingest(line: line(bundle: "com.spotify.client", title: "Other"))
        XCTAssertEqual(s.hiddenCommands, [.next], "same player keeps the command hidden")
        s.ingest(line: line(bundle: "com.apple.Safari"))
        XCTAssertTrue(s.hiddenCommands.isEmpty)
        XCTAssertFalse(s.seekHidden)
    }

    func testSeekFailureHidesSeek() {
        let s = fallbackService()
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
        service = fallbackService { _, _ in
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
        let s = fallbackService { _, _ in false }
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
        var p = HelperRestartPolicy(delays: [1, 5, 30], window: 600, maxExits: 3)
        let t = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(p.exited(at: t), .restart(after: 1))
        XCTAssertEqual(p.exited(at: t.addingTimeInterval(10)), .restart(after: 5))
        XCTAssertEqual(p.exited(at: t.addingTimeInterval(20)), .fallback)
    }

    func testRestartPolicyForgetsOldExits() {
        var p = HelperRestartPolicy(delays: [1, 5, 30], window: 600, maxExits: 3)
        let t = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(p.exited(at: t), .restart(after: 1))
        XCTAssertEqual(p.exited(at: t.addingTimeInterval(10)), .restart(after: 5))
        XCTAssertEqual(p.exited(at: t.addingTimeInterval(700)), .restart(after: 1))
    }
}
