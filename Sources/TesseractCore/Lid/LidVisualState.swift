// Ported from Mac Duo's `FoldVisualAnimation.swift`: `FoldVisualState.at(angle:reference:)` (the
// progress and defocus curves) and the clear branch of `FoldVisualAnimation.sample` (the 0.6 s
// eased return).
// Changes for Tesseract: renamed to `LidVisualState`; only `progress` and `defocus` are kept
// (Tesseract's effects don't use `tilt`, `referenceAngle` or `coverage`: the hand-back of the last
// pixels to the real desktop is the renderer's `smoothstep(0, 0.05, p)` fade-in); the clear is a
// pure function of the elapsed time (`clearing(elapsed:)`) instead of a stateful sampler, so the
// display clock can evaluate it at any presentation time; the tracking smoothing is dropped
// (`LidAngleEstimator` de-quantizes the angle instead).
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

/// Fold geometry and optical defocus respond differently to the same bend: `progress` follows the
/// fold from the start angle, `defocus` (the blur's strength) stays barely visible for the first
/// few degrees and only becomes substantial past 15 degrees, as in Mac Duo.
public struct LidVisualState: Equatable, Sendable {
    /// Fold progress, 0...1.
    public var progress: Double
    /// Blur strength, 0...1.
    public var defocus: Double

    /// Mac Duo's clear: progress and defocus ease to 0 over this many seconds.
    public static let clearDuration: TimeInterval = 0.6

    public static let clear = LidVisualState(progress: 0, defocus: 0)

    public init(progress: Double, defocus: Double) {
        self.progress = progress
        self.defocus = defocus
    }

    /// The state at `angle` for a fold measured from `reference` (clamped to 5...140 degrees) over
    /// a span of `max(20, reference - 5)` degrees. With Δ = reference − angle:
    /// `progress = ease(Δ / span)` and
    /// `defocus = 0.16·ease(Δ/15)·ease(Δ/6) + 0.84·ease((Δ − 15) / max(10, span − 15))`, capped at 1.
    public static func at(angle: Double, reference: Double) -> LidVisualState {
        guard angle.isFinite, reference.isFinite else { return .clear }
        let reference = min(140, max(5, reference))
        let delta = max(0, reference - angle)
        guard delta > 0 else { return .clear }
        // A low resting angle must not compress the whole effect into one or two sensor degrees.
        let span = max(20, reference - 5)
        let progress = ease(delta / span)
        // Barely visible for 1-3 degrees, substantial at 15, with room for deeper closure.
        let defocus = 0.16 * ease(delta / 15) * ease(delta / 6)
            + 0.84 * ease((delta - 15) / max(10, span - 15))
        return LidVisualState(progress: progress, defocus: min(1, defocus))
    }

    /// This state cleared for `elapsed` seconds: both channels scaled by `1 − ease(elapsed / 0.6)`
    /// (held before the start, exactly `.clear` at and after 0.6 s).
    public func clearing(elapsed: TimeInterval) -> LidVisualState {
        guard elapsed.isFinite else { return .clear }
        let t = min(1, max(0, elapsed / Self.clearDuration))
        if t >= 1 { return .clear }
        let remaining = 1 - Self.ease(t)
        return LidVisualState(progress: progress * remaining, defocus: defocus * remaining)
    }

    /// Smoothstep on 0...1.
    public static func ease(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        return t * t * (3 - 2 * t)
    }
}
