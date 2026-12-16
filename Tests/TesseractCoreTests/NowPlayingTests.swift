import XCTest
@testable import TesseractCore

final class NowPlayingTests: XCTestCase {
    private func cmds(_ ids: [Int], enabled: Bool = true) -> String {
        "[" + ids.map { "{\"id\":\($0),\"name\":\"C\($0)\",\"enabled\":\(enabled)}" }.joined(separator: ",") + "]"
    }

    private func full(title: String = "Song A", extra: String = "") -> String {
        "{\"type\":\"data\",\"diff\":false,\"payload\":{\"title\":\"\(title)\",\"artist\":\"Artist A\",\"album\":\"Album A\",\"duration\":200,\"elapsedTime\":10,\"playing\":true,\"playbackRate\":1,\"timestamp\":\"2026-12-16T04:55:24Z\",\"bundleIdentifier\":\"com.example.player\",\"supportedCommands\":\(cmds([0, 1, 4]))\(extra)}}"
    }

    func testFullPayloadParses() {
        var p = NowPlayingStreamParser()
        XCTAssertTrue(p.consume(line: full()))
        let c = p.current
        XCTAssertEqual(c?.title, "Song A")
        XCTAssertEqual(c?.artist, "Artist A")
        XCTAssertEqual(c?.duration, 200)
        XCTAssertEqual(c?.elapsed, 10)
        XCTAssertEqual(c?.isPlaying, true)
        XCTAssertEqual(c?.rate, 1)
        XCTAssertEqual(c?.bundleID, "com.example.player")
        XCTAssertEqual(c?.commands, [.play, .pause, .next])
        XCTAssertEqual(c?.canSeek, false)
        XCTAssertEqual(c?.timestamp, Date(timeIntervalSince1970: 1_797_396_924))
    }

    func testTimestampFormats() {
        var p = NowPlayingStreamParser()
        _ = p.consume(line: "{\"type\":\"data\",\"diff\":false,\"payload\":{\"title\":\"T\",\"timestamp\":\"2026-12-16T04:55:24.500Z\"}}")
        XCTAssertEqual(p.current?.timestamp?.timeIntervalSince1970 ?? 0, 1_797_396_924.5, accuracy: 0.001)
        _ = p.consume(line: "{\"type\":\"data\",\"diff\":false,\"payload\":{\"title\":\"T\",\"timestamp\":1797396924000000}}")
        XCTAssertEqual(p.current?.timestamp?.timeIntervalSince1970 ?? 0, 1_797_396_924, accuracy: 0.001)
    }

    func testDiffMergesAndNullRemoves() {
        var p = NowPlayingStreamParser()
        _ = p.consume(line: full())
        XCTAssertTrue(p.consume(line: "{\"type\":\"data\",\"diff\":true,\"payload\":{\"elapsedTime\":50,\"album\":null}}"))
        XCTAssertEqual(p.current?.elapsed, 50)
        XCTAssertNil(p.current?.album)
        XCTAssertEqual(p.current?.title, "Song A")
    }

    func testFullPayloadReplacesState() {
        var p = NowPlayingStreamParser()
        _ = p.consume(line: full())
        XCTAssertTrue(p.consume(line: "{\"type\":\"data\",\"diff\":false,\"payload\":{\"title\":\"Song B\"}}"))
        XCTAssertEqual(p.current?.title, "Song B")
        XCTAssertNil(p.current?.album)
        XCTAssertTrue(p.current?.commands.isEmpty ?? false)
    }

    func testEmptyPayloadClears() {
        var p = NowPlayingStreamParser()
        _ = p.consume(line: full())
        XCTAssertTrue(p.consume(line: "{\"type\":\"data\",\"diff\":false,\"payload\":{}}"))
        XCTAssertNil(p.current)
    }

    func testIgnoresNonDataLines() {
        var p = NowPlayingStreamParser()
        _ = p.consume(line: full())
        let before = p.current
        for line in ["setup_done", "", "{not json", "{\"type\":\"error\"}"] {
            XCTAssertFalse(p.consume(line: line), line)
            XCTAssertEqual(p.current, before)
        }
    }

    func testDisabledCommandsExcluded() {
        var p = NowPlayingStreamParser()
        let list = "[{\"id\":0,\"name\":\"Play\",\"enabled\":true},{\"id\":1,\"name\":\"Pause\",\"enabled\":true},{\"id\":4,\"name\":\"Next\",\"enabled\":false}]"
        _ = p.consume(line: "{\"type\":\"data\",\"diff\":false,\"payload\":{\"title\":\"T\",\"supportedCommands\":\(list)}}")
        XCTAssertEqual(p.current?.commands, [.play, .pause])
    }

    func testSeekCommandSetsCanSeek() {
        var p = NowPlayingStreamParser()
        _ = p.consume(line: "{\"type\":\"data\",\"diff\":false,\"payload\":{\"title\":\"T\",\"supportedCommands\":\(cmds([8, 24, 11]))}}")
        XCTAssertEqual(p.current?.canSeek, true)
        XCTAssertTrue(p.current?.commands.isEmpty ?? false)
    }

    func testElapsedExtrapolates() {
        let t = Date(timeIntervalSince1970: 1000)
        var info = NowPlayingInfo(title: "T")
        info.elapsed = 10; info.timestamp = t; info.rate = 1; info.duration = 200
        XCTAssertEqual(info.elapsed(at: t.addingTimeInterval(5)), 15)
        XCTAssertEqual(info.elapsed(at: t.addingTimeInterval(1000)), 200)
        info.rate = 0
        XCTAssertEqual(info.elapsed(at: t.addingTimeInterval(5)), 10)
    }

    func testElapsedClampsAtZeroAndWithoutDuration() {
        let t = Date(timeIntervalSince1970: 1000)
        var info = NowPlayingInfo(title: "T")
        info.elapsed = 10; info.timestamp = t; info.rate = -1; info.duration = 200
        XCTAssertEqual(info.elapsed(at: t.addingTimeInterval(50)), 0)
        info.rate = 1
        XCTAssertEqual(info.elapsed(at: t.addingTimeInterval(-50)), 0)
        info.duration = nil
        XCTAssertEqual(info.elapsed(at: t.addingTimeInterval(1000)), 1010)
    }

    func testZeroDurationIsUnknown() {
        var p = NowPlayingStreamParser()
        _ = p.consume(line: "{\"type\":\"data\",\"diff\":false,\"payload\":{\"title\":\"T\",\"duration\":0,\"elapsedTime\":10,\"playbackRate\":1,\"timestamp\":1000000000}}")
        XCTAssertNil(p.current?.duration)
        XCTAssertEqual(p.current?.elapsed(at: Date(timeIntervalSince1970: 1005)), 15)
        var info = NowPlayingInfo(title: "T")
        info.elapsed = 10; info.duration = 0
        XCTAssertEqual(info.elapsed(at: Date()), 10)
    }

    func testParentBundleIDPreferred() {
        var p = NowPlayingStreamParser()
        _ = p.consume(line: full(extra: ",\"parentApplicationBundleIdentifier\":\"com.example.parent\""))
        XCTAssertEqual(p.current?.bundleID, "com.example.parent")
    }

    func testArtworkDecoded() {
        var p = NowPlayingStreamParser()
        let b64 = Data([1, 2, 3, 4]).base64EncodedString()
        _ = p.consume(line: full(extra: ",\"artworkData\":\"\(b64)\",\"artworkMimeType\":\"image/jpeg\""))
        XCTAssertEqual(p.current?.artworkData?.count, 4)
        XCTAssertEqual(p.current?.artworkMIME, "image/jpeg")
    }
}
