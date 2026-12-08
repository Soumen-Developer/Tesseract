// Lid-angle sensor reader, written for Tesseract.
//
// The report layout comes from Sam Henri Gold's LidAngleSensor
// (https://github.com/samhenrigold/LidAngleSensor, Apache-2.0), which documents the sensor:
// HID usage page 0x20 (sensor), usage 0x8A (orientation), feature report ID 1, angle in degrees as
// a little-endian 16-bit value in bytes 1...2. No code was copied from that project.

import Foundation
import IOKit.hid
import TesseractCore

/// Reads the MacBook lid-angle HID sensor on a private serial queue.
///
/// Call `start(hz:)`, `setRate(_:)` and `stop()` from the main thread. `onReading` is delivered on
/// the main thread with the angle in degrees, or with `nil` once after 15 consecutive failed reads.
/// After those 15 failures the sensor backs off to a slow retry (1 s, 2 s, 4 s, then every 5 s);
/// `setRate` only records the requested rate meanwhile, and the first good read restores it.
/// `stop()` cancels the timer and closes the device and the HID manager.
public final class LidSensor {
    /// Delivered on the main thread. Never called after `stop()`.
    public var onReading: ((Double?) -> Void)?

    static let failureLimit = 15
    private static let availability = AvailabilityCache(probe: { LidSensor.probe() })

    private let queue = DispatchQueue(label: "io.github.soumen-developer.tesseract.lid-sensor", qos: .utility)
    /// Test seam: returns a raw feature report. Nil means the real HID device.
    private let reportReader: (() -> [UInt8]?)?
    /// Test seam: multiplies the backoff delays.
    private let backoffScale: Double

    // Main-thread state.
    private var generation = 0
    private var running = false

    // Queue-confined state.
    private var connection: Connection?
    private var timer: DispatchSourceTimer?
    private var failures = 0
    private var requestedHz = 0
    private var backoffStep = 0
    private var intervalSeconds: TimeInterval = 0

    public convenience init() {
        self.init(reader: nil)
    }

    /// `reader` replaces the HID read (tests); `backoffScale` shortens the backoff delays (tests).
    init(reader: (() -> [UInt8]?)?, backoffScale: Double = 1) {
        reportReader = reader
        self.backoffScale = backoffScale
    }

    deinit {
        // No other reference exists here (queued work holds `self` strongly), so touching the
        // queue-confined state directly is safe.
        timer?.cancel()
        connection?.close()
    }

    /// True if a lid-angle sensor is present and returns a valid report. The first call probes (it
    /// opens the device briefly and closes it again); a positive answer is cached for the life of
    /// the process, a negative one until `reprobe()`.
    public static func isAvailable() -> Bool { availability.value(reprobe: false) }

    /// Probes again if the last answer was negative (the sensor may not answer in clamshell mode,
    /// or right after the built-in screen comes back); a positive answer is kept. A one-shot open
    /// and close, never a poll. Returns the current answer.
    @discardableResult
    public static func reprobe() -> Bool { availability.value(reprobe: true) }

    /// Opens the device and starts reading at `hz`. If already running, only changes the rate.
    public func start(hz: Int) {
        guard hz > 0 else { stop(); return }
        if running { setRate(hz); return }
        running = true
        generation += 1
        let gen = generation
        queue.async { [self] in
            failures = 0
            backoffStep = 0
            requestedHz = hz
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.setEventHandler { [weak self] in self?.read(generation: gen) }
            timer = source
            reschedule(Self.seconds(hz), immediately: true)
            source.resume()
        }
    }

    /// Changes the polling rate of a running sensor. A rate of 0 or less stops it. While backing
    /// off after failures, the rate is remembered and applied after the next good read.
    public func setRate(_ hz: Int) {
        guard hz > 0 else { stop(); return }
        guard running else { return }
        queue.async { [self] in
            requestedHz = hz
            if backoffStep == 0 { reschedule(Self.seconds(hz)) }
        }
    }

