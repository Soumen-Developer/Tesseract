import Foundation

public struct LidFrame: Equatable {
    public var target: Double
    public var isMoving: Bool
    public var isCleared: Bool

    public init(target: Double, isMoving: Bool, isCleared: Bool) {
        self.target = target
        self.isMoving = isMoving
        self.isCleared = isCleared
    }
}

public struct LidEngine {
    /// The lid must be this many degrees below the start before the effect engages (the
    /// stillness hysteresis), so a small nudge never starts a session (or screen capture).
    public static let activationDegrees = 2.0

    private var stillness = LidStillness()
    /// Where the effect starts when `useFixedStart` is off.
    public private(set) var restingReference = LidRestingReference()
    /// The lid went `activationDegrees` below the start and hasn't come back to it (nor held still)
    /// since. The target is 0 while not engaged.
    public private(set) var isEngaged = false

    public init() {}

    /// Feeds one sensor reading. A nil angle (no reading: the sensor is gone, asleep or failed)
    /// clears the stillness dwell and the resting reference, so the effect starts from the fixed
    /// threshold again until the lid next rests.
    public mutating func observe(angle: Double?, at now: TimeInterval, settings: LidSettings) -> LidFrame {
        guard let angle else {
            stillness = LidStillness()
            restingReference.reset()
            isEngaged = false
            return LidFrame(target: 0, isMoving: false, isCleared: false)
        }
        stillness.observe(angle: angle, at: now, delay: settings.clearSeconds)
        restingReference.observe(angle: angle, isStill: stillness.isStill)
        if stillness.isStill {
            isEngaged = false
            return LidFrame(target: 0, isMoving: false, isCleared: true)
        }
        let below = startAngle(settings: settings) - angle
        if below >= Self.activationDegrees {
            isEngaged = true
        } else if below <= 0 {
            isEngaged = false
        }
        return LidFrame(target: isEngaged ? progress(angle: angle, settings: settings) : 0,
                        isMoving: true, isCleared: false)
    }

    /// The angle the effect starts from: the resting angle (else the first reading), or with
    /// `useFixedStart` the threshold, clamped as the progress curves clamp it. With
    /// `useFixedStart`, a lid that is already below the threshold before its first rest (at
    /// launch, after a wake or a lost reading) starts from that first reading instead, the same
    /// rule as resting mode, so it needs the 2° activation before anything shows. The progress
    /// is still measured from the threshold (`progress(angle:settings:)`).
    public func startAngle(settings: LidSettings) -> Double {
        if settings.useFixedStart {
            let threshold = min(140, max(60, settings.thresholdDegrees))
            guard restingReference.restingAngle == nil, let first = restingReference.startingAngle else { return threshold }
            return min(threshold, first)
        }
        return min(LidRestingReference.maxAngle, max(5, restingReference.reference(fallback: settings.thresholdDegrees)))
    }

    /// `visualState(angle:settings:)` while engaged, else `.clear`.
    public func visualStateIfEngaged(angle: Double, settings: LidSettings) -> LidVisualState {
        isEngaged ? visualState(angle: angle, settings: settings) : .clear
    }

    /// Progress for `angle` (for example an estimate between readings) against the current
    /// start: the resting angle (before the first dwell, the first reading), or the fixed
    /// threshold when `useFixedStart` is on. Ignores engagement.
    public func progress(angle: Double, settings: LidSettings) -> Double {
        let p: Double
        if settings.useFixedStart {
            p = LidMath.progress(angle: angle, threshold: settings.thresholdDegrees)
        } else {
            p = LidMath.restProgress(angle: angle, rest: restingReference.reference(fallback: settings.thresholdDegrees))
        }
        return min(max(p, 0), 1)
    }

    /// Progress and Mac Duo's defocus for `angle`, measured from the same start as
    /// `progress(angle:settings:)` (whose value `progress` equals): the resting angle, or with
    /// `useFixedStart` the threshold (clamped to 60...140, as `LidMath.progress` does).
    public func visualState(angle: Double, settings: LidSettings) -> LidVisualState {
        let reference: Double
        if settings.useFixedStart {
            reference = min(140, max(60, settings.thresholdDegrees))
        } else {
            reference = restingReference.reference(fallback: settings.thresholdDegrees)
        }
        return LidVisualState.at(angle: angle, reference: reference)
    }
}

public enum LidModeResolver {
    public static func effectiveMode(requested: LidMode, screenCaptureAllowed: Bool) -> LidMode {
        requested == .fullDesktop && !screenCaptureAllowed ? .wallpaperOnly : requested
    }
}

public enum LidTargets {
    public static func builtInKey(_ screens: [(key: String, isBuiltIn: Bool)]) -> String? {
        screens.first(where: { $0.isBuiltIn })?.key
    }
}
