import CoreGraphics
import Foundation
import os
import TesseractCore

/// What the lid effect should show right now.
public struct LidOutput: Equatable {
    /// Smoothed fold progress, 0 (open, nothing shown) to 1 (fully folded).
    public var progress: Double
    /// The effective mode (full desktop falls back to wallpaper-only without Screen Recording).
    public var mode: LidMode
    /// True while there is something to show below the threshold: progress above 0.0005, or the
    /// lid moving with a target above 0.0005 (one threshold for both: smaller progress with nothing
    /// left to animate toward is snapped to 0, and a smaller target counts as 0). Screen capture
    /// runs only while this is true. Each lid session ends with exactly one inactive output.
    public var active: Bool

    public init(progress: Double, mode: LidMode, active: Bool) {
        self.progress = progress
        self.mode = mode
        self.active = active
    }
}

/// Drives the lid effect: sensor readings go through `LidPollingPolicy` (sensor rate) and
/// `LidEngine` (target); a 60 Hz main-thread animation timer smooths progress toward the target
/// and emits `onOutput`, but only while progress differs from the target (a lid held still below
/// the threshold ticks nothing). When the timer stops it emits one final output; with the timer
/// stopped, an output is emitted only when it changes while active (e.g. the lid starts moving
/// below the threshold). Disabled means no sensor, no timers.
///
/// The sensor runs only while lid effects are on, the sensor exists and a built-in screen is
/// present: in clamshell mode (lid closed on an external display) nothing polls. The app calls
/// `screenParametersChanged()` when the screens change (which re-arms the sensor when the built-in
/// screen comes back) and `systemDidWake()` after sleep.
///
/// In full-desktop mode the controller also drives the desktop fold overlay: `begin` when the
/// output turns active, `update` on every output after that, `end` when it turns inactive. The
/// overlay (stream and window) exists only during that span. The full-desktop preset and the blur
/// setting are read at `begin`, so changing them mid-session applies from the next lid session.
/// If `begin` fails, the rest of that lid session is emitted as wallpaper-only and
/// `onCaptureFailure` explains why. If the overlay ends itself (watchdog, screens asleep), the next
/// active output begins it again. While the lid moves with something to show but no output
/// changes (e.g. within 0-5 degrees, where progress is already 1), each sensor reading sends the
/// overlay an `update` with the same progress: no redraw, but it keeps the watchdog from ending a
/// live effect. Whenever the effective mode is full desktop, the shader is compiled ahead in the
/// background.
@MainActor
public final class LidController {
    /// Emitted on every animation tick, once when the animation settles, and once (progress 0,
    /// inactive) on disable or `stop()` if the last output emitted was active. Full-desktop
    /// outputs are emitted too; the overlay is already driven by then, so they need no wallpaper
    /// effect (route by `output.mode`).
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
    /// The smoothed progress last emitted (or about to be).
    public private(set) var progress: Double = 0
    /// The engine's latest frame.
    public private(set) var frame = LidController.idleFrame

    /// The engine's latest target progress.
    public var target: Double { frame.target }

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
    /// Progress at or below this counts as nothing shown: with nothing left to animate toward, it
    /// is snapped to 0, so a session ends with exactly one inactive output.
    static let activeEpsilon = 0.0005
    private static let tickInterval: DispatchTimeInterval = .nanoseconds(1_000_000_000 / 60)

    private var settings = LidSettings()
    private var mode: LidMode = .wallpaperOnly
    private var policy = LidPollingPolicy()
    private var engine = LidEngine()

    private var sensor: LidSensor?
    private var sensorRunning = false

    private var lastEmitted: LidOutput?
    /// Bumped by every `emit()`.
    private var emitCount = 0
    private var animationTimer: DispatchSourceTimer?
    private var lastTick: TimeInterval = 0

    private var demoTimer: DispatchSourceTimer?
    private var demoStart: TimeInterval = 0
    private var demoDuration: TimeInterval = 3
    /// `runDemo(mode:desktopPreset:)` overrides, kept until the demo's effect has settled.
    private var demoMode: LidMode?
    private var demoDesktopPreset: DesktopLidPreset?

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

    // MARK: - Public API

