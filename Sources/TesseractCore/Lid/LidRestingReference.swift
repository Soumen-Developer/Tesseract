// Ported from Mac Duo's `LidMotionReference.swift` and the span rule of
// `FoldVisualState.at(angle:reference:)` in `FoldVisualAnimation.swift`.
// Changes for Tesseract: renamed to `LidRestingReference`; the resting angle is capped at 140
// degrees when recorded; `reference(fallback:)` returns the resting angle itself (it is no longer
// limited by the saved setting) and, before the first dwell, the first reading (the angle the lid
// was at when the sensor started), so nothing shows at launch, wake or after the demo;
// the `clearWhenStill` switch is dropped because Tesseract always clears when still.
//
// MIT License
//
// Copyright (c) 2026 Mac Duo contributors
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import Foundation

/// The angle the lid last held still at, capped at 140 degrees: the effect's starting angle, so
/// it begins as soon as the lid starts to close from wherever it rested. Before the first dwell
/// the first reading is the start, so a lid already below the saved setting at launch, after a
/// wake or after the demo shows nothing until it moves.
///
/// Holds no dwell logic of its own: the caller passes `LidStillness`'s decision. Only the edge
/// into stillness records an angle, so one-degree jitter while held never walks the anchor, and a
/// later dwell replaces it in either direction.
public struct LidRestingReference: Equatable {
    public static let maxAngle: Double = 140

    /// The angle recorded by the most recent completed dwell, if any.
    public private(set) var restingAngle: Double?
    /// The first reading since the last reset (capped at 140 degrees), if any.
    public private(set) var startingAngle: Double?
    private var wasStill = false

    public init() {}

    public mutating func reset() { self = LidRestingReference() }

    public mutating func observe(angle: Double?, isStill: Bool) {
        guard let angle, angle.isFinite, (0...180).contains(angle) else {
            reset()
            return
        }
        if startingAngle == nil { startingAngle = min(Self.maxAngle, angle) }
        if isStill && !wasStill { restingAngle = min(Self.maxAngle, angle) }
        wasStill = isStill
    }

    /// The angle progress is measured from: the resting angle, else the first reading, else
    /// `fallback` (the fixed threshold) before any reading.
    public func reference(fallback: Double) -> Double {
        restingAngle ?? startingAngle ?? fallback
    }
}

extension LidMath {
    /// Smoothstep progress from the resting angle `rest` (0) over a span of `max(20, rest - 5)`
    /// degrees (1). `rest` is clamped to 5...140. A low resting angle keeps the 20 degree span so
    /// the effect is not squeezed into one or two sensor degrees.
    public static func restProgress(angle: Double, rest: Double) -> Double {
        guard angle.isFinite, rest.isFinite else { return 0 }
        let r = min(LidRestingReference.maxAngle, max(5, rest))
        let t = min(1, max(0, (r - angle) / max(20, r - 5)))
        return t * t * (3 - 2 * t)
    }
}
