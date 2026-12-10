import Foundation
import LidRender
import QuartzCore
import TesseractCore

/// The lid's motion, shared between `LidController` (main thread: sensor readings, sessions) and
/// a surface's display clock (its own thread: the progress at each frame's tick time, which is
/// its presentation time minus the display lead).
/// Everything is behind `lock`.
///
/// - Each reading goes through `LidAngleEstimator`; `LidEngine` gets the estimate at the reading's
///   time (stillness, the start angle, the 2° activation, the target).
/// - While the engine says the lid moves and is engaged ("live"), the visual state at time `t` is
///   `engine.visualState(estimate(at: t))`: progress and Mac Duo's defocus, de-quantized, at
///   whatever time the caller asks for (a surface asks for each frame's tick time: its
///   presentation time minus the display lead, which it measures itself).
/// - When the gate closes (the lid held still for the clear time, a lost reading, the demo
///   ending), the state shown at that moment eases to 0 over `LidVisualState.clearDuration`
///   (Mac Duo's clear). If the lid moves again meanwhile, the larger of the two is shown, so
///   nothing jumps.
/// - A session (from the controller's active output to its inactive one) fixes the effect and
///   blur. When it ends, the snapshot reads inactive and holds the state shown at that moment
///   (the surface's own end ramp takes it to 0), while the live state is free for the next one.
final class LidMotionModel: @unchecked Sendable {
    /// Progress at or below this is shown as nothing (and the visual state is `.clear`).
    static let epsilon = 0.0005

    private let lock = NSLock()
    private var estimator = LidAngleEstimator()
    private var engine = LidEngine()
    private var settings = LidSettings()
    private var live = false
    private var clear: (start: CFTimeInterval, from: LidVisualState)?
    private var session: (effect: LidEffect, blur: Bool)?
    /// The last ended session: its effect, blur and the state it ended on.
    private var ended: (effect: LidEffect, blur: Bool, state: LidVisualState)?

    init() {}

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
        live = frame.isMoving && engine.isEngaged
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
        let stateAt: @Sendable (CFTimeInterval) -> LidVisualState = { [weak self] t in
            self?.sessionVisual(at: t) ?? .clear
        }
        if let session {
            return LidMotionSnapshot(effect: session.effect, stateAt: stateAt, blur: session.blur, active: true)
        }
        return LidMotionSnapshot(effect: ended?.effect ?? fallbackEffect, stateAt: stateAt,
                                 blur: ended?.blur ?? fallbackBlur, active: false)
    }

    // MARK: - Private

    /// Live during a session, else the last ended session's held state (or nothing): progress and
    /// defocus together, under one lock.
    private func sessionVisual(at t: CFTimeInterval) -> LidVisualState {
        lock.lock()
        defer { lock.unlock() }
        if session != nil { return visualLocked(at: t) }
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
            // Ghost's plane (tilt with its reference) comes as a pair from whichever shows more.
            if easing.progress > state.progress {
                state.tilt = easing.tilt
                state.referenceAngle = easing.referenceAngle
            }
            state.progress = max(state.progress, easing.progress)
            state.defocus = max(state.defocus, easing.defocus)
        }
        return state.progress > Self.epsilon ? state : .clear
    }
}
