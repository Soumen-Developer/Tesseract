import AppKit
import CoreGraphics
import LidRender
import Metal
import os
import QuartzCore
import TesseractCore

/// What the full-desktop overlay is doing, for diagnostics (`--lid-demo … --lid-demo-mode desktop`).
public struct DesktopOverlayStatus: Equatable {
    /// The overlay window is on screen.
    public var windowVisible: Bool
    /// The overlay window's level (`NSWindow.Level.rawValue`), or nil without a window.
    public var windowLevel: Int?
    /// A ScreenCaptureKit stream is running or still stopping.
    public var streamRunning: Bool
    /// Frames received from the current stream (0 after `end`).
    public var framesReceived: Int
    /// The surface's display clock is running (from `begin` until its clear has ended).
    public var clockRunning: Bool
    /// Frames the current session drew and that reached the glass (0 after `end`).
    public var framesDrawn: Int
    public var framesPresented: Int

    public init(windowVisible: Bool, windowLevel: Int?, streamRunning: Bool, framesReceived: Int,
                clockRunning: Bool = false, framesDrawn: Int = 0, framesPresented: Int = 0) {
        self.windowVisible = windowVisible
        self.windowLevel = windowLevel
        self.streamRunning = streamRunning
        self.framesReceived = framesReceived
        self.clockRunning = clockRunning
        self.framesDrawn = framesDrawn
        self.framesPresented = framesPresented
    }

    public static let idle = DesktopOverlayStatus(windowVisible: false, windowLevel: nil, streamRunning: false, framesReceived: 0)
}

/// What `LidController` needs from the full-desktop overlay (a fake replaces it in tests).
@MainActor
protocol DesktopFoldOverlayDriving: AnyObject {
    /// Called on the main thread when a running overlay fails by itself (the stream stopped).
    var onFailure: ((Error) -> Void)? { get set }
    /// Called on the main thread when the overlay ended by itself (watchdog or screens asleep),
    /// after it is fully torn down. The controller begins it again while its session goes on.
    var onEnded: (() -> Void)? { get set }
    var status: DesktopOverlayStatus { get }
    /// Compiles the shaders in the background so the first `begin` doesn't stall the main thread.
    func warmUp()
    /// Shows the overlay and draws `motion`'s snapshots (effect, blur, progress at presentation
    /// time) once per display refresh, off the main thread, until `end`. `motion` is called on the
    /// display clock's thread. A `begin` on a running overlay only swaps `motion`.
    func begin(motion: @escaping @Sendable () -> LidMotionSnapshot) async throws
    func end()
}

/// What the overlay needs from the outside world, injectable so the state machine can be tested
/// without Screen Recording permission or a real stream.
@MainActor
struct DesktopFoldEnvironment {
    var screenCaptureAllowed: () -> Bool
    var builtInScreen: () -> (screen: NSScreen, displayID: CGDirectDisplayID)?
    /// A capture for one stream (it is also the session's frame source).
    var makeCapture: () -> DesktopCapturing
    /// A surface for one session (a fresh layer, so no earlier session's last frame can show).
    var makeSurface: (LidRenderer) -> LidSurface = { renderer in
        let surface = LidSurface(renderer: renderer)
        surface.perfLabel = "desktop"
        return surface
    }

    static var live: DesktopFoldEnvironment {
        DesktopFoldEnvironment(
            screenCaptureAllowed: { CGPreflightScreenCaptureAccess() },
            builtInScreen: { FoldOverlayWindow.builtInScreen() },
            makeCapture: { DesktopCapture() }
        )
    }
}

