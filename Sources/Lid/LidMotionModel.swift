import Foundation
import LidRender
import QuartzCore
import TesseractCore

/// The lid's motion, shared between `LidController` (main thread: sensor readings, sessions) and
/// a surface's display clock (its own thread: the progress at each frame's presentation time).
/// Everything is behind `lock`.
///
/// - Each reading goes through `LidAngleEstimator`; `LidEngine` gets the estimate at the reading's
///   time (stillness, the resting reference, the target).
/// - While the engine says the lid moves ("live"), the visual state at time `t` is
///   `engine.visualState(estimate(at: t))`: progress and Mac Duo's defocus, de-quantized and
///   evaluated for the presentation time.
/// - When the gate closes (the lid held still for the clear time, a lost reading, the demo
///   ending), the state shown at that moment eases to 0 over `LidVisualState.clearDuration`
///   (Mac Duo's clear). If the lid moves again meanwhile, the larger of the two is shown, so
///   nothing jumps.
/// - The display clock asks for frames 2-3 refreshes ahead of their presentation (about 50 ms with
///   `CAMetalDisplayLink` on the M3 Air), while the estimator only extrapolates one read interval
///   past the latest reading (its window clamp, Task 1's ruling). Evaluated at the presentation
///   time itself, the estimate would sit on the clamp and step once per degree. So a snapshot
///   evaluates the state at the presentation time minus the clock's lead (`t − now` at the tick,
///   smoothed and capped at 0.1 s): evenly spaced like the presentation times, always within the
///   estimator's horizon, and late by just that lead.
/// - A session (from the controller's active output to its inactive one) fixes the effect and
///   blur. When it ends, the snapshot reads inactive and holds the state shown at that moment
///   (the surface's own end ramp takes it to 0), while the live state is free for the next one.
final class LidMotionModel: @unchecked Sendable {
    /// Progress at or below this is shown as nothing (and the visual state is `.clear`).
    static let epsilon = 0.0005

    private let lock = NSLock()
    /// The current time (`CACurrentMediaTime` base); tests inject their own.
    private let now: @Sendable () -> CFTimeInterval
    private var estimator = LidAngleEstimator()
    private var engine = LidEngine()
    private var settings = LidSettings()
    private var live = false
    private var clear: (start: CFTimeInterval, from: LidVisualState)?
    private var session: (effect: LidEffect, blur: Bool)?
    /// The last ended session: its effect, blur and the state it ended on.
    private var ended: (effect: LidEffect, blur: Bool, state: LidVisualState)?
    /// The display clock's lead (presentation time − tick time), smoothed.
    private var lead: Double?
    /// The longest lead the snapshot compensates.
    static let maxLead: Double = 0.1

    init(now: @escaping @Sendable () -> CFTimeInterval = { CACurrentMediaTime() }) {
        self.now = now
    }

    // MARK: - Main thread

    /// Feeds one reading (nil: no reading) taken at `t`; returns the engine's frame.
    func ingest(_ angle: Double?, at t: CFTimeInterval, settings: LidSettings) -> LidFrame {
        lock.lock()
        defer { lock.unlock() }
        let shown = visualLocked(at: t)
        let wasLive = live
        var estimate: Double?
        if let angle {
            estimator.observe(angle, at: t)
            estimate = estimator.estimate(at: t) ?? angle
        } else {
            estimator.reset()
        }
        let frame = engine.observe(angle: estimate, at: t, settings: settings)
        self.settings = settings
        live = frame.isMoving
        if wasLive && !live { startClearLocked(from: shown, at: t) }
        if let clear, t - clear.start >= LidVisualState.clearDuration { self.clear = nil }
        return frame
    }

    /// Closes the gate at `t` (the state shown then eases out) and starts a fresh estimator and
    /// engine, as after a reading that never came.
    func closeGate(at t: CFTimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        let shown = visualLocked(at: t)
        estimator.reset()
        engine = LidEngine()
        live = false
        startClearLocked(from: shown, at: t)
    }

    /// Forgets the motion (estimator, engine, gate, clear). Sessions are untouched.
    func reset() {
        lock.lock()
        estimator.reset()
        engine = LidEngine()
        live = false
        clear = nil
        lock.unlock()
    }

    /// When the running clear reaches 0, or nil without one.
    var clearEnd: CFTimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return clear.map { $0.start + LidVisualState.clearDuration }
    }

    func beginSession(effect: LidEffect, blur: Bool) {
        lock.lock()
        session = (effect, blur)
        lock.unlock()
    }

    /// Ends the session, holding the state shown at `t` for its snapshot.
    func endSession(at t: CFTimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        guard let session else { return }
        ended = (session.effect, session.blur, visualLocked(at: t))
        self.session = nil
    }

    // MARK: - Any thread

    /// The live visual state at time `t` (seconds, `CACurrentMediaTime` base).
    func visual(at t: CFTimeInterval) -> LidVisualState {
        lock.lock()
        defer { lock.unlock() }
        return visualLocked(at: t)
    }

    /// What a surface draws: the running session (live, active), or the last ended one (held,
    /// inactive). Called once per display refresh on the clock thread.
    func snapshot() -> LidMotionSnapshot {
        lock.lock()
        let session = self.session
        let ended = self.ended
        let fallbackEffect = settings.effect
        let fallbackBlur = settings.blur
        lock.unlock()
        let progressAt: @Sendable (CFTimeInterval) -> Double = { [weak self] t in
            self?.sessionVisual(at: t, measuringLead: true).progress ?? 0
        }
        let defocusAt: @Sendable (CFTimeInterval) -> Double = { [weak self] t in
            self?.sessionVisual(at: t, measuringLead: false).defocus ?? 0
        }
        if let session {
            return LidMotionSnapshot(effect: session.effect, progressAt: progressAt, defocusAt: defocusAt,
                                     blur: session.blur, active: true)
        }
        return LidMotionSnapshot(effect: ended?.effect ?? fallbackEffect, progressAt: progressAt,
                                 defocusAt: defocusAt, blur: ended?.blur ?? fallbackBlur, active: false)
    }

    // MARK: - Private

    /// Live during a session (at the presentation time `t` minus the clock's lead), else the last
    /// ended session's held state (or nothing). `measuringLead` updates the lead from this call
    /// (the progress is read first each tick; the defocus then reuses it).
    private func sessionVisual(at t: CFTimeInterval, measuringLead: Bool) -> LidVisualState {
        let now = self.now()
        lock.lock()
        defer { lock.unlock() }
        if measuringLead, t.isFinite {
            let measured = min(max(t - now, 0), Self.maxLead)
            lead = lead.map { $0 + 0.1 * (measured - $0) } ?? measured
        }
        if session != nil { return visualLocked(at: t - (lead ?? 0)) }
        return ended?.state ?? .clear
    }

    private func startClearLocked(from shown: LidVisualState, at t: CFTimeInterval) {
        clear = shown.progress > Self.epsilon ? (t, shown) : nil
    }

    private func visualLocked(at t: CFTimeInterval) -> LidVisualState {
        var state = LidVisualState.clear
        if live, let angle = estimator.estimate(at: t) {
            state = engine.visualState(angle: angle, settings: settings)
        }
        if let clear {
            let easing = clear.from.clearing(elapsed: t - clear.start)
            state.progress = max(state.progress, easing.progress)
            state.defocus = max(state.defocus, easing.defocus)
        }
        return state.progress > Self.epsilon ? state : .clear
    }
}