    /// Stops reading and closes the device and manager. Readings already queued are dropped.
    public func stop() {
        guard running else { return }
        running = false
        generation += 1
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            closeConnection()
            failures = 0
            backoffStep = 0
            intervalSeconds = 0
        }
    }

    /// The timer's current repeat interval in seconds (0 when stopped). For tests.
    func effectiveInterval() -> TimeInterval {
        queue.sync { intervalSeconds }
    }

    // MARK: - Queue

    private static func seconds(_ hz: Int) -> TimeInterval {
        1 / Double(max(1, hz))
    }

    private func reschedule(_ seconds: TimeInterval, immediately: Bool = false) {
        intervalSeconds = seconds
        let interval = DispatchTimeInterval.nanoseconds(Int(seconds * 1_000_000_000))
        timer?.schedule(deadline: immediately ? .now() : .now() + interval, repeating: interval, leeway: .milliseconds(2))
    }

    private func readReport() -> [UInt8]? {
        if let reportReader { return reportReader() }
        if connection == nil { connection = Connection.open() }
        return connection?.readReport()
    }

    private func closeConnection() {
        connection?.close()
        connection = nil
    }

    private func read(generation gen: Int) {
        if let report = readReport(), let angle = LidMath.decodeReport(report) {
            if backoffStep > 0 {
                backoffStep = 0
                reschedule(Self.seconds(requestedHz))
            }
            failures = 0
            deliver(angle, generation: gen)
            return
        }
        failures += 1
        guard failures >= Self.failureLimit else { return }
        // Reopen from scratch on the next try, and retry slowly: 1 s, 2 s, 4 s, then 5 s.
        closeConnection()
        if failures == Self.failureLimit { deliver(nil, generation: gen) }
        backoffStep += 1
        reschedule(min(5, pow(2, Double(backoffStep - 1))) * backoffScale)
    }

    private func deliver(_ angle: Double?, generation gen: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.running, self.generation == gen else { return }
            self.onReading?(angle)
        }
    }

    private static func probe() -> Bool {
        guard let connection = Connection.open() else { return false }
        connection.close()
        return true
    }

    /// Caches only a positive probe; a negative one is probed again on `value(reprobe: true)`.
    final class AvailabilityCache: @unchecked Sendable {
        private let lock = NSLock()
        private let probe: () -> Bool
        private var known: Bool?

        init(probe: @escaping () -> Bool) {
            self.probe = probe
        }

        func value(reprobe: Bool) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if let known, known || !reprobe { return known }
            let found = probe()
            known = found
            return found
        }
    }

    // MARK: - HID connection

    /// An open HID manager plus the one matching device that answered with a valid report.
    private final class Connection {
        private let manager: IOHIDManager
        private let device: IOHIDDevice
        private var isOpen = true

        private init(manager: IOHIDManager, device: IOHIDDevice) {
            self.manager = manager
            self.device = device
        }

        deinit { close() }

        /// Opens the manager matching usage page 0x20 / usage 0x8A and keeps the first device
        /// whose feature report decodes. Returns nil (with everything closed) if none does.
        static func open() -> Connection? {
            let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            let matching: [String: Any] = [
                kIOHIDDeviceUsagePageKey: 0x20,
                kIOHIDDeviceUsageKey: 0x8A,
            ]
            IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
            guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
                IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
                return nil
            }
            let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
            for device in devices where readReport(from: device).flatMap(LidMath.decodeReport) != nil {
                return Connection(manager: manager, device: device)
            }
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            return nil
        }

        func readReport() -> [UInt8]? {
            guard isOpen else { return nil }
            return Self.readReport(from: device)
        }

        func close() {
            guard isOpen else { return }
            isOpen = false
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }

        private static func readReport(from device: IOHIDDevice) -> [UInt8]? {
            var buf = [UInt8](repeating: 0, count: 8)
            var len = CFIndex(buf.count)
            let result = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &buf, &len)
            guard result == kIOReturnSuccess, len > 0 else { return nil }
            return Array(buf.prefix(min(len, buf.count)))
        }
    }
}
