import Foundation
import TesseractCore

/// What the lid effect should show right now.
public struct LidOutput: Equatable {
    /// Smoothed fold progress, 0 (open, nothing shown) to 1 (fully folded).
    public var progress: Double
    /// The effective mode (full desktop falls back to wallpaper-only without Screen Recording).
    public var mode: LidMode
    /// True while there is something to show below the threshold: progress above zero, or the lid
    /// moving with a target above zero. Screen capture runs only while this is true.
    public var active: Bool

    public init(progress: Double, mode: LidMode, active: Bool) {
        self.progress = progress
        self.mode = mode
        self.active = active
    }
}

/// Drives the lid effect: sensor readings go through `LidPollingPolicy` (sensor rate) and
/// `LidEngine` (target); a 60 Hz main-thread animation timer smooths progress toward the target
/// and emits `onOutput`, but only while progress differs from the target or the lid is moving
/// below the threshold. When the timer stops it emits one final output, then nothing until the
/// state changes. Disabled means no sensor, no timers.
@MainActor
public final class LidController {
    /// Emitted on every animation tick, once when the animation settles, and once (progress 0,
    /// inactive) on disable or `stop()` if the last output emitted was active.
    public var onOutput: ((LidOutput) -> Void)?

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

    /// True if this Mac has a working lid-angle sensor (probed once per process).
    public var isSensorAvailable: Bool { LidSensor.isAvailable() }

    private static let idleFrame = LidFrame(target: 0, isMoving: false, isCleared: false)
    private static let tickInterval: DispatchTimeInterval = .nanoseconds(1_000_000_000 / 60)

    private var settings = LidSettings()
    private var mode: LidMode = .wallpaperOnly
    private var policy = LidPollingPolicy()
    private var engine = LidEngine()

    private var sensor: LidSensor?
    private var sensorRunning = false

    private var lastEmitted: LidOutput?
    private var animationTimer: DispatchSourceTimer?
    private var lastTick: TimeInterval = 0

    private var demoTimer: DispatchSourceTimer?
    private var demoStart: TimeInterval = 0
    private var demoDuration: TimeInterval = 3

    public init() {}

    // MARK: - Public API

    /// Applies new settings. Enabled starts the sensor at 4 Hz (if present); disabled stops the
    /// sensor and every timer and, if the last emitted output was active, emits one final
    /// `LidOutput(progress: 0, active: false)`. During a demo the settings are stored and take
    /// effect when the demo ends.
    public func apply(_ settings: LidSettings, screenCaptureAllowed: Bool) {
        let oldMode = mode
        self.settings = settings
        mode = LidModeResolver.effectiveMode(requested: settings.mode, screenCaptureAllowed: screenCaptureAllowed)
        if demoTimer != nil { return }

        guard settings.enabled, isSensorAvailable else {
            shutDown()
            return
        }
        startSensorIfNeeded()
        if mode != oldMode, animationTimer == nil, currentOutput.active || progress > 0 {
            emit()
        }
    }

    /// Stops the sensor, the demo and every timer; resets the pipeline. Emits one final zero
    /// output if the last emitted output was active. A later `apply` starts it again.
    public func stop() {
        cancelDemoTimer()
        shutDown()
    }

    /// Plays a simulated sweep 120° → 20° (first 40 %), holds (20 %), then 20° → 120° (last 40 %).
    /// Ignores the sensor and the enabled flag; uses the current threshold, with a clear time of
    /// 5 s so the hold doesn't clear. `duration` is clamped to 1...20 s. Afterwards the controller
    /// returns to its previous state.
    public func runDemo(duration: TimeInterval = 3) {
        cancelDemoTimer()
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

    private func startSensorIfNeeded() {
        guard !sensorRunning else { return }
        let sensor = self.sensor ?? LidSensor()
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
        updateAnimation()
    }

    /// Stops the sensor and all timers, resets the pipeline, and emits one zero output if the last
    /// emitted output was active.
    private func shutDown() {
        stopSensor()
        stopAnimationTimer()
        policy = LidPollingPolicy()
        engine = LidEngine()
        frame = Self.idleFrame
        lastAngle = nil
        progress = 0
        if lastEmitted?.active == true { emit() }
    }

    // MARK: - Animation

    private var needsAnimation: Bool {
        abs(progress - frame.target) > 0.0001 || (frame.isMoving && frame.target > 0)
    }

    private var currentOutput: LidOutput {
        LidOutput(
            progress: progress,
            mode: mode,
            active: progress > 0.0005 || (frame.isMoving && frame.target > 0)
        )
    }

    /// Starts the animation timer when there is something to animate; stops it (with one final
    /// output) when there isn't.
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
        }
    }

    private func tick() {
        let now = Self.now()
        let dt = min(max(now - lastTick, 0), 0.1)
        lastTick = now
        progress = LidMath.smooth(current: progress, target: frame.target, dt: dt)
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
        onOutput?(output)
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
        if settings.enabled, isSensorAvailable {
            startSensorIfNeeded()
            updateAnimation()
        } else {
            shutDown()
        }
    }

    private func cancelDemoTimer() {
        demoTimer?.cancel()
        demoTimer = nil
    }

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}
