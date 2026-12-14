import CoreGraphics
import Foundation
import LidRender
import os
import QuartzCore
import TesseractCore

/// The lid effect's state at one moment, as `onOutput` reports it.
public struct LidOutput: Equatable {
    /// Fold progress, 0 (open, nothing shown) to 1 (fully folded), when the output was made.
    /// It keeps changing between outputs: read it from `LidController.progress` or, per frame,
    /// from `motionSnapshot()`.
    public var progress: Double
    /// The effective mode (full desktop falls back to wallpaper-only without Screen Recording).
    public var mode: LidMode
    /// True while there is something to show below the start: progress above 0.0005, or the lid
    /// moving with a target above 0.0005 (one threshold for both). Screen capture runs only while
    /// this is true. Each lid session ends with exactly one inactive output (progress 0).
    public var active: Bool

    public init(progress: Double, mode: LidMode, active: Bool) {
        self.progress = progress
        self.mode = mode
        self.active = active
    }
}

/// Drives the lid effect, with no animation timer: sensor readings go through `LidPollingPolicy`
/// (sensor rate), `LidAngleEstimator` and `LidEngine` (target), all held in a lock-protected
/// `LidMotionModel`. A surface's display clock reads `motionSnapshot()` once per refresh, off the
/// main thread, with the progress evaluated at the frame's tick time (presentation time minus
/// the display lead).
///
/// The effect starts from the angle the lid last rested at (before its first rest: the first
/// reading, so nothing runs at launch, wake or after the demo), and only once the lid is
/// `LidEngine.activationDegrees` (2°) below it; with "Fixed starting angle", from the threshold.
///
/// `onOutput` fires only when the output turns active or inactive, or its mode changes while
/// active; it never fires per frame. Between readings nothing runs on main, except one one-shot
/// work item at the end of a clear (Mac Duo's 0.6 s eased return, after the lid has held still
/// for the clear time) that emits the session's inactive output. Disabled means no sensor, no
/// timer and no clock.
///
/// The sensor runs only while lid effects are on, the sensor exists and a built-in screen is
/// present: in clamshell mode (lid closed on an external display) nothing polls. The app calls
/// `screenParametersChanged()` when the screens change (which re-arms the sensor when the built-in
/// screen comes back) and `systemDidWake()` after sleep.
///
/// In full-desktop mode the controller also drives the desktop fold overlay: `begin` (with the
/// snapshot provider) when the output turns active, `end` when it turns inactive. The overlay
/// (stream, window and display clock) exists only during that span. The effect and the blur
/// setting are fixed when a session begins, so changing them mid-session applies from the next
/// lid session. If `begin` fails, the rest of that lid session is emitted as wallpaper-only and
/// `onCaptureFailure` explains why. If the overlay ends itself (its watchdog, screens asleep), the
/// next reading of a still-active session begins it again. Whenever the effective mode is full
/// desktop, the shaders are compiled ahead in the background.
@MainActor
public final class LidController {
    /// Emitted when the output turns active, when it turns inactive (progress 0, once per
    /// session, including on disable, `stop()` and wake), and when the mode of an active output
    /// changes. Full-desktop outputs are emitted too; the overlay is already driven by then, so
    /// they need no wallpaper effect (route by `output.mode`).
    public var onOutput: ((LidOutput) -> Void)?

    /// Called when the full-desktop effect could not start (or its stream stopped), with a short
    /// plain message for the user. The rest of that lid session falls back to wallpaper-only.
    public var onCaptureFailure: ((String) -> Void)?

    /// The `onCaptureFailure` message when Screen Recording is not granted.
    public static let screenRecordingMessage =
        "Whole-desktop effects need Screen Recording permission. Using wallpaper effects instead."
    /// The `onCaptureFailure` message for any other failure.
    public static let captureErrorMessage =
        "Whole-desktop effects couldn't start. Using wallpaper effects instead."

    /// The full-desktop overlay's state (idle if it was never used).
    public var desktopOverlayStatus: DesktopOverlayStatus { overlay?.status ?? .idle }

