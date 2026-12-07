import Foundation

/// Chooses the sensor polling rate: 0 when disabled, 4 Hz stable, 60 Hz for 1.5 s after a >1 degree change.
public struct LidPollingPolicy {
    private var reference: Double?
    private var activeUntil: TimeInterval = -.infinity

    public init() {}

    /// A nil angle (dropped read) holds the current rate: 60 while inside the 1.5 s active window, otherwise 4. This avoids 4/60 flapping.
    public mutating func rate(angle: Double?, at now: TimeInterval, enabled: Bool) -> Int {
        guard enabled else {
            reference = nil
            activeUntil = -.infinity
            return 0
        }
        guard let angle, angle.isFinite else { return now < activeUntil ? 60 : 4 }
        if let ref = reference {
            if abs(angle - ref) > 1 {
                reference = angle
                activeUntil = now + 1.5
            }
        } else {
            reference = angle
        }
        return now < activeUntil ? 60 : 4
    }
}
