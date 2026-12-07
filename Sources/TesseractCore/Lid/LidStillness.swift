import Foundation

/// Detects a lid held still for a delay, using a 2 degree hysteresis anchor so slow motion is not stillness.
public struct LidStillness {
    public private(set) var isStill = false
    private var anchor: Double?
    private var since: TimeInterval = 0
    private var lastTime: TimeInterval?

    public init() {}

    @discardableResult
    public mutating func observe(angle: Double?, at now: TimeInterval, delay: TimeInterval) -> Bool {
        let delay = min(5, max(1, delay.isFinite ? delay : 2))
        guard let angle, angle.isFinite, (0...180).contains(angle), now.isFinite else {
            reset()
            return false
        }
        if let last = lastTime, now < last || now - last > 1 {
            anchor = nil
        }
        lastTime = now
        if let a = anchor {
            if abs(angle - a) >= 2 {
                anchor = angle
                since = now
            }
        } else {
            anchor = angle
            since = now
        }
        isStill = now - since >= delay
        return isStill
    }

    private mutating func reset() {
        anchor = nil
        lastTime = nil
        isStill = false
    }
}