    /// Applies new settings. Enabled starts the sensor at 4 Hz (if the sensor exists and a
    /// built-in screen is present); disabled, or no built-in screen, stops the sensor and every
    /// timer and, if the last emitted output was active, emits one final
    /// `LidOutput(progress: 0, active: false)`. During a demo the settings are stored and take
    /// effect when the demo ends.
    public func apply(_ settings: LidSettings, screenCaptureAllowed: Bool) {
        let oldMode = mode
        self.settings = settings
        mode = LidModeResolver.effectiveMode(requested: settings.mode, screenCaptureAllowed: screenCaptureAllowed)
        if demoTimer != nil { return }

        guard arm() else { return }
        if mode != oldMode, animationTimer == nil, currentOutput.active || progress > 0 {
            emit()
        }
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

    /// The Mac woke from sleep: resets the engine and the polling policy, reopens the sensor (if
    /// lid effects are on and a built-in screen is present) and emits progress 0, so nothing shows
    /// a fold left over from before the sleep. A running demo finishes by itself.
    public func systemDidWake() {
        guard demoTimer == nil else { return }
        stopSensor()
        stopAnimationTimer()
        resetPipeline()
        emit()
        arm()
    }

    /// Stops the sensor, the demo and every timer; resets the pipeline. Emits one final zero
    /// output if the last emitted output was active. A later `apply` starts it again.
    public func stop() {
        cancelDemoTimer()
        cancelDeferredReprobe()
        shutDown()
        clearDemoOverrides()
        endOverlay()
    }

    /// Plays a simulated sweep 120° → 20° (first 40 %), holds (20 %), then 20° → 120° (last 40 %).
    /// Ignores the sensor and the enabled flag; uses the current threshold, with a clear time of
    /// 5 s so the hold doesn't clear. `duration` is clamped to 1...20 s. Afterwards the controller
    /// returns to its previous state.
    ///
    /// `mode` overrides the effective mode for the demo (the caller must have checked Screen
    /// Recording before passing `.fullDesktop`); `desktopPreset` overrides the full-desktop preset.
    /// Both last until the demo's effect has settled. Nil keeps the applied settings.
    public func runDemo(duration: TimeInterval = 3, mode: LidMode? = nil, desktopPreset: DesktopLidPreset? = nil) {
        cancelDemoTimer()
        demoMode = mode
        demoDesktopPreset = desktopPreset
        if mode == .fullDesktop { overlayInstance().warmUp() }
        stopSensor()
        policy = LidPollingPolicy()
        engine = LidEngine()
        lastAngle = nil
        demoStart = Self.now()
        demoDuration = min(max(duration, 1), 20)

        let source = DispatchSource.makeTimerSource(queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.demoTick() }
        }
        source.schedule(deadline: .now(), repeating: Self.tickInterval, leeway: .milliseconds(2))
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
        let now = Self.now()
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
            DispatchQueue.main.asyncAfter(deadline: .now() + (reprobeInterval - (now - last)), execute: item)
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
        frame = engine.observe(angle: angle, at: now, settings: settings)
        let emitted = emitCount
        updateAnimation()
        keepOverlayAlive(emittedSince: emitted)
    }

    /// The lid moves with something to show, but this reading emitted nothing (and no animation
    /// tick will): send the overlay the same progress again. It skips the redraw (unchanged
    /// uniforms) but counts as an update for its watchdog, so a lid moving where the progress is
    /// flat (0-5 degrees) isn't torn down.
    private func keepOverlayAlive(emittedSince emitted: Int) {
        guard overlayWanted, emitCount == emitted, animationTimer == nil,
              frame.isMoving, frame.target > Self.activeEpsilon else { return }
        overlay?.update(progress: progress)
    }

    /// Stops the sensor and all timers, resets the pipeline, and emits one zero output if the last
    /// emitted output was active.
    private func shutDown() {
        stopSensor()
        stopAnimationTimer()
        resetPipeline()
        if lastEmitted?.active == true { emit() }
        endOverlay()
    }

    private func resetPipeline() {
        policy = LidPollingPolicy()
        engine = LidEngine()
        frame = Self.idleFrame
        lastAngle = nil
        progress = 0
    }

    // MARK: - Animation

    /// The target the animation heads for: a target at or below `activeEpsilon` counts as 0.
    private var animationTarget: Double {
        frame.target > Self.activeEpsilon ? frame.target : 0
    }

    /// Only a gap between progress and target needs the 60 Hz timer; a lid held still below the
    /// threshold (moving per the engine, but with progress already at the target) needs none.
    private var needsAnimation: Bool {
        abs(progress - animationTarget) > 0.0001
    }