/// The full-desktop lid effect: a ScreenCaptureKit stream of the built-in display drawn by a
/// display-linked `LidSurface` into a click-through overlay window above everything on the
/// built-in screen. Nothing is drawn on the main thread: the surface's clock evaluates the
/// controller's motion snapshot at each frame's tick time (presentation time minus the display
/// lead) and takes the newest captured
/// frame from the capture's mailbox.
///
/// Lifecycle: `begin` shows the window (its layer is transparent until the first frame is drawn),
/// then starts the stream with only that window excluded, so Tesseract's live wallpaper is
/// captured, then starts the surface. `end` lets the surface clear (its progress ramps to 0, never
/// above the controller's), then orders the window out, releases it with the surface, and stops
/// the stream. A session that already reads p ≈ 0 when it ends (the usual case: the controller
/// ends it after its own eased clear) is torn down at once. Nothing exists between `end` and the
/// next `begin` except the renderer's compiled pipelines.
///
/// The window's alpha stays 1: the fade-in lives in the shader, whose output is premultiplied
/// with alpha `smoothstep(0, 0.05, p)`, drawn on the clock thread. Near rest the overlay is
/// (nearly) transparent and the real desktop shows through: the capture is half resolution and
/// sRGB, so it is not identical to the desktop, and showing it at p ≈ 0 would soften the screen
/// at every session's start. The surface's layer is non-opaque (`LidSurface`) for that, and
/// because the window must be on screen before the stream starts (the stream excludes it by
/// window ID) and before the first frame.
///
/// `end` also runs when the screens sleep, and from a watchdog that checks once a second
/// (`watchdogInterval`) that the display clock is ticking and the controller's snapshot is still
/// active: three checks in a row without a tick, or with an inactive snapshot, end the overlay,
/// so it can never get stuck on screen. The overlay is torn down at once when the built-in screen
/// goes away (clamshell). Those three report `onEnded` once torn down.
/// ScreenCaptureKit gets `beginTimeout` (3 s) to start the stream (and to finish stopping the
/// previous one); past that, `begin` tears down and throws `DesktopFoldError.timedOut`, so a hung
/// capture service never leaves an invisible window up.
/// A `begin` during the clear reuses the running stream, window and surface; a `begin` while the
/// previous stream is still stopping waits for it, so there are never two streams.
@MainActor
final class DesktopFoldOverlay: DesktopFoldOverlayDriving {
    private static let log = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "lid")
    /// The watchdog ends the overlay after this many checks in a row with a stalled clock or an
    /// inactive snapshot.
    static let watchdogChecks = 3
    /// A session whose last drawn progress is at most this is torn down at once by `end`.
    static let instantEndProgress = 0.001

    /// Seconds ScreenCaptureKit gets in `begin` (tests shorten it).
    var beginTimeout: TimeInterval = 3
    /// Seconds between watchdog checks (tests shorten it).
    var watchdogInterval: TimeInterval = 1
    /// For tests: the overlay window's alpha, or nil without a window.
    var windowAlpha: CGFloat? { window?.alphaValue }
    /// For tests: the current session's surface.
    var currentSurface: LidSurface? { surface }

    private enum Phase { case idle, starting, running, clearing }

    var onFailure: ((Error) -> Void)?
    var onEnded: (() -> Void)?

    private let environment: DesktopFoldEnvironment
    private var phase = Phase.idle
    private var endRequestedWhileStarting = false
    /// The stream stopped by itself while `begin` was still starting it; `begin` throws this.
    private var failureWhileStarting: Error?
    /// The current end was started by the overlay itself (watchdog, sleep): report `onEnded`.
    private var endedBySelf = false
    private var motion: (@Sendable () -> LidMotionSnapshot)?

    private var renderer: LidRenderer?
    private var surface: LidSurface?
    /// Surfaces torn down while their clock still runs, kept until their clear completes.
    private var retiring: [ObjectIdentifier: LidSurface] = [:]
    private var window: FoldOverlayWindow?
    private var displayID: CGDirectDisplayID = 0
    private var capture: DesktopCapturing?
    private var stopTask: Task<Void, Never>?
    private var stopToken = 0
    /// Bumped whenever a pending clear completion must be ignored.
    private var clearToken = 0

    private var watchdog: DispatchSourceTimer?
    private var watchedTicks = -1
    private var stalledChecks = 0
    private var inactiveChecks = 0
    private var sleepObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?

    init(environment: DesktopFoldEnvironment) {
        self.environment = environment
    }

    convenience init() {
        self.init(environment: .live)
    }

    func warmUp() {
        if renderer == nil { renderer = try? Self.makeRenderer() }
        renderer?.warmUp()
    }

    var status: DesktopOverlayStatus {
        let stats = surface?.stats
        return DesktopOverlayStatus(
            windowVisible: window?.isVisible ?? false,
            windowLevel: window?.level.rawValue,
            streamRunning: capture != nil || stopTask != nil,
            framesReceived: phase == .idle ? 0 : (capture?.framesReceived ?? 0),
            clockRunning: (surface?.isRunning ?? false) || retiring.values.contains { $0.isRunning },
            framesDrawn: stats?.drawnFrames ?? 0,
            framesPresented: stats?.presentedFrames ?? 0
        )
    }

    func begin(motion: @escaping @Sendable () -> LidMotionSnapshot) async throws {
        self.motion = motion
        switch phase {
        case .starting:
            return
        case .running:
            if let surface, let capture { surface.begin(source: capture, display: displayID, motion: motion) }
            return
        case .clearing:
            if let surface, let capture {
                // Reuse the stream, window and surface that are still up; the clear is cancelled.
                clearToken += 1
                endedBySelf = false
                surface.begin(source: capture, display: displayID, motion: motion)
                phase = .running
                startWatchdog()
                return
            }
            finishEnd()
        case .idle:
            break
        }
        phase = .starting
        endRequestedWhileStarting = false
        failureWhileStarting = nil
        let requested = CACurrentMediaTime()
        do {
            // Never two streams: wait for the previous one to finish stopping.
            if let stopTask {
                try await withTimeout(beginTimeout) { await stopTask.value }
            }
            if endRequestedWhileStarting {
                phase = .idle
                return
            }
            // Never ask for the permission here; the caller checked it, but it can be revoked.
            guard environment.screenCaptureAllowed() else { throw DesktopFoldError.permissionDenied }
            guard let builtIn = environment.builtInScreen() else { throw DesktopFoldError.noBuiltInScreen }
            let (screen, displayID) = builtIn
            let renderer = try self.renderer ?? Self.makeRenderer()
            self.renderer = renderer
            do { try await renderer.prepare() } catch { throw DesktopFoldError.shader(String(describing: error)) }
            if endRequestedWhileStarting {
                finishEnd()
                return
            }

            // The window first (its layer stays transparent until the first frame), so the stream
            // can exclude exactly this window and still capture the live wallpaper.
            let surface = environment.makeSurface(renderer)
            self.surface = surface
            let window = showWindow(on: screen, surface: surface)
            let capture = environment.makeCapture()
            capture.onUnexpectedStop = { [weak self, weak capture] error in
                guard let self, let capture, capture === self.capture else { return }
                if self.phase == .starting {
                    // `begin` reports it (once) when the start returns.
                    self.failureWhileStarting = error
                    return
                }
                self.finishEnd()
                self.onFailure?(error)
            }
            self.capture = capture
            let windowID = CGWindowID(window.windowNumber)
            // On a timeout the start keeps going in the background; `finishEnd` (in the catch
            // below) stops the capture, which then stops whatever stream it still starts.
            try await withTimeout(beginTimeout) {
                try await capture.start(displayID: displayID, excludingWindowID: windowID)
            }
            // Belt and braces only: ScreenCaptureKit does not reliably honour this, and setting it
            // before the filter is built could hide the window from SCShareableContent.
            window.sharingType = .none
            if let failureWhileStarting { throw failureWhileStarting }
            if endRequestedWhileStarting {
                finishEnd()
                return
            }
            self.displayID = displayID
            surface.begin(source: capture, display: displayID, motion: self.motion ?? motion)
            phase = .running
            startWatchdog()
            observeSleep()
            observeScreens()
            let effect = (self.motion ?? motion)().effect
            let millis = Int((CACurrentMediaTime() - requested) * 1000)
            Self.log.log("lid overlay shown effect=\(effect.name, privacy: .public) level=\(window.level.rawValue, privacy: .public) after=\(millis, privacy: .public)ms")
        } catch {
            finishEnd()
            throw error
        }
    }

    func end() {
        switch phase {
        case .idle, .clearing:
            return
        case .starting:
            endRequestedWhileStarting = true
        case .running:
            stopWatchdog()
            guard let surface, window != nil,
                  (surface.stats.lastProgress ?? 0) > Self.instantEndProgress else {
                finishEnd()
                return
            }
            phase = .clearing
            clearToken += 1
            let token = clearToken
            surface.end { [weak self, weak surface] finished in
                guard finished, let self, let surface, self.phase == .clearing, self.clearToken == token,
                      self.surface === surface else { return }
                self.finishEnd()
            }
        }
    }

    // MARK: - Private

    /// The renderer shared with the wallpaper sessions (`LidRenderer.shared()`).
    private static func makeRenderer() throws -> LidRenderer {
        guard let renderer = LidRenderer.shared() else { throw DesktopFoldError.noMetal }
        return renderer
    }

    @discardableResult
    private func showWindow(on screen: NSScreen, surface: LidSurface) -> FoldOverlayWindow {
        let window = FoldOverlayWindow(screen: screen)
        // At the capture's resolution: more pixels than the capture has add GPU work, no detail.
        let view = LidSurfaceView(surface: surface, frame: NSRect(origin: .zero, size: screen.frame.size),
                                  resolutionScale: DesktopCapture.scale)
        window.contentView = view
        self.window = window
        window.orderFrontRegardless()
        return window
    }

    /// Runs `operation`, throwing `DesktopFoldError.timedOut` if it hasn't finished after
    /// `seconds`. The operation is not cancelled (ScreenCaptureKit calls can't be); it finishes in
    /// the background and its result is dropped.
    private func withTimeout(_ seconds: TimeInterval,
                             _ operation: @escaping @MainActor () async throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = ResumeOnce(continuation)
            Task { @MainActor in
                do {
                    try await operation()
                    gate.resume(.success(()))
                } catch {
                    gate.resume(.failure(error))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                MainActor.assumeIsolated { gate.resume(.failure(DesktopFoldError.timedOut)) }
            }
        }
    }

    /// Orders the window out and releases it with the surface (whose clock, if still running,
    /// stops after its clear), then stops the stream. Leaves the renderer (pipelines) for the next
    /// `begin`.
    private func finishEnd() {
        let wasShown = window != nil
        let stats = surface?.stats
        let received = capture?.framesReceived ?? 0
        clearToken += 1
        stopWatchdog()
        stopObservingSleep()
        stopObservingScreens()
        if let surface { retire(surface) }
        surface = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        motion = nil
        phase = .idle
        let notify = endedBySelf
        endedBySelf = false
        if let capture {
            self.capture = nil
            stopToken += 1
            let token = stopToken
            stopTask = Task { @MainActor [weak self] in
                await capture.stop()
                if let self, self.stopToken == token { self.stopTask = nil }
            }
        }
        if wasShown {
            Self.log.log("lid overlay removed ticks=\(stats?.ticks ?? 0, privacy: .public) drawn=\(stats?.drawnFrames ?? 0, privacy: .public) presented=\(stats?.presentedFrames ?? 0, privacy: .public) captured=\(received, privacy: .public)")
        }
        if notify { onEnded?() }
    }

    /// Keeps a surface whose clock still runs until its `end` completes (it stops the clock).
    private func retire(_ surface: LidSurface) {
        guard surface.isRunning else { return }
        let id = ObjectIdentifier(surface)
        retiring[id] = surface
        surface.end { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.retiring.removeValue(forKey: id) }
        }
    }

    /// The overlay ends itself (watchdog, screens asleep) and reports `onEnded` once torn down.
    private func endBySelf() {
        guard phase == .running else { return }
        endedBySelf = true
        end()
    }

    private func startWatchdog() {
        stopWatchdog()
        watchedTicks = -1
        stalledChecks = 0
        inactiveChecks = 0
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.watchdogCheck() }
        }
        source.schedule(deadline: .now() + watchdogInterval, repeating: watchdogInterval,
                        leeway: .milliseconds(Int(watchdogInterval * 200)))
        watchdog = source
        source.resume()
    }

    /// The clock must keep ticking and the controller's snapshot must stay active.
    private func watchdogCheck() {
        guard phase == .running, let surface else { return }
        let stats = surface.stats
        stalledChecks = stats.ticks == watchedTicks ? stalledChecks + 1 : 0
        watchedTicks = stats.ticks
        inactiveChecks = stats.ticks > 0 && !stats.lastActive ? inactiveChecks + 1 : 0
        if stalledChecks >= Self.watchdogChecks {
            Self.log.error("lid overlay: the display clock stopped ticking, ending")
            endBySelf()
        } else if inactiveChecks >= Self.watchdogChecks {
            Self.log.error("lid overlay: the lid session is no longer active, ending")
            endBySelf()
        }
    }

    private func stopWatchdog() {
        watchdog?.cancel()
        watchdog = nil
    }

    private func observeSleep() {
        guard sleepObserver == nil else { return }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.endBySelf() }
        }
    }

    private func stopObservingSleep() {
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        sleepObserver = nil
    }

    /// The built-in screen went away (lid closed on an external display): tear down at once (no
    /// clear animation on a screen that is gone) and report `onEnded`.
    private func observeScreens() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
    }

    private func stopObservingScreens() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
    }

    private func screensChanged() {
        guard phase == .running || phase == .clearing, environment.builtInScreen() == nil else { return }
        Self.log.log("lid overlay: the built-in screen is gone, ending")
        endedBySelf = true
        finishEnd()
    }
}

/// Resumes a continuation once; later results are dropped (main thread).
@MainActor
private final class ResumeOnce {
    private var continuation: CheckedContinuation<Void, Error>?

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    func resume(_ result: Result<Void, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }
}
