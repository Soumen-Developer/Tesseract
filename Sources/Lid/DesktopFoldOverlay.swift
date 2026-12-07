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
    var status: DesktopOverlayStatus { get }
    func begin(preset: DesktopLidPreset, blur: Bool) async throws
    func update(progress: Double)
    func end()
}

/// The full-desktop lid effect: a ScreenCaptureKit stream of the built-in display drawn through
/// `FoldShader` into a click-through overlay window above everything on the built-in screen.
///
/// Lifecycle: `begin` starts the stream and shows the window; `update` sets the progress and
/// redraws; `end` animates the progress to 0 on the latest frame, then orders the window out,
/// releases it with the textures, and stops the stream. Nothing exists between `end` and the next
/// `begin` except the renderer's compiled pipeline. `end` also runs when the screens sleep and
/// when no `update` arrived for 3 s (a watchdog, so the overlay can never get stuck on screen).
/// A `begin` during the clear animation reuses the running stream and window; a `begin` while the
/// previous stream is still stopping waits for it, so there are never two streams.
@MainActor
final class DesktopFoldOverlay: DesktopFoldOverlayDriving {
    private static let log = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "lid")
    /// Seconds for a full 1 → 0 clear animation (shorter from lower progress).
    private static let clearDuration: TimeInterval = 0.25
    /// The watchdog ends the overlay after this long without an `update`.
    private static let watchdogTimeout: TimeInterval = 3

    private enum Phase { case idle, starting, running, clearing }

    var onFailure: ((Error) -> Void)?

    private var phase = Phase.idle
    private var endRequestedWhileStarting = false
    private var preset: DesktopLidPreset = .duo
    private var blur = true
    private var progress: Double = 0

    private var renderer: FoldRenderer?
    private var window: FoldOverlayWindow?
    private var view: MTKView?
    private var capture: DesktopCapture?
    private var stopTask: Task<Void, Never>?
    private var stopToken = 0

    private var clearTimer: DispatchSourceTimer?
    private var clearFrom: Double = 0
    private var clearStart: TimeInterval = 0
    private var watchdog: DispatchSourceTimer?
    private var lastUpdate: TimeInterval = 0
    private var sleepObserver: NSObjectProtocol?

    init() {}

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
            phase = .running
            lastUpdate = Self.now()
            startWatchdog()
            redraw()
            return
        case .idle:
            break
        }
        phase = .starting
        endRequestedWhileStarting = false
        do {
            // Never two streams: wait for the previous one to finish stopping.
            if let stopTask { await stopTask.value }
            if endRequestedWhileStarting {
                phase = .idle
                return
            }
            // Never ask for the permission here; the caller checked it, but it can be revoked.
            guard CGPreflightScreenCaptureAccess() else { throw DesktopFoldError.permissionDenied }
            guard let builtIn = FoldOverlayWindow.builtInScreen() else {
                throw DesktopFoldError.noBuiltInScreen
            }
            let (screen, displayID) = builtIn
            let renderer = try self.renderer ?? Self.makeRenderer()
            self.renderer = renderer
            try renderer.prepare()

            let generation = renderer.mailbox.open { [weak self] in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.frameArrived() }
                }
            }
            let capture = DesktopCapture(mailbox: renderer.mailbox, generation: generation)
            capture.onUnexpectedStop = { [weak self, weak capture] error in
                guard let self, let capture, capture === self.capture else { return }
                self.finishEnd()
                self.onFailure?(error)
            }
            self.capture = capture
            try await capture.start(displayID: displayID)

            if endRequestedWhileStarting {
                finishEnd()
                return
            }
            showWindow(on: screen, renderer: renderer)
            phase = .running
            lastUpdate = Self.now()
            startWatchdog()
            observeSleep()
            redraw()
            Self.log.log("lid overlay shown preset=\(preset.rawValue, privacy: .public) level=\(NSWindow.Level.screenSaver.rawValue, privacy: .public)")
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

    private static func makeRenderer() throws -> FoldRenderer {
        guard let device = MTLCreateSystemDefaultDevice() else { throw DesktopFoldError.noMetal }
        return try FoldRenderer(device: device)
    }

    private func showWindow(on screen: NSScreen, renderer: FoldRenderer) {
        let window = FoldOverlayWindow(screen: screen)
        let view = MTKView(frame: NSRect(origin: .zero, size: screen.frame.size), device: renderer.device)
        view.colorPixelFormat = FoldRenderer.pixelFormat
        view.framebufferOnly = true
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.layer?.isOpaque = false
        view.delegate = renderer
        window.contentView = view
        self.window = window
        self.view = view
        window.orderFrontRegardless()
    }

    private func redraw() {
        guard let renderer, let view else { return }
        renderer.uniforms = DesktopFoldUniforms.make(preset, progress: progress, blur: blur)
        view.needsDisplay = true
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
    }

    private func startWatchdog() {
        stopWatchdog()
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.phase == .running else { return }
                if Self.now() - self.lastUpdate > Self.watchdogTimeout {
                    Self.log.error("lid overlay: no update for \(Self.watchdogTimeout, privacy: .public) s, ending")
                    self.end()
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
            MainActor.assumeIsolated { self?.end() }
        }
    }

    private func stopObservingSleep() {
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        sleepObserver = nil
    }

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }
}
