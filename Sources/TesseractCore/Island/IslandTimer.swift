import Foundation

/// Preset countdown timer as a value: it stores an end date, so it survives sleep.
public struct IslandTimer: Equatable {
    public static let presets: [TimeInterval] = [60, 300, 600, 1500]

    public private(set) var endDate: Date?
    private var duration: TimeInterval = 0

    public init() {}

    public mutating func start(duration: TimeInterval, now: Date) {
        self.duration = duration
        endDate = now.addingTimeInterval(duration)
    }

    public mutating func cancel() { endDate = nil; duration = 0 }

    public func remaining(at: Date) -> TimeInterval? {
        guard let endDate else { return nil }
        return max(0, endDate.timeIntervalSince(at))
    }

    public func isFinished(at: Date) -> Bool {
        guard let endDate else { return false }
        return at >= endDate
    }

    public func minutesLabel(at: Date) -> String {
        guard let r = remaining(at: at), r > 0 else { return "0m" }
        return "\(Int(ceil(r / 60)))m"
    }

    /// When `minutesLabel` next changes before the end: the first whole minute before `endDate` that
    /// is later than `after`. Nil with no timer, or in the last minute (the end itself comes next).
    public func nextMinuteBoundary(after now: Date) -> Date? {
        guard let r = remaining(at: now), r > 60 else { return nil }
        let minutesLeft = (r / 60).rounded(.up) - 1   // whole minutes still ahead of `now`
        guard let endDate, minutesLeft >= 1 else { return nil }
        return endDate.addingTimeInterval(-60 * minutesLeft)
    }

    public func progress(at: Date) -> Double {
        guard let r = remaining(at: at), duration > 0 else { return 0 }
        return min(1, max(0, r / duration))
    }
}
