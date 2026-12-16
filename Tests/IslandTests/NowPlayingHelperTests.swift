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
        sh.arguments = ["-c", "/usr/bin/perl '\(location.script.path)' '\(location.framework.path)' stream >/dev/null 2>&1 & sleep 60"]
        try sh.run()
        defer { if sh.isRunning { kill(sh.processIdentifier, SIGKILL) }; Self.reap(location) }
        let started = try await Self.waitFor(timeout: 5) { !NowPlayingHelper.leftoverPIDs(matching: location).isEmpty }
        XCTAssertTrue(started, "the stream was running before its parent died")
        guard started else { return }
        kill(sh.processIdentifier, SIGKILL)
        sh.waitUntilExit()
        let gone = try await Self.waitFor(timeout: 2) { NowPlayingHelper.leftoverPIDs(matching: location).isEmpty }
        XCTAssertTrue(gone, "the stream exits when its parent dies")
    }

    func testKillLeftoversSparesExcludedAndNonPerl() async throws {
        let (helper, location) = try await makeHelper()
        helper.startStream(onLine: { _ in }, onExit: { _ in })
        defer { helper.stop() }
        let pid = try XCTUnwrap(helper.streamPID)
        // A non-perl process whose command line contains the script path.
        let decoy = Process()
        decoy.executableURL = URL(fileURLWithPath: "/bin/sh")
        decoy.arguments = ["-c", "sleep 30", "_", location.script.path]
        try decoy.run()
        defer { if decoy.isRunning { decoy.terminate() }; Self.reap(location) }
        let listed = try await Self.waitFor(timeout: 3) {
            NowPlayingHelper.leftoverPIDs(matching: location).contains(pid)
        }
        XCTAssertTrue(listed)
        XCTAssertFalse(NowPlayingHelper.leftoverPIDs(matching: location).contains(decoy.processIdentifier),
                       "a non-perl process is never a match")

        NowPlayingHelper.killLeftovers(matching: location, excluding: [pid])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(kill(pid, 0), 0, "an excluded pid survives")
        XCTAssertTrue(decoy.isRunning, "a non-perl decoy survives")

        NowPlayingHelper.killLeftovers(matching: location)
        let dead = try await Self.waitFor(timeout: 3) { !NowPlayingHelper.leftoverPIDs(matching: location).contains(pid) }
        XCTAssertTrue(dead, "an unexcluded perl helper is killed")
        XCTAssertTrue(decoy.isRunning, "the decoy still survives")
    }

    private static func waitFor(timeout: TimeInterval, _ condition: () -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }

    /// Test cleanup: kill any helper this run left.
    private static func reap(_ location: HelperLocation) {
        for pid in NowPlayingHelper.leftoverPIDs(matching: location) { kill(pid, SIGKILL) }
    }
}
