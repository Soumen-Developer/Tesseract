import AppKit
import CoreVideo
import Foundation
import Metal
import QuartzCore
import TesseractCore

/// What a lid session shows, read by the surface once per display refresh on the clock thread.
public struct LidMotionSnapshot: Sendable {
    public var effect: LidEffect
    /// Progress (0...1) at a presentation time (seconds, `CACurrentMediaTime` base). Called on
    /// the clock thread, so it must be thread-safe.
    public var progressAt: @Sendable (CFTimeInterval) -> Double
    public var blur: Bool
    /// The host's session is live (diagnostics and the host's watchdog; drawing doesn't use it).
    public var active: Bool

    public init(effect: LidEffect, progressAt: @escaping @Sendable (CFTimeInterval) -> Double,
                blur: Bool, active: Bool) {
        self.effect = effect
        self.progressAt = progressAt
        self.blur = blur
        self.active = active
    }
}

/// What a surface has done in the current (or last) session, for diagnostics and tests.
public struct LidSurfaceStats: Equatable, Sendable {
    public var drawnFrames = 0
    public var presentedFrames = 0
    /// The progress of the last frame drawn, nil before the first.
    public var lastProgress: Double?
    public var lastActive = false
}

/// Draws a lid session into its `CAMetalLayer`, one frame per display refresh, off the main thread.
///
/// - `begin` starts the display clock. Each tick evaluates the motion snapshot at the frame's
///   target presentation time and draws only when the progress moved by more than
///   `progressEpsilon` or the source has a new frame. The drawable is taken on the clock thread
///   only. With a clock that doesn't pace drawables (`CVDisplayLink`), at most
///   `maxFramesInFlight` drawn frames wait for the glass at once, so a tick never blocks in
///   `nextDrawable` (the layer's drawable timeout is off); `CAMetalDisplayLink` paces itself.
/// - `end` clears: the progress ramps to 0 over `clearDuration` × the last progress (never above
///   the host's own progress), the frame at p = 0 is drawn, and once it is on the glass (or
///   cannot be drawn) the clock is stopped and `completion` runs on main. No tick runs after it.
/// - `onFirstFramePresented` runs on main once per session when the first frame reaches the
///   glass, so the host can hide what lies underneath only then.
///
/// `begin`, `end` and the properties are used on main; the drawing state lives on the clock thread.
public final class LidSurface: @unchecked Sendable {
    public static let progressEpsilon = 0.0005
    public static let clearDuration: CFTimeInterval = 0.25
    public static let maxFramesInFlight = 2
    /// If the p = 0 frame's presentation is never reported, complete after this long anyway.
    static let presentFallback: TimeInterval = 0.1

    public let layer: CAMetalLayer
    public let renderer: LidRenderer
    /// Main thread, once per session.
    public var onFirstFramePresented: (() -> Void)?

    private let makeClock: (CAMetalLayer) -> LidDisplayClock
    private let lock = NSLock()
    private var session: Session?
    private var sessionCounter = 0
    private var statistics = LidSurfaceStats()
    private var framesInFlight = 0

    private final class Session {
        let id: Int
        let clock: LidDisplayClock
        let cache: CVMetalTextureCache
        let start: CFTimeInterval
        var source: LidFrameSource
        var motion: () -> LidMotionSnapshot
        /// When `end` was called and the progress it ramps down from.
        var ending: (start: CFTimeInterval, from: Double)?
        var completions: [() -> Void] = []
        var finishing = false
        var firstPresented = false
        // Clock thread only:
        let scratch = LidRenderScratch()
        var lastDrawn: Double?
        var needsRedraw = true

        init(id: Int, clock: LidDisplayClock, cache: CVMetalTextureCache, source: LidFrameSource,
             motion: @escaping () -> LidMotionSnapshot) {
            self.id = id
            self.clock = clock
            self.cache = cache
            self.source = source
            self.motion = motion
            start = CACurrentMediaTime()
        }
    }

