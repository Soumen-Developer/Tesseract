import Foundation
import TesseractCore

/// The seek bar's own position while the user drags it, and after the release until the player
/// reports back. A new *reading* (the player's `elapsed` and `timestamp`) ends the wait, not the
/// once-a-second tick, which only extrapolates the old reading; so the bar doesn't jump back to the
/// old spot and forward again. If the player never reports back, the spot expires.
struct SeekScrub: Equatable {
    /// What the player last reported; a different one means the seek landed (or something else moved it).
    struct Reading: Equatable {
        var elapsed: Double?
        var timestamp: Date?

        init(elapsed: Double?, timestamp: Date?) {
            self.elapsed = elapsed; self.timestamp = timestamp
        }

        init(_ info: NowPlayingInfo) {
            self.init(elapsed: info.elapsed, timestamp: info.timestamp)
        }
    }

    /// How long a released spot is kept without word from the player.
    static let pendingLimit: TimeInterval = 3

    private(set) var dragging: Double?
    private(set) var pending: Double?
    private var pendingReading: Reading?
    private var releasedAt: Date?

    /// Dragging, or waiting for the player after a release.
    var isActive: Bool { dragging != nil || pending != nil }

    /// The fraction to draw (and to label): the drag, else the released spot, else the player's.
    func shown(_ fraction: Double) -> Double {
        dragging ?? pending ?? fraction
    }

    mutating func drag(to fraction: Double) {
        dragging = Self.clamp(fraction)
    }

    /// Ends the drag at `fraction` and keeps it until a reading other than `reading` arrives.
    /// Returns the clamped fraction to seek to.
    mutating func release(at fraction: Double, reading: Reading, now: Date) -> Double {
        let f = Self.clamp(fraction)
        dragging = nil
        pending = f
        pendingReading = reading
        releasedAt = now
        return f
    }

    mutating func readingChanged(_ reading: Reading) {
        guard pending != nil, reading != pendingReading else { return }
        clearPending()
    }

    mutating func expire(now: Date) {
        guard let releasedAt, now.timeIntervalSince(releasedAt) >= Self.pendingLimit else { return }
        clearPending()
    }

    /// Seeking became unavailable (or available) meanwhile: drop everything.
    mutating func reset() {
        dragging = nil
        clearPending()
    }

    private mutating func clearPending() {
        pending = nil; pendingReading = nil; releasedAt = nil
    }

    private static func clamp(_ x: Double) -> Double { x.isFinite ? min(1, max(0, x)) : 0 }
}
