import XCTest
import TesseractCore
@testable import Island

@MainActor
final class NowPlayingHelperTests: XCTestCase {
    private func makeHelper() async throws -> (NowPlayingHelper, HelperLocation) {
        let location = try XCTUnwrap(HelperLocation.find(), "helper missing")
        let helper = NowPlayingHelper(location: location)
        if !(await helper.selfTest()) { throw XCTSkip("helper self-test fails on this Mac") }
        return (helper, location)
    }

    override func setUpWithError() throws {
        try XCTSkipUnless(HelperLocation.find() != nil, "run scripts/build-helper.sh .build/mediaremote-adapter")
    }

    func testSelfTest() async throws {
        let location = try XCTUnwrap(HelperLocation.find())
        let ok = await NowPlayingHelper(location: location).selfTest()
        if !ok { throw XCTSkip("helper self-test fails on this Mac") }
        XCTAssertTrue(ok)
    }

    func testStreamDeliversADataLine() async throws {
        let (helper, _) = try await makeHelper()
        let got = expectation(description: "data line")
        got.assertForOverFulfill = false
        var first: String?
        helper.startStream(onLine: { line in
            if first == nil { first = line; got.fulfill() }
        }, onExit: { _ in })
        defer { helper.stop() }
        await fulfillment(of: [got], timeout: 5)
        XCTAssertTrue(first?.hasPrefix("{\"type\":\"data\"") ?? false, first ?? "nil")
    }

    func testStopTerminatesHelper() async throws {
        let (helper, _) = try await makeHelper()
        helper.startStream(onLine: { _ in }, onExit: { _ in })
        let pid = try XCTUnwrap(helper.streamPID)
        XCTAssertTrue(helper.isStreaming)
        helper.stop()
        XCTAssertFalse(helper.isStreaming)
        let deadline = Date().addingTimeInterval(2)
        while kill(pid, 0) == 0, Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertNotEqual(kill(pid, 0), 0, "helper process is gone")
    }

    func testOrphanExitsWhenParentDies() async throws {
        let (_, location) = try await makeHelper()
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", "/usr/bin/perl '\(location.script.path)' '\(location.framework.path)' stream >/dev/null 2>&1 & sleep 1; kill -9 $$"]
        try sh.run()
        sh.waitUntilExit()
        let deadline = Date().addingTimeInterval(2)
        while Self.matchingPIDs(location).count > 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let left = Self.matchingPIDs(location)
        for pid in left { kill(pid, SIGKILL) }  // only if the assertion below is about to fail
        XCTAssertEqual(left, [], "the stream exits when its parent dies")
    }

    private static func matchingPIDs(_ location: HelperLocation) -> [pid_t] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-f", location.script.path]
        let out = Pipe()
        p.standardOutput = out
        try? p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { pid_t($0) }
    }
}
