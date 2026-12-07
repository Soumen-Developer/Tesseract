import XCTest
@testable import Lid

/// Thread-safe switch for the injected reader, which runs on the sensor's queue.
private final class FakeReport: @unchecked Sendable {
    private let lock = NSLock()
    private var report: [UInt8]?
    private(set) var reads = 0

    func set(_ value: [UInt8]?) {
        lock.lock(); report = value; lock.unlock()
    }

    func read() -> [UInt8]? {
        lock.lock(); defer { lock.unlock() }
        reads += 1
        return report
    }

    var readCount: Int {
        lock.lock(); defer { lock.unlock() }
        return reads
    }
}

@MainActor
final class LidSensorTests: XCTestCase {
    func testFailingSensorBacksOffThenRestoresRequestedRate() async throws {
        let fake = FakeReport()
        fake.set(nil)
        // Scale 0.05: backoff delays become 0.05, 0.1, 0.2, 0.25 (capped) seconds.
        let sensor = LidSensor(reader: { fake.read() }, backoffScale: 0.05)
        var readings: [Double?] = []
        sensor.onReading = { readings.append($0) }

        sensor.start(hz: 60)
        try await waitUntil(timeout: 5) { sensor.effectiveInterval() > 0 }
        XCTAssertEqual(sensor.effectiveInterval(), 1.0 / 60, accuracy: 1e-9)

        // 15 failures: one nil, then the first backoff step (1 s × scale).
        try await waitUntil(timeout: 5) { readings.count == 1 }
        XCTAssertEqual(readings.count, 1)
        XCTAssertNil(readings[0] ?? nil)
        XCTAssertGreaterThanOrEqual(fake.readCount, LidSensor.failureLimit)

        // The interval keeps growing while it fails, capped at 5 s × scale.
        try await waitUntil(timeout: 5) { sensor.effectiveInterval() >= 0.1 - 1e-9 }
        try await waitUntil(timeout: 5) { abs(sensor.effectiveInterval() - 0.25) < 1e-9 }

        // A rate change while backing off is remembered, not applied.
        sensor.setRate(30)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(sensor.effectiveInterval(), 0.25, accuracy: 1e-9)
        XCTAssertEqual(readings.count, 1, "nil is delivered only once")

        // The first good read restores the requested rate.
        fake.set([1, 90, 0])
        try await waitUntil(timeout: 5) { readings.count >= 2 }
        XCTAssertEqual(readings.last ?? nil, 90)
        XCTAssertEqual(sensor.effectiveInterval(), 1.0 / 30, accuracy: 1e-9)

        sensor.stop()
        XCTAssertEqual(sensor.effectiveInterval(), 0)
    }

    func testStopDropsQueuedReadings() async throws {
        let fake = FakeReport()
        fake.set([1, 45, 0])
        let sensor = LidSensor(reader: { fake.read() })
        var readings: [Double?] = []
        sensor.onReading = { readings.append($0) }
        sensor.start(hz: 60)
        try await waitUntil(timeout: 5) { !readings.isEmpty }
        XCTAssertEqual(readings.first ?? nil, 45)
        sensor.stop()
        let count = readings.count
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(readings.count, count, "nothing delivered after stop()")
    }
}