    public init(renderer: LidRenderer,
                makeClock: @escaping (CAMetalLayer) -> LidDisplayClock = LidDisplayClocks.make(for:)) {
        self.renderer = renderer
        self.makeClock = makeClock
        let layer = CAMetalLayer()
        layer.device = renderer.device
        layer.pixelFormat = LidRenderer.pixelFormat
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = true
        layer.maximumDrawableCount = 3
        layer.displaySyncEnabled = true
        layer.allowsNextDrawableTimeout = false
        layer.presentsWithTransaction = false
        layer.isOpaque = false
        self.layer = layer
    }

    public convenience init(device: MTLDevice) throws {
        self.init(renderer: try LidRenderer(device: device))
    }

    public var stats: LidSurfaceStats {
        lock.lock()
        defer { lock.unlock() }
        return statistics
    }

    /// A session is running (including its clear).
    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return session != nil
    }

    /// Starts a session, or, during a clear, cancels the clear and continues with the new source
    /// and motion (the cancelled `end`'s completion is dropped). Main thread.
    public func begin(source: LidFrameSource, display: CGDirectDisplayID, motion: @escaping () -> LidMotionSnapshot) {
        lock.lock()
        if let session, !session.finishing {
            session.source = source
            session.motion = motion
            session.ending = nil
            session.completions = []
            session.needsRedraw = true
            lock.unlock()
            return
        }
        lock.unlock()
        if isRunning { tearDown() }

        var created: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, renderer.device, nil, &created)
        guard let cache = created else { return }
        if layer.drawableSize.width < 1 || layer.drawableSize.height < 1 {
            layer.drawableSize = CGSize(width: layer.bounds.width * layer.contentsScale,
                                        height: layer.bounds.height * layer.contentsScale)
        }
        renderer.warmUp()
        let clock = makeClock(layer)
        lock.lock()
        sessionCounter += 1
        let session = Session(id: sessionCounter, clock: clock, cache: cache, source: source, motion: motion)
        self.session = session
        statistics = LidSurfaceStats()
        framesInFlight = 0
        lock.unlock()
        clock.start(on: display) { [weak self, weak session] t in
            guard let self, let session else { return }
            self.tick(session, at: t)
        }
    }

    /// Clears to p = 0, then stops the clock and calls `completion` on main. Without a session
    /// the completion runs on the next main-queue turn. Main thread.
    public func end(completion: @escaping () -> Void) {
        lock.lock()
        guard let session else {
            lock.unlock()
            DispatchQueue.main.async(execute: completion)
            return
        }
        session.completions.append(completion)
        if session.ending == nil {
            session.ending = (CACurrentMediaTime(), statistics.lastProgress ?? 0)
        }
        lock.unlock()
    }

    // MARK: - Clock thread

    private func tick(_ session: Session, at t: CFTimeInterval) {
        lock.lock()
        guard self.session === session, !session.finishing else {
            lock.unlock()
            return
        }
        let motion = session.motion
        let source = session.source
        let ending = session.ending
        let inFlight = framesInFlight
        let needsRedraw = session.needsRedraw
        lock.unlock()

        let snapshot = motion()
        var p = min(max(snapshot.progressAt(t), 0), 1)
        if !p.isFinite { p = 0 }
        if let ending {
            let ramp = ending.from > 0
                ? ending.from * (1 - (t - ending.start) / (Self.clearDuration * ending.from)) : 0
            p = min(p, max(ramp, 0))
            if p < 1e-4 { p = 0 }
        }
        lock.lock()
        statistics.lastActive = snapshot.active
        lock.unlock()

        let finalFrame = ending != nil && p == 0
        let moved = session.lastDrawn.map { abs(p - $0) > Self.progressEpsilon } ?? true
        let newFrame = source.hasNewFrame
        let changed = moved || newFrame || needsRedraw || (finalFrame && session.lastDrawn != 0)
        guard changed else {
            if finalFrame { finish(session) }
            return
        }
        guard session.clock.pacesDrawables || inFlight < Self.maxFramesInFlight else {
            // The glass is behind; skip this refresh rather than block. Can't draw the end frame
            // without the glass catching up, so a clear finishes without it.
            if finalFrame { finish(session) }
            return
        }
        CVMetalTextureCacheFlush(session.cache, 0)
        guard let (texture, keepAlive) = source.texture(forHostTime: t, cache: session.cache),
              let drawable = session.clock.nextDrawable(for: layer),
              let commandBuffer = renderer.queue.makeCommandBuffer() else {
            markNeedsRedraw(session)
            if finalFrame { finish(session) }
            return
        }
        commandBuffer.label = "Tesseract lid frame"
        let target = drawable.texture
        let uniforms = LidUniforms(
            progress: Float(p), blur: snapshot.blur ? LidRenderer.blurSoftness : 0,
            time: Float(t - session.start),
            resolution: SIMD2(Float(target.width), Float(target.height)),
            sourceSize: SIMD2(Float(texture.width), Float(texture.height)))
        // The pyramid (for effects that read it) is rebuilt only for a new source frame.
        guard renderer.encode(into: commandBuffer, source: texture, sourceChanged: newFrame || needsRedraw, target: target,
                              effect: snapshot.effect, uniforms: uniforms, scratch: session.scratch) else {
            markNeedsRedraw(session)
            if finalFrame { finish(session) }
            return
        }
        lock.lock()
        framesInFlight += 1
        statistics.drawnFrames += 1
        statistics.lastProgress = p
        session.needsRedraw = false
        if finalFrame { session.finishing = true }
        lock.unlock()
        let id = session.id
        drawable.addPresentedHandler { [weak self] presented in
            self?.presented(sessionID: id, at: presented.presentedTime, final: finalFrame)
        }
        // The source's texture (and its CVMetalTexture) must outlive the GPU work that reads it.
        let holder = KeepAlive(keepAlive)
        commandBuffer.addCompletedHandler { _ in withExtendedLifetime(holder) {} }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        session.lastDrawn = p
        if finalFrame {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.presentFallback) { [weak self] in
                self?.completeEnd(sessionID: id)
            }
        }
    }

    private func markNeedsRedraw(_ session: Session) {
        lock.lock()
        session.needsRedraw = true
        lock.unlock()
    }

    /// Any thread: a drawn frame reached the glass (or was dropped: time 0).
    private func presented(sessionID: Int, at time: CFTimeInterval, final: Bool) {
        lock.lock()
        framesInFlight = max(0, framesInFlight - 1)
        guard let session, session.id == sessionID else {
            lock.unlock()
            return
        }
        var announceFirst = false
        if time > 0 {
            statistics.presentedFrames += 1
            if !session.firstPresented {
                session.firstPresented = true
                announceFirst = true
            }
        }
        lock.unlock()
        if announceFirst {
            DispatchQueue.main.async { [weak self] in self?.onFirstFramePresented?() }
        }
        if final {
            DispatchQueue.main.async { [weak self] in self?.completeEnd(sessionID: sessionID) }
        }
    }

    /// Clock thread: the clear is over without a frame to wait for.
    private func finish(_ session: Session) {
        lock.lock()
        guard self.session === session, !session.finishing else {
            lock.unlock()
            return
        }
        session.finishing = true
        let id = session.id
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.completeEnd(sessionID: id) }
    }

    // MARK: - Main thread

    private func completeEnd(sessionID: Int) {
        lock.lock()
        guard let session, session.id == sessionID else {
            lock.unlock()
            return
        }
        lock.unlock()
        tearDown()
    }

    /// Stops the clock (synchronously), drops the session's resources and runs its completions.
    private func tearDown() {
        lock.lock()
        guard let session else {
            lock.unlock()
            return
        }
        self.session = nil
        let completions = session.completions
        lock.unlock()
        session.clock.stop()
        session.scratch.release()
        CVMetalTextureCacheFlush(session.cache, 0)
        for completion in completions { completion() }
    }
}

/// Keeps an object alive until a command buffer completes. Only retained and released across
/// threads, never read.
private final class KeepAlive: @unchecked Sendable {
    let object: AnyObject
    init(_ object: AnyObject) { self.object = object }
}

/// An `NSView` that hosts a surface's layer and keeps its drawable size in step with the view's
/// size and backing scale. Main thread.
public final class LidSurfaceView: NSView {
    public let surface: LidSurface

    public init(surface: LidSurface, frame: NSRect) {
        self.surface = surface
        super.init(frame: frame)
        layer = surface.layer
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        updateDrawableSize()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    public override func layout() {
        super.layout()
        updateDrawableSize()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        surface.layer.contentsScale = scale
        surface.layer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
    }
}
