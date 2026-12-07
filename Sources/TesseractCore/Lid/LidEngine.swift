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

    public init() {}

    public mutating func observe(angle: Double?, at now: TimeInterval, settings: LidSettings) -> LidFrame {
        guard let angle else {
            stillness = LidStillness()
            return LidFrame(target: 0, isMoving: false, isCleared: false)
        }
        stillness.observe(angle: angle, at: now, delay: settings.clearSeconds)
        if stillness.isStill {
            return LidFrame(target: 0, isMoving: false, isCleared: true)
        }
        let target = LidMath.progress(angle: angle, threshold: settings.thresholdDegrees)
        return LidFrame(target: min(max(target, 0), 1), isMoving: true, isCleared: false)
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
