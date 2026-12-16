import Foundation
import IOKit.ps
import TesseractCore

/// The internal battery, event-driven: an `IOPSNotificationCreateRunLoopSource` on the main run loop
/// (it fires on every percent and time-remaining change). Each callback reads the battery and hands on
/// the reading only when it differs from the last one, so time-remaining changes go no further. On a
/// Mac without an internal battery `start` registers nothing.
@MainActor
public final class PowerSourceMonitor: IslandAlertMonitor {
    private let onReading: (BatteryReading) -> Void
    private var source: CFRunLoopSource?
    private var last: BatteryReading?

    public init(onReading: @escaping (BatteryReading) -> Void) {
        self.onReading = onReading
    }

    deinit {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            CFRunLoopSourceInvalidate(source)
        }
    }

    /// True when the power sources include an internal battery (`kIOPSInternalBatteryType`).
    public static var hasBattery: Bool { internalBattery() != nil }

    /// Registers the run-loop source and hands on the current reading at once (the detector's baseline).
    public func start() {
        guard source == nil, Self.hasBattery else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let made = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<PowerSourceMonitor>.fromOpaque(context).takeUnretainedValue().changed()
            }
        }, context)?.takeRetainedValue() else { return }
        source = made
        CFRunLoopAddSource(CFRunLoopGetMain(), made, .defaultMode)
        last = nil
        changed()
    }

    public func stop() {
        guard let source else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        CFRunLoopSourceInvalidate(source)
        self.source = nil
        last = nil
    }

    private func changed() {
        guard source != nil, let reading = Self.internalBattery().flatMap(Self.reading(from:)),
              reading != last else { return }
        last = reading
        onReading(reading)
    }

    /// The internal battery's power-source description, nil without one.
    private static func internalBattery() -> [String: Any]? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let description = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            return description
        }
        return nil
    }

    /// One power-source description as a reading; nil unless it's the internal battery with a capacity.
    static func reading(from d: [String: Any]) -> BatteryReading? {
        guard d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              let current = d[kIOPSCurrentCapacityKey] as? Int,
              let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { return nil }
        let percent = min(100, Swift.max(0, Int((Double(current) * 100 / Double(max)).rounded())))
        return BatteryReading(percent: percent,
                              onAC: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                              isCharging: d[kIOPSIsChargingKey] as? Bool ?? false,
                              isCharged: d[kIOPSIsChargedKey] as? Bool ?? false)
    }
}
