import AppKit
import CoreGraphics
import Metal
import MetalKit
import os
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

    public init(windowVisible: Bool, windowLevel: Int?, streamRunning: Bool, framesReceived: Int) {
        self.windowVisible = windowVisible
        self.windowLevel = windowLevel
        self.streamRunning = streamRunning
        self.framesReceived = framesReceived
    }

    public static let idle = DesktopOverlayStatus(windowVisible: false, windowLevel: nil, streamRunning: false, framesReceived: 0)
}

/// What `LidController` needs from the full-desktop overlay (a fake replaces it in tests).
@MainActor
protocol DesktopFoldOverlayDriving: AnyObject {
    /// Called on the main thread when a running overlay fails by itself (the stream stopped).
    var onFailure: ((Error) -> Void)? { get set }
    /// Called on the main thread when the overlay ended by itself (watchdog or screens asleep),
    /// after it is fully torn down. The next active output should `begin` again.
    var onEnded: (() -> Void)? { get set }
    var status: DesktopOverlayStatus { get }
    /// Compiles the shader in the background so the first `begin` doesn't stall the main thread.
    func warmUp()
    /// `preset` and `blur` are read here, once per lid session: a change mid-session applies to
    /// the next session.
    func begin(preset: DesktopLidPreset, blur: Bool) async throws
    func update(progress: Double)
    func end()
}

/// What the overlay needs from the outside world, injectable so the state machine can be tested
/// without Screen Recording permission or a real stream.
@MainActor
struct DesktopFoldEnvironment {
    var screenCaptureAllowed: () -> Bool
    var builtInScreen: () -> (screen: NSScreen, displayID: CGDirectDisplayID)?
    /// A capture for one stream, writing into `mailbox` under `generation`.
    var makeCapture: (_ mailbox: FrameMailbox, _ generation: Int) -> DesktopCapturing

    static var live: DesktopFoldEnvironment {
        DesktopFoldEnvironment(
            screenCaptureAllowed: { CGPreflightScreenCaptureAccess() },
            builtInScreen: { FoldOverlayWindow.builtInScreen() },
            makeCapture: { DesktopCapture(mailbox: $0, generation: $1) }
        )
    }
}

