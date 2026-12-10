// Ported from Mac Duo's `FoldVisualAnimation.swift`: `FoldVisualState.at(angle:reference:)` (the
// progress, defocus and tilt curves and the reference angle) and the clear branch of
// `FoldVisualAnimation.sample` (the 0.6 s eased return).
// Changes for Tesseract: renamed to `LidVisualState`; `coverage` is dropped (the hand-back of the
// last pixels to the real desktop is the renderer's `smoothstep(0, 0.05, p)` fade-in); the clear
// is a pure function of the elapsed time (`clearing(elapsed:)`) instead of a stateful sampler, so
// the display clock can evaluate it at any presentation time; the tracking smoothing (including
// the critically damped tilt follower) is dropped (`LidAngleEstimator` de-quantizes the angle
// instead); `at(progress:reference:)` (the inverse, for offscreen renders) is Tesseract's own.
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
/// few degrees and only becomes substantial past 15 degrees, as in Mac Duo. `tilt` is the lid's
/// physical rotation from where it rested (Ghost tilts its plane by it), independent of the eased
/// progress, and `referenceAngle` that resting angle.
public struct LidVisualState: Equatable, Sendable {
    /// Fold progress, 0...1.
    public var progress: Double
    /// Blur strength, 0...1.
    public var defocus: Double
    /// Rotation from the resting plane in radians: Δ degrees (capped at 85) in radians.
    public var tilt: Double
    /// The resting lid angle in degrees the fold is measured from (clamped to 5...140); kept with
    /// `tilt` while a clear eases it out.
    public var referenceAngle: Double

    /// Mac Duo's clear: progress, defocus and tilt ease to 0 over this many seconds.
    public static let clearDuration: TimeInterval = 0.6
    /// Mac Duo's default reference angle (`FoldVisualState.init`).
    public static let defaultReferenceAngle = 105.0

    public static let clear = LidVisualState(progress: 0, defocus: 0)

    public init(progress: Double, defocus: Double, tilt: Double = 0,
                referenceAngle: Double = LidVisualState.defaultReferenceAngle) {
        self.progress = progress
        self.defocus = defocus
        self.tilt = tilt
        self.referenceAngle = referenceAngle
    }

    /// The state at `angle` for a fold measured from `reference` (clamped to 5...140 degrees) over
    /// a span of `max(20, reference - 5)` degrees. With Δ = reference − angle:
    /// `progress = ease(Δ / span)` and
    /// `defocus = 0.16·ease(Δ/15)·ease(Δ/6) + 0.84·ease((Δ − 15) / max(10, span − 15))`, capped at 1,
    /// `tilt = min(85, Δ)·π/180` and `referenceAngle` the clamped reference.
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
        return LidVisualState(progress: progress, defocus: min(1, defocus), tilt: min(85, delta) * .pi / 180,
                              referenceAngle: reference)
    }

    /// The state whose progress is `progress` for a fold measured from `reference`: `at(angle:
    /// reference:)` at the angle where the eased progress reaches `progress` (the inverse
    /// smoothstep). For offscreen renders that only know a progress (`--render-lid-frames`).
    public static func at(progress: Double, reference: Double = defaultReferenceAngle) -> LidVisualState {
        guard progress.isFinite, reference.isFinite, progress > 0 else { return .clear }
        let reference = min(140, max(5, reference))
        let span = max(20, reference - 5)
        let p = min(progress, 1)
        // The inverse of t²(3 − 2t) on 0...1.
        let t = 0.5 - sin(asin(1 - 2 * p) / 3)
        return at(angle: reference - span * t, reference: reference)
    }

    /// This state cleared for `elapsed` seconds: progress, defocus and tilt scaled by
    /// `1 − ease(elapsed / 0.6)`, the reference angle held (held before the start, exactly `.clear`
    /// at and after 0.6 s).
    public func clearing(elapsed: TimeInterval) -> LidVisualState {
        guard elapsed.isFinite else { return .clear }
        let t = min(1, max(0, elapsed / Self.clearDuration))
        if t >= 1 { return .clear }
        let remaining = 1 - Self.ease(t)
        return LidVisualState(progress: progress * remaining, defocus: defocus * remaining, tilt: tilt * remaining,
                              referenceAngle: referenceAngle)
    }

    /// Smoothstep on 0...1.
    public static func ease(_ t: Double) -> Double {
        let t = min(1, max(0, t))
        return t * t * (3 - 2 * t)
    }
}
