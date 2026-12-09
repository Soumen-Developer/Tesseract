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
    private var stillness = LidStillness()
    /// Where the effect starts when `useFixedStart` is off.
    public private(set) var restingReference = LidRestingReference()

    public init() {}

    /// Feeds one sensor reading. A nil angle (no reading: the sensor is gone, asleep or failed)
    /// clears the stillness dwell and the resting reference, so the effect starts from the fixed
    /// threshold again until the lid next rests.
    public mutating func observe(angle: Double?, at now: TimeInterval, settings: LidSettings) -> LidFrame {
        guard let angle else {
            stillness = LidStillness()
            restingReference.reset()
            return LidFrame(target: 0, isMoving: false, isCleared: false)
        }
        stillness.observe(angle: angle, at: now, delay: settings.clearSeconds)
        restingReference.observe(angle: angle, isStill: stillness.isStill)
        if stillness.isStill {
            return LidFrame(target: 0, isMoving: false, isCleared: true)
        }
        return LidFrame(target: progress(angle: angle, settings: settings), isMoving: true, isCleared: false)
    }

    /// Progress for `angle` (for example an estimate between readings) against the current
    /// start: the resting angle, or the fixed threshold when `useFixedStart` is on. Before the lid
    /// has rested anywhere the threshold is the start in both cases.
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