    /// The last sensor reading (nil before the first one, after a dropout, or while stopped).
    public private(set) var lastAngle: Double?
    /// The sensor polling rate in Hz: 0 (off), 4 (still) or 60 (moving).
    public private(set) var currentRate = 0
    /// The engine's latest frame.
    public private(set) var frame = LidController.idleFrame

    /// The engine's latest target progress.
    public var target: Double { frame.target }

    /// The progress shown now (0 while no session is active). For the UI, diagnostics and tests;
    /// drawing reads `motionSnapshot()` at each frame's tick time instead.
    public var progress: Double {
        lastEmitted?.active == true ? model.visual(at: Self.now()).progress : 0
    }

    /// What a lid surface draws, read once per display refresh on its clock thread: the session's
    /// effect and blur, whether a session is active, and the progress and defocus together at any
    /// time (`stateAt`, one lock; the surface asks for each frame's tick time).
    public nonisolated func motionSnapshot() -> LidMotionSnapshot { model.snapshot() }

    /// True if this Mac has a working lid-angle sensor; probes on first use (a one-shot open and
    /// close). A positive probe is cached for the process; a negative one is probed again by
    /// `refreshSensorAvailability()` and `screenParametersChanged()` while a built-in screen is
    /// present, whether or not lid effects are on.
    public var isSensorAvailable: Bool { probeSensor(reprobe: false) }

    /// The sensor answer as far as it is known, without probing in clamshell mode: with a built-in
    /// screen present this is `isSensorAvailable`; without one it is the last answer seen, or nil
    /// (unknown) if the sensor was never probed. Use this, not `isSensorAvailable`, to decide what
    /// the UI shows.
    public var knownSensorAvailability: Bool? {
        builtInScreenPresent() ? isSensorAvailable : lastSensorAnswer
    }

    /// Called when a probe's answer differs from the last one, including the first answer and a
    /// re-probe deferred by the one-per-second limit.
    public var onSensorAvailabilityChange: ((Bool) -> Void)?

    private static let idleFrame = LidFrame(target: 0, isMoving: false, isCleared: false)
    /// Progress at or below this counts as nothing shown, so a session ends with exactly one
    /// inactive output.
    static let activeEpsilon = LidMotionModel.epsilon
    /// The demo's synthetic sensor runs at the sensor's moving rate.
    private static let demoInterval: DispatchTimeInterval = .nanoseconds(1_000_000_000 / 60)

    private nonisolated let model = LidMotionModel()
    private var settings = LidSettings()
    private var mode: LidMode = .wallpaperOnly
    private var policy = LidPollingPolicy()

    private var sensor: LidSensor?
    private var sensorRunning = false

    private var lastEmitted: LidOutput?
    /// Re-evaluates when a clear has finished (one-shot, only while a clear runs).
    private var clearCheck: DispatchWorkItem?

    private var demoTimer: DispatchSourceTimer?
    private var demoStart: TimeInterval = 0
    private var demoDuration: TimeInterval = 3
    /// `runDemo(mode:effect:)` overrides, kept until the demo's effect has settled.
    private var demoMode: LidMode?
    private var demoEffect: LidEffect?

