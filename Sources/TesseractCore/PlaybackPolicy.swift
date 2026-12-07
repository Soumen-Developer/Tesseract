import Foundation

/// Snapshot of the system conditions that influence wallpaper playback.
public struct PlaybackConditions: Equatable {
    public var userPaused: Bool
    public var asleepOrLocked: Bool
    public var anyWindowVisible: Bool
    public var lowPowerMode: Bool
    public var onBattery: Bool

    public init(userPaused: Bool, asleepOrLocked: Bool, anyWindowVisible: Bool,
                lowPowerMode: Bool, onBattery: Bool) {
        self.userPaused = userPaused
        self.asleepOrLocked = asleepOrLocked
        self.anyWindowVisible = anyWindowVisible
        self.lowPowerMode = lowPowerMode
        self.onBattery = onBattery
    }
}

/// Pure decision: should the wallpaper video be playing right now?
public enum PlaybackPolicy {
    public static func shouldPlay(_ c: PlaybackConditions, rules: PauseRules, wallpaperEnabled: Bool) -> Bool {
        guard wallpaperEnabled, !c.userPaused else { return false }
        if rules.whenAsleep && c.asleepOrLocked { return false }
        if rules.whenCovered && !c.anyWindowVisible { return false }
        if rules.inLowPower && c.lowPowerMode { return false }
        if rules.onBattery && c.onBattery { return false }
        return true
    }
}