    /// For tests: the 60 Hz animation timer is running.
    var isAnimating: Bool { animationTimer != nil }

    /// The mode outputs carry: the demo override or the applied mode, with full desktop falling
    /// back to wallpaper-only for the rest of a lid session whose capture failed.
    private var outputMode: LidMode {
        let requested = demoMode ?? mode
        return requested == .fullDesktop && captureFailedThisSession ? .wallpaperOnly : requested
    }

    private var desktopPreset: DesktopLidPreset { demoDesktopPreset ?? settings.desktopPreset }

    private var currentOutput: LidOutput {
        LidOutput(
            progress: progress,
            mode: outputMode,
            active: progress > Self.activeEpsilon || (frame.isMoving && frame.target > Self.activeEpsilon)
        )
    }

    /// Starts the animation timer when there is something to animate; stops it (with one final
    /// output) when there isn't. With the timer stopped, emits only an output that changed while
    /// active (or that turns inactive), so a still lid emits nothing.
    private func updateAnimation() {
        if needsAnimation {
            guard animationTimer == nil else { return }
            lastTick = Self.now()
            let source = DispatchSource.makeTimerSource(queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.tick() }
            }
            source.schedule(deadline: .now() + Self.tickInterval, repeating: Self.tickInterval, leeway: .milliseconds(2))
            animationTimer = source
            source.resume()
        } else if animationTimer != nil {
            stopAnimationTimer()
            emit()
        } else {
            let output = currentOutput
            let previous = lastEmitted ?? LidOutput(progress: 0, mode: output.mode, active: false)
            if output != previous, output.active || previous.active { emit() }
        }
    }

    private func tick() {
        let now = Self.now()
        let dt = min(max(now - lastTick, 0), 0.1)
        lastTick = now
        let target = animationTarget
        progress = LidMath.smooth(current: progress, target: target, dt: dt)
        if target == 0, progress <= Self.activeEpsilon { progress = 0 }
        if !needsAnimation { stopAnimationTimer() }
        // While running this is the per-tick output; on the last tick it is the final one.
        emit()
    }

    private func stopAnimationTimer() {
        animationTimer?.cancel()
        animationTimer = nil
    }

    private func emit() {
        let output = currentOutput
        lastEmitted = output
        emitCount &+= 1
        driveOverlay(with: output)
        onOutput?(output)
        if !output.active {
            // The lid session is over: the next one tries full desktop again.
            captureFailedThisSession = false
            if demoTimer == nil { clearDemoOverrides() }
        }
    }

    // MARK: - Full-desktop overlay

    private func driveOverlay(with output: LidOutput) {
        if output.mode == .fullDesktop && output.active {
            if overlayWanted {
                overlay?.update(progress: output.progress)
            } else {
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

    /// The overlay ended itself (watchdog, screens asleep): the next active output begins again.
    private func overlayEndedBySelf() {
        guard !overlayStarting else { return }
        overlayWanted = false
    }

    private func beginOverlay() {
        guard !overlayStarting else { return }
        let overlay = overlayInstance()
        overlayStarting = true
        let preset = desktopPreset
        let blur = settings.blur
        Task { @MainActor [weak self] in
            do {
                try await overlay.begin(preset: preset, blur: blur)
                guard let self else {
                    overlay.end()
                    return
                }
                self.overlayStarting = false
                if self.overlayWanted {
                    overlay.update(progress: self.progress)
                } else {
                    overlay.end()
                }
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
            if lastEmitted?.active == true { emit() }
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
        demoDesktopPreset = nil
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
        frame = engine.observe(angle: Self.demoAngle(at: t), at: now, settings: demoSettings)
        updateAnimation()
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

    private func finishDemo() {
        cancelDemoTimer()
        policy = LidPollingPolicy()
        engine = LidEngine()
        frame = Self.idleFrame
        if sensorWanted {
            startSensorIfNeeded()
            if mode == .fullDesktop { overlayInstance().warmUp() }
            updateAnimation()
        } else {
            shutDown()
        }
        // Already settled (no animation left to emit an inactive output): drop the overrides now.
        if animationTimer == nil, lastEmitted?.active != true { clearDemoOverrides() }
    }

    private func cancelDemoTimer() {
        demoTimer?.cancel()
        demoTimer = nil
    }

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}