    private static let log = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "lid")
    /// Creates the full-desktop overlay on first use (tests inject a fake).
    var makeOverlay: () -> DesktopFoldOverlayDriving = { DesktopFoldOverlay() }
    /// Whether a built-in screen is present (`NSScreen.screens`); false in clamshell mode. Tests
    /// inject their own.
    var builtInScreenPresent: () -> Bool = { FoldOverlayWindow.builtInScreen() != nil }
    /// Whether the window server still has the built-in display active. Read only to tell a
    /// capture failure caused by the display going away (benign) from a real one; it can change a
    /// moment before `NSScreen.screens` does. Tests inject their own.
    var builtInDisplayActive: () -> Bool = { LidController.windowServerHasActiveBuiltInDisplay() }
    /// The sensor probe: `true` re-probes a negative answer (tests inject their own).
    var sensorAvailability: (_ reprobe: Bool) -> Bool = { $0 ? LidSensor.reprobe() : LidSensor.isAvailable() }
    /// At most one re-probe per this many seconds; a request within it is deferred to its end
    /// (one pending at most), so a burst of screen changes probes once now and once after it.
    var reprobeInterval: TimeInterval = 1
    /// The clock the re-probe limit reads (tests inject their own).
    var reprobeClock: () -> TimeInterval = { LidController.now() }
    /// Runs a deferred re-probe after `delay` seconds on the main queue (tests inject their own,
    /// to run it when they choose).
    var scheduleReprobe: (_ delay: TimeInterval, _ work: DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    /// The last probe answer (nil before the first probe).
    private var lastSensorAnswer: Bool?
    private var lastReprobe: TimeInterval?
    private var deferredReprobe: DispatchWorkItem?
    /// Creates the sensor on first use (tests inject one with a fake reader).
    var makeSensor: () -> LidSensor = { LidSensor() }
    private var overlay: DesktopFoldOverlayDriving?
    /// True from the first active full-desktop output until the output turns inactive (or leaves
    /// full-desktop mode).
    private var overlayWanted = false
    /// True while `begin` runs; duplicate begins are ignored and `end` waits for it.
    private var overlayStarting = false
    /// `begin` failed during this lid session: emit wallpaper-only until the output turns inactive.
    private var captureFailedThisSession = false

    public init() {}

    /// For tests: a demo timer or a clear check is pending (nothing else on main ever is).
    var hasScheduledWork: Bool { demoTimer != nil || clearCheck != nil }

    // MARK: - Public API

    /// Applies new settings. Enabled starts the sensor at 4 Hz (if the sensor exists and a
    /// built-in screen is present); disabled, or no built-in screen, stops the sensor and the
    /// clear check and, if the last emitted output was active, emits one final
    /// `LidOutput(progress: 0, active: false)`. During a demo the settings are stored and take
    /// effect when the demo ends. The effect and blur of a running session don't change.
    public func apply(_ settings: LidSettings, screenCaptureAllowed: Bool) {
        let oldMode = mode
        self.settings = settings
        mode = LidModeResolver.effectiveMode(requested: settings.mode, screenCaptureAllowed: screenCaptureAllowed)
        if demoTimer != nil { return }

        guard arm() else { return }
        if mode != oldMode, lastEmitted?.active == true { evaluate() }
    }

    /// The screens changed (`NSApplication.didChangeScreenParametersNotification`): stops the
    /// sensor when the built-in screen is gone (clamshell mode), and starts it again when it is
    /// back and lid effects are on. With a built-in screen present, a sensor that wasn't found is
    /// probed again even with lid effects off (at most once a second).
    public func screenParametersChanged() {
        reevaluate(reprobe: true)
    }

    /// Probes the sensor again if it wasn't found before and a built-in screen is present (the Lid
    /// Effects page calls this when it opens), then re-arms. A one-shot open and close, at most
    /// once a second; nothing polls.
    public func refreshSensorAvailability() {
        reevaluate(reprobe: true)
    }

    /// The Mac woke from sleep: resets the motion and the polling policy, reopens the sensor (if
    /// lid effects are on and a built-in screen is present) and, if a session was showing, ends it
    /// at progress 0 at once, so nothing shows a fold left over from before the sleep. A running
    /// demo finishes by itself.
    public func systemDidWake() {
        guard demoTimer == nil else { return }
        stopSensor()
        cancelClearCheck()
        model.reset()
        resetPipeline()
        if lastEmitted?.active == true { emitInactive() }
        arm()
    }

    /// Stops the sensor, the demo and the clear check; resets the pipeline. Emits one final zero
    /// output if the last emitted output was active. A later `apply` starts it again.
    public func stop() {
        cancelDemoTimer()
        cancelDeferredReprobe()
        shutDown()
        clearDemoOverrides()
        endOverlay()
    }

    /// Plays a simulated sweep 120° → 20° (first 40 %), holds (20 %), then 20° → 120° (last 40 %).
    /// The angles are rounded to whole degrees, like the sensor's, and go through the same
    /// estimator and engine at 60 Hz. Ignores the sensor and the enabled flag; uses the current
    /// threshold (no resting angle), with a clear time of 5 s so the hold doesn't clear.
    /// `duration` is clamped to 1...20 s. Afterwards the controller returns to its previous state.
    ///
    /// `mode` overrides the effective mode for the demo (the caller must have checked Screen
    /// Recording before passing `.fullDesktop`); `effect` overrides the effect. Both last until
    /// the demo's effect has settled. Nil keeps the applied settings.
    public func runDemo(duration: TimeInterval = 3, mode: LidMode? = nil, effect: LidEffect? = nil) {
        cancelDemoTimer()
        demoMode = mode
        demoEffect = effect
        if mode == .fullDesktop { overlayInstance().warmUp() }
        stopSensor()
        cancelClearCheck()
        policy = LidPollingPolicy()
        model.reset()
        lastAngle = nil
        demoStart = Self.now()
        demoDuration = min(max(duration, 1), 20)

        let source = DispatchSource.makeTimerSource(queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.demoTick() }
        }
        source.schedule(deadline: .now(), repeating: Self.demoInterval, leeway: .milliseconds(2))
        demoTimer = source
        source.resume()
    }

    // MARK: - Sensor pipeline

    /// True when the sensor should run: lid effects on, a built-in screen present (checked before
    /// the sensor, so clamshell mode never even probes) and a sensor found.
    private var sensorWanted: Bool {
        settings.enabled && builtInScreenPresent() && isSensorAvailable
    }

    /// Starts the sensor (and warms the shader in full-desktop mode) if it is wanted; otherwise
    /// shuts everything down. Returns whether it is armed.
    @discardableResult
    private func arm() -> Bool {
        guard sensorWanted else {
            shutDown()
            return false
        }
        startSensorIfNeeded()
        if mode == .fullDesktop { overlayInstance().warmUp() }
        return true
    }

    private func reevaluate(reprobe: Bool) {
        if reprobe { reprobeSensorIfDue() }
        // A demo re-arms from the current screens when it finishes.
        guard demoTimer == nil else { return }
        arm()
    }

    /// Probes the sensor once more if it wasn't found and a built-in screen is present (never in
    /// clamshell mode), whether or not lid effects are on. At most once per `reprobeInterval`: a
    /// request inside it is deferred to its end.
    private func reprobeSensorIfDue() {
        guard lastSensorAnswer != true, builtInScreenPresent() else { return }
        let now = reprobeClock()
        if let last = lastReprobe, now - last < reprobeInterval {
            guard deferredReprobe == nil else { return }
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.deferredReprobe = nil
                    self.reevaluate(reprobe: true)
                }
            }
            deferredReprobe = item
            scheduleReprobe(reprobeInterval - (now - last), item)
            return
        }
        cancelDeferredReprobe()
        lastReprobe = now
        probeSensor(reprobe: true)
    }

    private func cancelDeferredReprobe() {
        deferredReprobe?.cancel()
        deferredReprobe = nil
    }

    /// Every probe goes through here, so the last answer is known and changes are reported.
    @discardableResult
    private func probeSensor(reprobe: Bool) -> Bool {
        let found = sensorAvailability(reprobe)
        if found != lastSensorAnswer {
            lastSensorAnswer = found
            onSensorAvailabilityChange?(found)
        }
        return found
    }

    private func startSensorIfNeeded() {
        guard !sensorRunning else { return }
        let sensor = self.sensor ?? makeSensor()
        self.sensor = sensor
        sensor.onReading = { [weak self] angle in
            MainActor.assumeIsolated { self?.handle(angle) }
        }
        policy = LidPollingPolicy()
        currentRate = policy.rate(angle: nil, at: Self.now(), enabled: true)
        sensorRunning = true
        sensor.start(hz: currentRate)
    }

    private func stopSensor() {
        sensor?.stop()
        sensorRunning = false
        currentRate = 0
    }

    private func handle(_ angle: Double?) {
        guard sensorRunning, demoTimer == nil else { return }
        let now = Self.now()
        lastAngle = angle
        // A nil reading means the sensor stopped answering (it is backing off), so drop to 4 Hz.
        let policyRate = policy.rate(angle: angle, at: now, enabled: settings.enabled)
        let rate = angle == nil ? 4 : policyRate
        if rate != currentRate {
            currentRate = rate
            sensor?.setRate(rate)
        }
        frame = model.ingest(angle, at: now, settings: settings)
        evaluate()
    }

    /// Stops the sensor and the clear check, ends a showing session (one zero output) and resets
    /// the pipeline. The ended session's snapshot holds what it showed, so a Whole-desktop overlay
    /// still clears smoothly (its surface ramps to 0 by itself).
    private func shutDown() {
        stopSensor()
        cancelClearCheck()
        if lastEmitted?.active == true { emitInactive() }
        model.reset()
        resetPipeline()
        endOverlay()
    }

    private func resetPipeline() {
        policy = LidPollingPolicy()
        frame = Self.idleFrame
        lastAngle = nil
    }

    // MARK: - Outputs

    /// The mode outputs carry: the demo override or the applied mode, with full desktop falling
    /// back to wallpaper-only for the rest of a lid session whose capture failed.
    private var outputMode: LidMode {
        let requested = demoMode ?? mode
        return requested == .fullDesktop && captureFailedThisSession ? .wallpaperOnly : requested
    }

    /// The effect a session beginning now uses.
    private var sessionEffect: LidEffect { demoEffect ?? settings.effect }

    private func currentOutput(at now: TimeInterval) -> LidOutput {
        let p = model.visual(at: now).progress
        let active = p > Self.activeEpsilon || (frame.isMoving && frame.target > Self.activeEpsilon)
        return LidOutput(progress: active ? p : 0, mode: outputMode, active: active)
    }

    /// After a reading (or a clear ending, or a mode change): begins or ends the session on a
    /// transition (emitting once), emits a mode change of an active output, makes sure the overlay
    /// matches, and arranges the one-shot check at the end of a running clear.
    private func evaluate() {
        let now = Self.now()
        let output = currentOutput(at: now)
        let previous = lastEmitted
        if output.active, previous?.active != true {
            // A session begins: its effect and blur are fixed until it ends.
            model.beginSession(effect: sessionEffect, blur: settings.blur)
            emit(output)
        } else if !output.active, previous?.active == true {
            emitInactive()
        } else if output.active, output.mode != previous?.mode {
            emit(output)
        } else {
            // No transition: only make sure the overlay is (still) there, e.g. after it ended
            // itself mid-session.
            driveOverlay(with: previous ?? output)
        }
        scheduleClearCheck(now: now)
    }

    private func emit(_ output: LidOutput) {
        lastEmitted = output
        driveOverlay(with: output)
        onOutput?(output)
    }

    /// The session is over: one inactive output at progress 0; the next session tries full
    /// desktop again.
    private func emitInactive() {
        cancelClearCheck()
        model.endSession(at: Self.now())
        let output = LidOutput(progress: 0, mode: outputMode, active: false)
        emit(output)
        captureFailedThisSession = false
        if demoTimer == nil { clearDemoOverrides() }
    }

    /// While a session shows a clear, re-evaluates once when it has eased to 0 (readings may be
    /// 250 ms apart, or stopped). Never a repeating timer.
    private func scheduleClearCheck(now: TimeInterval) {
        guard lastEmitted?.active == true, let end = model.clearEnd, end > now else {
            cancelClearCheck()
            return
        }
        guard clearCheck == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.clearCheck = nil
                self.evaluate()
            }
        }
        clearCheck = item
        // A frame past the end, so the clear reads exactly 0.
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, end - now) + 0.02, execute: item)
    }

    private func cancelClearCheck() {
        clearCheck?.cancel()
        clearCheck = nil
    }

    // MARK: - Full-desktop overlay

    private func driveOverlay(with output: LidOutput) {
        if output.mode == .fullDesktop && output.active {
            if !overlayWanted {
                overlayWanted = true
                beginOverlay()
            }
        } else {
            endOverlay()
        }
    }

    /// The overlay, created (with its callbacks) on first use.
    private func overlayInstance() -> DesktopFoldOverlayDriving {
        if let overlay { return overlay }
        let overlay = makeOverlay()
        overlay.onFailure = { [weak self] error in self?.captureFailed(error) }
        overlay.onEnded = { [weak self] in self?.overlayEndedBySelf() }
        self.overlay = overlay
        return overlay
    }

    /// The overlay ended itself (watchdog, screens asleep): the next reading of a session that is
    /// still active begins it again.
    private func overlayEndedBySelf() {
        guard !overlayStarting else { return }
        overlayWanted = false
    }

    private func beginOverlay() {
        guard !overlayStarting else { return }
        let overlay = overlayInstance()
        overlayStarting = true
        let model = self.model
        Task { @MainActor [weak self] in
            do {
                try await overlay.begin(motion: { model.snapshot() })
                guard let self else {
                    overlay.end()
                    return
                }
                self.overlayStarting = false
                if !self.overlayWanted { overlay.end() }
            } catch {
                self?.overlayStarting = false
                self?.captureFailed(error)
            }
        }
    }

    /// Ends the overlay if it is wanted; a `begin` still running ends it when it finishes.
    private func endOverlay() {
        guard overlayWanted else { return }
        overlayWanted = false
        if !overlayStarting { overlay?.end() }
    }

    /// `begin` threw or the stream stopped: log once, fall back to wallpaper-only for the rest of
    /// this lid session (if it is still going), and tell the app. If the built-in screen is gone
    /// (lid closed on an external display, or opened before the display is back), that is no
    /// failure: the session ends quietly, with no `onCaptureFailure`.
    private func captureFailed(_ error: Error) {
        if overlayWanted {
            overlayWanted = false
            captureFailedThisSession = true
            if let last = lastEmitted, last.active { emit(LidOutput(progress: progress, mode: outputMode, active: true)) }
        }
        if Self.isNoBuiltInScreen(error) || !builtInScreenPresent() || !builtInDisplayActive() {
            Self.log.log("full-desktop lid effect ended: the built-in screen is gone (\(String(describing: error), privacy: .public))")
            return
        }
        let denied: Bool
        if case DesktopFoldError.permissionDenied = error { denied = true } else { denied = !CGPreflightScreenCaptureAccess() }
        Self.log.error("full-desktop lid effect failed: \(String(describing: error), privacy: .public)")
        onCaptureFailure?(denied ? Self.screenRecordingMessage : Self.captureErrorMessage)
    }

    private static func isNoBuiltInScreen(_ error: Error) -> Bool {
        if case DesktopFoldError.noBuiltInScreen = error { return true }
        return false
    }

    /// True if the window server's active display list holds a built-in display.
    static func windowServerHasActiveBuiltInDisplay() -> Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return false }
        return ids.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) != 0 }
    }

    private func clearDemoOverrides() {
        demoMode = nil
        demoEffect = nil
    }

    // MARK: - Demo

    private func demoTick() {
        let now = Self.now()
        let t = (now - demoStart) / demoDuration
        guard t < 1 else {
            finishDemo()
            return
        }
        var demoSettings = settings
        demoSettings.clearSeconds = 5
        demoSettings.useFixedStart = true
        frame = model.ingest(Self.demoAngle(at: t).rounded(), at: now, settings: demoSettings)
        evaluate()
    }

    /// 120° → 20° over [0, 0.4), hold 20° over [0.4, 0.6), 20° → 120° over [0.6, 1].
    private static func demoAngle(at t: Double) -> Double {
        let high = 120.0, low = 20.0
        switch t {
        case ..<0.4: return high + (low - high) * (t / 0.4)
        case ..<0.6: return low
        default: return low + (high - low) * min(1, (t - 0.6) / 0.4)
        }
    }

    /// The sweep is over: whatever still shows eases out, then the sensor takes over again.
    private func finishDemo() {
        cancelDemoTimer()
        let now = Self.now()
        model.closeGate(at: now)
        policy = LidPollingPolicy()
        frame = Self.idleFrame
        if sensorWanted {
            startSensorIfNeeded()
            if mode == .fullDesktop { overlayInstance().warmUp() }
        } else {
            stopSensor()
        }
        evaluate()
        // Already settled (nothing left to end with an inactive output): drop the overrides now.
        if lastEmitted?.active != true { clearDemoOverrides() }
    }

    private func cancelDemoTimer() {
        demoTimer?.cancel()
        demoTimer = nil
    }

    /// The `CACurrentMediaTime` base, so readings and presentation times share one clock.
    private static func now() -> TimeInterval {
        CACurrentMediaTime()
    }
}
