import Foundation

/// Removes the whole-degree steps from the lid-angle sensor so the effect can be drawn at any
/// presentation time.
///
/// The sensor reports rounded whole degrees, so a reading `r` means the true angle was somewhere
/// in `[r - 0.5, r + 0.5]` when it was read, and a change from `r` to `r - 1` means the angle
/// just crossed `r - 0.5`. Each change of the reading is taken as that boundary measurement, at
/// the middle of the read interval it happened in, and fed to an alpha-beta tracker (alpha 0.5,
/// beta 0.1) whose velocity comes from the timing of the changes, clamped to ±200 degrees/s.
///
/// - Between changes the estimate extrapolates linearly from the last update. It is clamped to the
///   latest reading's window `[r - 0.5, r + 0.5]`, widened only in the direction of travel by the
///   distance the lid covers in one read interval: the reading is up to one interval old at a
///   presentation time, so the lid can legitimately be that far past it. A strict ±0.5 clamp pins
///   the estimate for a frame before every change and fails the smoothness target.
/// - Each update's correction is blended into the shown estimate over 60 ms instead of applied
///   as a step (the filter itself is the plain alpha-beta update).
/// - The first change after a start, a reversal or a long pause only places the estimate; the
///   next one measures the velocity from the two changes' timing (two-point start).
/// - After 0.25 s without a change the estimate eases back to the raw reading (over 0.15 s), so a
///   lid that stops settles exactly on what the sensor says.
/// - A jump of more than 10 degrees (a dropped run of reads) snaps to the new reading with no
///   velocity, so there is no overshoot.
///
/// Pure and time-injected: pass the sensor's read times and the presentation times.
public struct LidAngleEstimator {
    public static let alpha = 0.5
    public static let beta = 0.1
    /// Fastest believable lid speed, degrees per second.
    public static let maxSpeed = 200.0
    /// No change for this long and the estimate starts easing back to the raw reading.
    public static let revertAfter: TimeInterval = 0.25
    /// How long the ease back to the raw reading takes.
    public static let revertDuration: TimeInterval = 0.15
    /// A reading this far from the last one snaps instead of being tracked.
    public static let snapDegrees = 10.0
    /// No change for this long and the next one starts the tracker afresh.
    public static let restartAfter: TimeInterval = 1.0
    /// How long a correction takes to blend into the shown estimate.
    public static let blendDuration: TimeInterval = 0.06
    /// The longest read interval used for the crossing time and the window's travel allowance
    /// (60 Hz polling is 16.7 ms; at 4 Hz a change starts the tracker afresh anyway).
    public static let maxReadInterval: TimeInterval = 0.05

    /// The latest raw reading.
    public private(set) var reading: Double?
    /// The filter's position at `updateTime`, and its velocity in degrees per second.
    private var position = 0.0
    private var velocity = 0.0
    private var updateTime: TimeInterval = 0
    /// When the reading last changed (or the tracker started), as observed.
    private var lastChangeTime: TimeInterval = 0
    private var lastObserveTime: TimeInterval = 0
    /// The latest interval between two reads, capped at `maxReadInterval`.
    private var readInterval: TimeInterval = 0
    /// The previous boundary measurement and its time, for the two-point velocity start.
    private var lastBoundary = 0.0
    private var lastBoundaryTime: TimeInterval = 0
    /// Direction of the last change: -1 closing, +1 opening, 0 none yet.
    private var lastDirection = 0.0
    /// Changes tracked since the last (re)start.
    private var changes = 0
    /// How far the shown estimate was from the filter at `blendStart`; fades to zero over
    /// `blendDuration`.
    private var blendOffset = 0.0
    private var blendStart: TimeInterval = 0

    public init() {}

    public mutating func reset() {
        self = LidAngleEstimator()
    }

    /// Feeds one sensor reading taken at `t`.
    public mutating func observe(_ angle: Double, at t: TimeInterval) {
        guard angle.isFinite, t.isFinite else { return }
        guard let old = reading, t >= lastObserveTime else {
            start(angle, at: t)
            return
        }
        if abs(angle - old) > Self.snapDegrees {
            start(angle, at: t)
            return
        }
        let interval = min(t - lastObserveTime, Self.maxReadInterval)
        guard angle != old else {
            readInterval = interval
            lastObserveTime = t
            return
        }

        let shown = estimate(at: t) ?? old
        let direction: Double = angle < old ? -1 : 1
        // The change happened at some point since the previous read: take the middle.
        let crossingTime = t - interval / 2
        // The edge of the new reading's window on the side the lid came from.
        let boundary = angle - 0.5 * direction
        let sinceChange = t - lastChangeTime

        if changes == 0 || sinceChange > Self.restartAfter || direction != lastDirection {
            position = boundary
            velocity = 0
            changes = 1
        } else if changes == 1 || sinceChange > Self.revertAfter {
            let dt = crossingTime - lastBoundaryTime
            velocity = dt > 0 ? Self.clampSpeed((boundary - lastBoundary) / dt) : 0
            position = boundary
            changes = 2
        } else {
            let predicted = filterPosition(at: crossingTime)
            let residual = boundary - predicted
            let dt = crossingTime - updateTime
            position = predicted + Self.alpha * residual
            if dt > 0 { velocity = Self.clampSpeed(velocity + Self.beta * residual / dt) }
            changes += 1
        }

        position = min(angle + 0.5, max(angle - 0.5, position))
        updateTime = crossingTime
        reading = angle
        readInterval = interval
        lastChangeTime = t
        lastObserveTime = t
        lastBoundary = boundary
        lastBoundaryTime = crossingTime
        lastDirection = direction
        blendOffset = shown - filterPosition(at: t)
        blendStart = t
    }

    /// The estimated angle at presentation time `t`, or nil before the first reading.
    public func estimate(at t: TimeInterval) -> Double? {
        guard let r = reading else { return nil }
        guard t.isFinite else { return r }
        var e = filterPosition(at: t)
        if blendOffset != 0 {
            e += blendOffset * (1 - Self.smoothstep((t - blendStart) / Self.blendDuration))
        }
        let travel = abs(velocity) * readInterval
        let low = r - 0.5 - (velocity < 0 ? travel : 0)
        let high = r + 0.5 + (velocity > 0 ? travel : 0)
        e = min(high, max(low, e))
        let idle = t - lastChangeTime
        if idle > Self.revertAfter {
            let w = Self.smoothstep((idle - Self.revertAfter) / Self.revertDuration)
            e = w >= 1 ? r : e + (r - e) * w
        }
        return e
    }

    /// The alpha-beta filter's own track, before blending and the window clamp.
    private func filterPosition(at t: TimeInterval) -> Double {
        position + velocity * max(0, t - updateTime)
    }

    private mutating func start(_ angle: Double, at t: TimeInterval) {
        self = LidAngleEstimator()
        reading = angle
        position = angle
        updateTime = t
        lastChangeTime = t
        lastObserveTime = t
    }

    private static func clampSpeed(_ v: Double) -> Double {
        min(maxSpeed, max(-maxSpeed, v))
    }

    private static func smoothstep(_ x: Double) -> Double {
        let u = min(1, max(0, x))
        return u * u * (3 - 2 * u)
    }
}
