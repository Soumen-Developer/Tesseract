import Foundation

public struct BatteryReading: Equatable {
    public var percent: Int
    public var onAC: Bool
    public var isCharging: Bool
    public var isCharged: Bool
    public init(percent: Int, onAC: Bool, isCharging: Bool, isCharged: Bool) {
        self.percent = percent; self.onAC = onAC; self.isCharging = isCharging; self.isCharged = isCharged
    }
}

/// Turns a stream of battery readings into at most one alert per reading.
/// Priority when several rules match: plug/unplug, then fully charged, then low battery.
public struct BatteryAlertDetector {
    private var previous: BatteryReading?
    private var firedLow20 = false
    private var firedLow10 = false

    public init() {}

    public mutating func observe(_ r: BatteryReading) -> IslandAlert? {
        defer { previous = r }
        guard let prev = previous else {
            // Baseline: a reading already at or below a threshold counts as crossed.
            if !r.onAC {
                if r.percent <= 20 { firedLow20 = true }
                if r.percent <= 10 { firedLow10 = true }
            }
            return nil
        }
        if r.onAC { firedLow20 = false; firedLow10 = false }

        if !prev.onAC && r.onAC { return .pluggedIn(percent: r.percent) }
        if prev.onAC && !r.onAC { return .unplugged(percent: r.percent) }
        if !prev.isCharged && r.isCharged { return .fullyCharged }

        guard !r.onAC else { return nil }
        if r.percent <= 10 && !firedLow10 {
            firedLow10 = true; firedLow20 = true
            return .lowBattery(percent: 10)
        }
        if r.percent <= 20 && !firedLow20 {
            firedLow20 = true
            return .lowBattery(percent: 20)
        }
        return nil
    }
}

/// Debounces Wi-Fi changes: a change is reported only if the state is still different from
/// the last reported one 3 s after the latest change.
public struct WiFiAlertFilter {
    public static let settle: TimeInterval = 3

    private var reported: Bool?
    private var latest: Bool?
    private var suppressUntil: Date?
    public private(set) var settleDeadline: Date?

    public init() {}

    public mutating func observe(connected: Bool, at: Date) {
        guard reported != nil else {
            reported = connected; latest = connected
            return
        }
        latest = connected
        if let until = suppressUntil, at < until {
            reported = connected
            settleDeadline = nil
            return
        }
        settleDeadline = at.addingTimeInterval(Self.settle)
    }

    public mutating func settle(now: Date) -> IslandAlert? {
        guard let deadline = settleDeadline, now >= deadline else { return nil }
        settleDeadline = nil
        guard let latest, latest != reported else { return nil }
        reported = latest
        return latest ? .wifiConnected : .wifiDisconnected
    }

    /// Sleep/wake: changes observed before `until` update the baseline silently. A change still
    /// settling is dropped and the last state seen becomes the baseline, so the next real change is
    /// measured against what is true now (not missed, and no spurious pop-up from a stale baseline).
    public mutating func suppress(until: Date) {
        suppressUntil = until
        settleDeadline = nil
        if let latest { reported = latest }
    }
}

public struct BluetoothAlertGate {
    public static let quietPeriod: TimeInterval = 5
    private var startedAt: Date?

    public init() {}

    public mutating func started(at: Date) { startedAt = at }

    public func allows(at: Date) -> Bool {
        guard let startedAt else { return true }
        return at.timeIntervalSince(startedAt) >= Self.quietPeriod
    }

    public static func kind(major: UInt32, minor: UInt32) -> BluetoothKind {
        switch major {
        case 0x04:
            switch minor {
            case 0x01, 0x02, 0x06: return .headphones
            case 0x05: return .speaker
            default: return .generic
            }
        case 0x05:
            if minor & 0x10 != 0 { return .keyboard }
            if minor & 0x20 != 0 { return .mouse }
            if minor & 0x0F == 0x02 { return .gameController }
            return .generic
        default:
            return .generic
        }
    }
}
