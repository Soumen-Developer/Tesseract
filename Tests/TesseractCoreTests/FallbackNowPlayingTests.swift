import XCTest
@testable import TesseractCore

final class FallbackNowPlayingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)

    func testSpotifyPlaying() throws {
        let info = try XCTUnwrap(FallbackNowPlaying.info(from: [
            "Name": "S", "Artist": "A", "Album": "Al", "Duration": 200000,
            "Playback Position": 12.5, "Player State": "Playing",
        ], player: .spotify, now: now))
        XCTAssertEqual(info.title, "S")
        XCTAssertEqual(info.artist, "A")
        XCTAssertEqual(info.duration, 200)
        XCTAssertEqual(info.elapsed, 12.5)
        XCTAssertEqual(info.timestamp, now)
        XCTAssertTrue(info.isPlaying)
        XCTAssertEqual(info.rate, 1)
        XCTAssertEqual(info.bundleID, "com.spotify.client")
        XCTAssertEqual(info.commands, [.toggle, .next, .previous])
        XCTAssertTrue(info.canSeek)
    }

    func testSpotifyPausedHasZeroRate() throws {
        let info = try XCTUnwrap(FallbackNowPlaying.info(from: [
            "Name": "S", "Duration": 200000, "Playback Position": 3.0, "Player State": "Paused",
        ], player: .spotify, now: now))
        XCTAssertFalse(info.isPlaying)
        XCTAssertEqual(info.rate, 0)
    }

    func testSpotifyStoppedIsNil() {
        XCTAssertNil(FallbackNowPlaying.info(from: ["Name": "S", "Player State": "Stopped"], player: .spotify, now: now))
    }

    func testMusicHasNoPosition() throws {
        let info = try XCTUnwrap(FallbackNowPlaying.info(from: [
            "Name": "M", "Artist": "B", "Total Time": 180000, "Player State": "Playing",
        ], player: .music, now: now))
        XCTAssertEqual(info.duration, 180)
        XCTAssertNil(info.elapsed)
        XCTAssertFalse(info.canSeek)
        XCTAssertEqual(info.bundleID, "com.apple.Music")
        XCTAssertEqual(info.commands, [.toggle, .next, .previous])
    }

    func testMissingNameIsNil() {
        XCTAssertNil(FallbackNowPlaying.info(from: ["Player State": "Playing"], player: .spotify, now: now))
        XCTAssertNil(FallbackNowPlaying.info(from: ["Name": "", "Player State": "Playing"], player: .music, now: now))
    }

    func testZeroDurationIsUnknown() throws {
        let info = try XCTUnwrap(FallbackNowPlaying.info(from: [
            "Name": "S", "Duration": 0, "Player State": "Playing",
        ], player: .spotify, now: now))
        XCTAssertNil(info.duration)
    }

    func testScripts() {
        XCTAssertEqual(FallbackNowPlaying.script(for: .toggle, player: .spotify),
                       "tell application id \"com.spotify.client\" to playpause")
        XCTAssertEqual(FallbackNowPlaying.script(for: .next, player: .music),
                       "tell application id \"com.apple.Music\" to next track")
        XCTAssertEqual(FallbackNowPlaying.script(for: .previous, player: .music),
                       "tell application id \"com.apple.Music\" to previous track")
        XCTAssertNil(FallbackNowPlaying.script(for: .play, player: .music))
    }

    func testSeekScript() {
        XCTAssertEqual(FallbackNowPlaying.seekScript(toSeconds: 12.5, player: .spotify),
                       "tell application id \"com.spotify.client\" to set player position to 12.500")
        XCTAssertNil(FallbackNowPlaying.seekScript(toSeconds: 12, player: .music))
        XCTAssertNil(FallbackNowPlaying.seekScript(toSeconds: .nan, player: .spotify))
    }
}
