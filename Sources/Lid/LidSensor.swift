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
/// `stop()` cancels the timer and closes the device and the HID manager.
public final class LidSensor {
    /// Delivered on the main thread. Never called after `stop()`.
    public var onReading: ((Double?) -> Void)?

    private static let failureLimit = 15
    private static let availability: Bool = probe()

    private let queue = DispatchQueue(label: "io.github.soumen-developer.tesseract.lid-sensor", qos: .userInitiated)

    // Main-thread state.
    private var generation = 0
    private var running = false

    // Queue-confined state.
    private var connection: Connection?
    private var timer: DispatchSourceTimer?
    private var failures = 0

    public init() {}

    deinit {
        // No other reference exists here (queued work holds `self` strongly), so touching the
        // queue-confined state directly is safe.
        timer?.cancel()
        connection?.close()
    }

    /// True if a lid-angle sensor is present and returns a valid report. Probed once (it opens the
    /// device briefly), then cached for the life of the process.
    public static func isAvailable() -> Bool { availability }

    /// Opens the device and starts reading at `hz`. If already running, only changes the rate.
    public func start(hz: Int) {
        guard hz > 0 else { stop(); return }
        if running { setRate(hz); return }
        running = true
        generation += 1
        let gen = generation
        queue.async { [self] in
            failures = 0
            if connection == nil { connection = Connection.open() }
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.setEventHandler { [weak self] in self?.read(generation: gen) }
            source.schedule(deadline: .now(), repeating: Self.interval(hz), leeway: .milliseconds(2))
            timer = source
            source.resume()
        }
    }

    /// Changes the polling rate of a running sensor. A rate of 0 or less stops it.
    public func setRate(_ hz: Int) {
        guard hz > 0 else { stop(); return }
        guard running else { return }
        queue.async { [self] in
            timer?.schedule(deadline: .now() + Self.interval(hz), repeating: Self.interval(hz), leeway: .milliseconds(2))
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
            connection?.close()
            connection = nil
            failures = 0
        }
    }

    // MARK: - Queue

    private static func interval(_ hz: Int) -> DispatchTimeInterval {
        .nanoseconds(1_000_000_000 / max(1, hz))
    }

    private func read(generation gen: Int) {
        if connection == nil { connection = Connection.open() }
        let angle = connection?.readAngle()
        if let angle {
            failures = 0
            deliver(angle, generation: gen)
            return
        }
        failures += 1
        if failures == Self.failureLimit {
            // Close so the next tick reopens the device, then report the dropout once.
            connection?.close()
            connection = nil
            deliver(nil, generation: gen)
        }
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
                return nil
            }
            let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
            for device in devices where readAngle(from: device) != nil {
                return Connection(manager: manager, device: device)
            }
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            return nil
        }

        func readAngle() -> Double? {
            guard isOpen else { return nil }
            return Self.readAngle(from: device)
        }

        func close() {
            guard isOpen else { return }
            isOpen = false
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }

        private static func readAngle(from device: IOHIDDevice) -> Double? {
            var buf = [UInt8](repeating: 0, count: 8)
            var len = CFIndex(buf.count)
            let result = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &buf, &len)
            guard result == kIOReturnSuccess, len > 0 else { return nil }
            return LidMath.decodeReport(Array(buf.prefix(min(len, buf.count))))
        }
    }
}