/// The full-desktop lid effect: a ScreenCaptureKit stream of the built-in display drawn through
/// `LidRenderer` (via `FoldViewAdapter`) into a click-through overlay window above everything on the built-in screen.
///
/// Lifecycle: `begin` shows the (still empty, fully transparent) window, then starts the stream
/// with only that window excluded, so Tesseract's live wallpaper is captured; `update` sets the
/// progress and redraws (only when the uniforms changed); `end` animates the progress to 0 on the
/// latest frame, then orders the window out, releases it with the textures, and stops the stream.
/// Nothing exists between `end` and the next `begin` except the renderer's compiled pipeline.
/// The window fades in over the first 5 % of progress (and out over the last 5 % of the clear),
/// so a small nudge past the threshold doesn't swap the crisp desktop for the half-resolution
/// capture. `end` also runs when the screens sleep and when no `update` arrived for 6 s (a
/// watchdog, so the overlay can never get stuck on screen; above the longest "clear after holding
/// still" time, 5 s, so a held lid never trips it); the overlay is torn down at once when the
/// built-in screen goes away (clamshell). Those three report `onEnded` once torn down.
/// ScreenCaptureKit gets `beginTimeout` (3 s) to start the stream (and to finish stopping the
/// previous one); past that, `begin` tears down and throws `DesktopFoldError.timedOut`, so a hung
/// capture service never leaves an invisible window up.
/// A `begin` during the clear animation reuses the running stream and window; a `begin` while the
/// previous stream is still stopping waits for it, so there are never two streams.
@MainActor
final class DesktopFoldOverlay: DesktopFoldOverlayDriving {
    private static let log = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "lid")
    /// Seconds for a full 1 → 0 clear animation (shorter from lower progress).
    private static let clearDuration: TimeInterval = 0.25
    /// The watchdog ends the overlay after this long without an `update`: above the longest
    /// clear time (`LidSettings.clearRange`, 5 s) plus a margin, so a lid held still while the
    /// effect waits to clear (no new outputs) never trips it.
    private static let watchdogTimeout: TimeInterval = 6
    /// The window's alpha ramps 0 → 1 over this much progress.
    static let fadeInProgress = 0.05

    /// Seconds ScreenCaptureKit gets in `begin` (tests shorten it).
    var beginTimeout: TimeInterval = 3
    /// For tests: how many redraws were actually requested from the view.
    private(set) var redrawCount = 0
    /// For tests: the overlay window's alpha, or nil without a window.
    var windowAlpha: CGFloat? { window?.alphaValue }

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
    private var preset: DesktopLidPreset = .duo
    private var blur = true
    private var progress: Double = 0

    private var renderer: FoldViewAdapter?
    private var window: FoldOverlayWindow?
    private var view: MTKView?
    private var capture: DesktopCapturing?
    private var stopTask: Task<Void, Never>?
    private var stopToken = 0

    private var clearTimer: DispatchSourceTimer?
    private var clearFrom: Double = 0
    private var clearStart: TimeInterval = 0
    private var watchdog: DispatchSourceTimer?
    private var lastUpdate: TimeInterval = 0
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
        DesktopOverlayStatus(
            windowVisible: window?.isVisible ?? false,
            windowLevel: window?.level.rawValue,
            streamRunning: capture != nil || stopTask != nil,
            framesReceived: phase == .idle ? 0 : (renderer?.mailbox.framesReceived ?? 0)
        )
    }

    func begin(preset: DesktopLidPreset, blur: Bool) async throws {
        self.preset = preset
        self.blur = blur
        switch phase {
        case .running, .starting:
            return
        case .clearing:
            // Reuse the stream and window that are still up.
            cancelClear()
            endedBySelf = false
            phase = .running
            lastUpdate = Self.now()
            startWatchdog()
            redraw(force: true)
            return
        case .idle:
            break
        }
        phase = .starting
        endRequestedWhileStarting = false
        failureWhileStarting = nil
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
            try await renderer.prepare()
            if endRequestedWhileStarting {
                finishEnd()
                return
            }

            let generation = renderer.mailbox.open { [weak self] in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.frameArrived() }
                }
            }
            // The window first (it draws nothing until a frame arrives), so the stream can
            // exclude exactly this window and still capture the live wallpaper.
            let window = showWindow(on: screen, renderer: renderer)
            let capture = environment.makeCapture(renderer.mailbox, generation)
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
            phase = .running
            lastUpdate = Self.now()
            startWatchdog()
            observeSleep()
            observeScreens()
            redraw(force: true)
            Self.log.log("lid overlay shown preset=\(preset.rawValue, privacy: .public) level=\(window.level.rawValue, privacy: .public)")
        } catch {
            finishEnd()
            throw error
        }
    }

    func update(progress: Double) {
        lastUpdate = Self.now()
        guard phase != .clearing else { return }
        self.progress = progress
        guard phase == .running else { return }
        redraw()
    }

    func end() {
        switch phase {
        case .idle, .clearing:
            return
        case .starting:
            endRequestedWhileStarting = true
        case .running:
            stopWatchdog()
            guard progress > 0.001, window != nil else {
                finishEnd()
                return
            }
            phase = .clearing
            clearFrom = progress
            clearStart = Self.now()
            let source = DispatchSource.makeTimerSource(queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.clearTick() }
            }
            source.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / 60), leeway: .milliseconds(2))
            clearTimer = source
            source.resume()
        }
    }

    // MARK: - Private

    private static func makeRenderer() throws -> FoldViewAdapter {
        guard let device = MTLCreateSystemDefaultDevice() else { throw DesktopFoldError.noMetal }
        return try FoldViewAdapter(device: device)
    }

    @discardableResult
    private func showWindow(on screen: NSScreen, renderer: FoldViewAdapter) -> FoldOverlayWindow {
        let window = FoldOverlayWindow(screen: screen)
        let view = MTKView(frame: NSRect(origin: .zero, size: screen.frame.size), device: renderer.device)
        view.colorPixelFormat = FoldViewAdapter.pixelFormat
        view.framebufferOnly = true
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.layer?.isOpaque = false
        view.delegate = renderer
        window.contentView = view
        window.alphaValue = 0   // fades in with progress (see `redraw`)
        self.window = window
        self.view = view
        window.orderFrontRegardless()
        return window
    }

    /// Sets the window's fade and, if the uniforms changed (or `force`), asks for a draw.
    private func redraw(force: Bool = false) {
        guard let renderer, let view else { return }
        window?.alphaValue = CGFloat(min(max(progress / Self.fadeInProgress, 0), 1))
        let uniforms = DesktopFoldUniforms.make(preset, progress: progress, blur: blur)
        guard force || uniforms != renderer.uniforms else { return }
        renderer.uniforms = uniforms
        redrawCount += 1
        view.needsDisplay = true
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

    /// A frame arrived (main thread, hopped from the capture queue).
    private func frameArrived() {
        renderer?.mailbox.signalHandled()
        if phase == .running || phase == .clearing { view?.needsDisplay = true }
    }

    private func clearTick() {
        let t = clearFrom > 0 ? (Self.now() - clearStart) / (Self.clearDuration * clearFrom) : 1
        if t >= 1 {
            finishEnd()
            return
        }
        progress = clearFrom * (1 - t)
        redraw()
    }

    private func cancelClear() {
        clearTimer?.cancel()
        clearTimer = nil
    }

    /// Orders the window out and releases it with the textures, then stops the stream. Leaves
    /// the renderer (pipeline) for the next `begin`.
    private func finishEnd() {
        let wasShown = window != nil
        cancelClear()
        stopWatchdog()
        stopObservingSleep()
        stopObservingScreens()
        if let view {
            view.delegate = nil
            view.releaseDrawables()
        }
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        view = nil
        renderer?.releaseTextures()
        progress = 0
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
        if wasShown { Self.log.log("lid overlay removed") }
        if notify { onEnded?() }
    }

    /// The overlay ends itself (watchdog, screens asleep) and reports `onEnded` once torn down.
    private func endBySelf() {
        guard phase == .running else { return }
        endedBySelf = true
        end()
    }

    private func startWatchdog() {
        stopWatchdog()
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.phase == .running else { return }
                if Self.now() - self.lastUpdate > Self.watchdogTimeout {
                    Self.log.error("lid overlay: no update for \(Self.watchdogTimeout, privacy: .public) s, ending")
                    self.endBySelf()
                }
            }
        }
        source.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
        watchdog = source
        source.resume()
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

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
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
