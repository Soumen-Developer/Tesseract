import AppKit
import CoreVideo
import Foundation
import Metal
import QuartzCore
import TesseractCore

/// What a lid session shows, read by the surface once per display refresh on the clock thread.
///
/// The surface evaluates it at each frame's tick time: the frame's presentation time minus the
/// display lead (how far ahead the clock asks, measured per session), so the host's state is
/// read at evenly spaced times close to now.
public struct LidMotionSnapshot: Sendable {
    public var effect: LidEffect
    /// Progress (0...1) at a time (seconds, `CACurrentMediaTime` base). Called on the clock
    /// thread, so it must be thread-safe.
    public var progressAt: @Sendable (CFTimeInterval) -> Double
    /// The blur's strength (0...1) at a time: Mac Duo's defocus curve (`LidVisualState`), which
    /// lags the fold. Nil: the shader derives it from the progress (`pow(p, 0.7)`). Called on the
    /// clock thread, like `progressAt`.
    public var defocusAt: (@Sendable (CFTimeInterval) -> Double)?
    /// Progress, defocus, tilt and reference angle together, read once (one lock in the host).
    /// When set, the surface reads this instead of `progressAt` and `defocusAt`. Without it, the
    /// shader derives the tilt from the progress (Ghost's `p · π/2`).
    public var stateAt: (@Sendable (CFTimeInterval) -> LidVisualState)?
    public var blur: Bool
    /// The host's session is live (diagnostics and the host's watchdog; drawing doesn't use it).
    public var active: Bool

    public init(effect: LidEffect, progressAt: @escaping @Sendable (CFTimeInterval) -> Double,
                defocusAt: (@Sendable (CFTimeInterval) -> Double)? = nil, blur: Bool, active: Bool) {
        self.effect = effect
        self.progressAt = progressAt
        self.defocusAt = defocusAt
        self.blur = blur
        self.active = active
    }

    /// A snapshot read through `stateAt` (`progressAt` and `defocusAt` derive from it).
    public init(effect: LidEffect, stateAt: @escaping @Sendable (CFTimeInterval) -> LidVisualState,
                blur: Bool, active: Bool) {
        self.init(effect: effect, progressAt: { stateAt($0).progress }, defocusAt: { stateAt($0).defocus },
                  blur: blur, active: active)
        self.stateAt = stateAt
    }
}

/// What a surface has done in the current (or last) session, for diagnostics and tests.
public struct LidSurfaceStats: Equatable, Sendable {
    /// Display-clock ticks seen by the session, drawn or not (the host's watchdog checks that
    /// this keeps growing).
    public var ticks = 0
    public var drawnFrames = 0
    public var presentedFrames = 0
    /// The progress of the last frame drawn, nil before the first.
    public var lastProgress: Double?
    /// The defocus of the last frame drawn, nil before the first or when the snapshot gave none.
    public var lastDefocus: Double?
    /// The tilt (radians) and reference angle of the last frame drawn, nil before the first or
    /// when the snapshot gave no `stateAt`.
    public var lastTilt: Double?
    public var lastReferenceAngle: Double?
    /// The display lead (presentation time − tick time), smoothed, as last measured.
    public var lead: Double = 0
    /// Blur-pyramid levels encoded so far (each rebuild encodes the levels the frame needs).
    public var pyramidLevelsEncoded = 0
    /// The progress the fade-in starts from: the progress of the session's first frame drawn
    /// (nil before it).
    public var fadeStart: Double?
    /// Frames drawn with an older pyramid because a rebuild was due less than
    /// `pyramidRebuildInterval` after the last one.
    public var pyramidReuses = 0
    public var lastActive = false
    /// Ends whose clock stopped while a tick was still drawing (`clock.stop()`'s backstop ran
    /// out): that tick released the session's resources when it was done, not main.
    public var releasesDeferredToTick = 0
}

/// Draws a lid session into its `CAMetalLayer`, one frame per display refresh, off the main thread.
///
/// - `begin` starts the display clock. Each tick evaluates the motion snapshot at the frame's
///   tick time (presentation time minus the display lead, measured per session) and draws only
///   when the progress moved by more than
///   `progressEpsilon` or the source has a new frame. The drawable is taken on the clock thread
///   only. With a clock that doesn't pace drawables (`CVDisplayLink`), at most
///   `maxFramesInFlight` drawn frames of this layer wait for the glass at once (counted across
///   sessions, so late presentations of an earlier session still count), so a tick rarely waits
///   in `nextDrawable`, and never for more than the layer's 1 s drawable timeout (on for this
///   clock only); `CAMetalDisplayLink` paces itself.
/// - `end` clears: the progress ramps to 0 over `clearDuration` × the last progress (never above
///   the host's own progress), the frame at p = 0 is drawn, and once it is on the glass (or
///   cannot be drawn) the clock is stopped and the completion runs. A wall-clock fallback
///   (`clearDuration` × that progress + `endFallbackMargin`) completes it even if the clock
///   stalls. No tick runs after the completion.
/// - **Every `end` completion runs exactly once, asynchronously on main**: `finished` is true when
///   the clear ended (the clock is stopped), false when a later `begin` cancelled the clear (the
///   session continues).
/// - A frame is first shown the way the screen shows it under the surface: turned and scaled by
///   its `geometry` (a portrait video's display transform, non-square pixels), then cropped or
///   letterboxed as its `gravity` says (`LidSourceFitter`), so a video drawn over its player
///   layer matches it.
/// - The fade-in starts at the progress of the session's first frame drawn (`fadeStart`): 0
///   usually, later when the source's first picture came late (a video output's first buffer
///   arrives about 95 ms after it is attached), so the effect never pops in at full opacity.
/// - `onFirstFramePresented` runs on main once per session when the first frame reaches the
///   glass, so the host can hide what lies underneath only then.
///
/// `begin`, `end` and the properties are used on main; the drawing state lives on the clock thread.
public final class LidSurface: @unchecked Sendable {
    public static let progressEpsilon = 0.0005
    /// The longest display lead compensated (the clock asks at most this far ahead).
    public static let maxLead: CFTimeInterval = 0.1
    /// While the source keeps changing, the blur pyramid is rebuilt at most this often (about
    /// 30 Hz); frames in between reuse the last one. Drawing stays once per refresh.
    public static let pyramidRebuildInterval: CFTimeInterval = 1.0 / 30 - 0.002
    public static let clearDuration: CFTimeInterval = 0.25
    public static let maxFramesInFlight = 2
    /// The end fallback fires this long after the ramp should have reached 0.
    public static let endFallbackMargin: TimeInterval = 0.3
    /// If the p = 0 frame's presentation is never reported, complete after this long anyway.
    static let presentFallback: TimeInterval = 0.1

    public typealias EndCompletion = (_ finished: Bool) -> Void

    public let layer: CAMetalLayer
    public let renderer: LidRenderer
    /// Main thread, once per session.
    public var onFirstFramePresented: (() -> Void)?
    /// The `mode=` of this surface's `--lid-perf` lines (`desktop`, `wallpaper`). Main thread.
    public var perfLabel = "surface"

    private let makeClock: (CAMetalLayer) -> LidDisplayClock
    private let lock = NSLock()
    private var session: Session?
    private var sessionCounter = 0
    private var endCounter = 0
    private var statistics = LidSurfaceStats()
    /// Drawn frames of this layer not yet reported presented (any session).
    private var framesInFlight = 0
    /// When a frame of this layer was last drawn or reported presented.
    private var lastFrameActivity: CFTimeInterval = 0
    /// After this long without any frame activity, a new session trusts no frame is in flight
    /// (a lost presented handler must not stop `CVDisplayLink` drawing for good).
    static let inFlightReconcileAfter: CFTimeInterval = 1
    /// Tests: sees each frame's command buffer and target before it is committed (clock thread).
    var frameObserver: ((MTLCommandBuffer, MTLTexture) -> Void)?

    private final class Session {
        let id: Int
        let clock: LidDisplayClock
        let cache: CVMetalTextureCache
        let start: CFTimeInterval
        var display: CGDirectDisplayID
        var source: LidFrameSource
        var motion: @Sendable () -> LidMotionSnapshot
        /// The running `end`: its token, when it began and the progress it ramps down from.
        var ending: (token: Int, start: CFTimeInterval, from: Double)?
        var completions: [EndCompletion] = []
        /// The p = 0 frame is drawn (or can't be): waiting only for the completion.
        var finishing = false
        var firstPresented = false
        var needsRedraw = true
        /// The source was swapped: rebuild the pyramid whatever the next frame's identity
        /// (identities are only unique per source).
        var sourceSwapped = false
        /// A tick is drawing with the resources below; `releaseAfterTick`: it frees them when done
        /// (the end came while it ran).
        var ticking = false
        var releaseAfterTick = false
        // Clock thread only (and main once no tick can run):
        let scratch = LidRenderScratch()
        /// Crops or letterboxes frames to the layer's aspect (`LidSourceGravity`).
        let fitter = LidSourceFitter()
        var lastDrawn: Double?
        var lastDefocus: Double?
        /// The progress of the session's first frame drawn: the fade-in starts there.
        var fadeStart: Double?
        /// The frame identity the pyramid was last built from (or marked stale for), and when its
        /// level 0 was last encoded (presentation time): the rebuild rate cap counts from there,
        /// so extending the levels of the same picture for a growing blur never delays the next.
        var pyramidIdentity: UInt64?
        var pyramidBuiltAt: CFTimeInterval = -.infinity
        /// The display lead, smoothed (nil before the first tick).
        var lead: CFTimeInterval?
        /// `--lid-perf` only (nil otherwise: no per-frame bookkeeping at all).
        let perf: LidPerfRecorder?

        init(id: Int, clock: LidDisplayClock, cache: CVMetalTextureCache, display: CGDirectDisplayID,
             source: LidFrameSource, motion: @escaping @Sendable () -> LidMotionSnapshot, perf: LidPerfRecorder?) {
            self.id = id
            self.perf = perf
            self.clock = clock
            self.cache = cache
            self.display = display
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
        // Set per session from the clock (`begin`): bounded for `CVDisplayLink`, off for
        // `CAMetalDisplayLink`, which hands out its own drawables.
        layer.allowsNextDrawableTimeout = false
        layer.presentsWithTransaction = false
        // Transparent until the first frame: the Whole-desktop overlay's window must be on screen
        // before its stream starts (the stream excludes it by window ID), so it shows this layer
        // before any frame exists, and the shader's output is transparent near p = 0 (premultiplied
        // alpha `smoothstep(0, 0.05, p)`), so the real content underneath shows through at rest.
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

    /// Starts a session, or continues the running one with the new source, display and motion.
    /// A `begin` during a clear cancels it: the clear's completions run with `finished == false`.
    ///
    /// `motion` (and the snapshot's `progressAt`) is called on the clock thread, once per
    /// display refresh, so it must be thread-safe and quick. Main thread.
    public func begin(source: LidFrameSource, display: CGDirectDisplayID,
                      motion: @escaping @Sendable () -> LidMotionSnapshot) {
        lock.lock()
        if let session {
            // Reuse the running session, cancelling its clear (even one already at p = 0).
            let cancelled = session.completions
            let retarget = session.display != display ? session.clock : nil
            if session.source !== source {
                session.sourceSwapped = true
            }
            session.source = source
            session.motion = motion
            session.display = display
            session.ending = nil
            session.completions = []
            session.finishing = false
            session.needsRedraw = true
            lock.unlock()
            retarget?.retarget(to: display)
            Self.deliver(cancelled, finished: false)
            return
        }
        lock.unlock()

        var created: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, renderer.device, nil, &created)
        guard let cache = created else { return }
        if layer.drawableSize.width < 1 || layer.drawableSize.height < 1 {
            layer.drawableSize = CGSize(width: layer.bounds.width * layer.contentsScale,
                                        height: layer.bounds.height * layer.contentsScale)
        }
        renderer.warmUp()
        let clock = makeClock(layer)
        // With `CVDisplayLink` the tick takes the drawable from the layer itself. The in-flight cap
        // keeps that from waiting in the usual case, but it can't see drawables the compositor
        // still holds (an occluded layer, Mission Control, a view just removed), so the wait is
        // bounded: `nextDrawable` gives nil after 1 s and the tick asks for a redraw. Without
        // the bound, `completeEnd` (main) would wait in `clock.stop()` for that tick forever.
        layer.allowsNextDrawableTimeout = !clock.pacesDrawables
        let perf = LidPerf.isEnabled ? LidPerfRecorder(mode: perfLabel) : nil
        lock.lock()
        sessionCounter += 1
        let session = Session(id: sessionCounter, clock: clock, cache: cache, display: display,
                              source: source, motion: motion, perf: perf)
        self.session = session
        // `framesInFlight` is not reset: earlier frames of this layer may still be on their way,
        // unless nothing has moved for a while (a presented handler was lost).
        if framesInFlight > 0, CACurrentMediaTime() - lastFrameActivity > Self.inFlightReconcileAfter {
            framesInFlight = 0
        }
        statistics = LidSurfaceStats()
        lock.unlock()
        clock.start(on: display) { [weak self, weak session] t in
            guard let self, let session else { return }
            self.tick(session, at: t)
        }
    }

    /// Clears to p = 0, then stops the clock and calls `completion(true)` on main; a later
    /// `begin` that cancels the clear calls it with false instead. Without a session it is
    /// called with true on the next main-queue turn. Main thread.
    public func end(completion: @escaping EndCompletion) {
        lock.lock()
        guard let session else {
            lock.unlock()
            Self.deliver([completion], finished: true)
            return
        }
        session.completions.append(completion)
        if session.ending != nil {
            lock.unlock()
            return
        }
        endCounter += 1
        let token = endCounter
        let from = statistics.lastProgress ?? 0
        session.ending = (token, CACurrentMediaTime(), from)
        let id = session.id
        lock.unlock()
        // The clock may stall (a hung compositor, a display gone): the end still completes.
        let deadline = Self.clearDuration * from + Self.endFallbackMargin
        DispatchQueue.main.asyncAfter(deadline: .now() + deadline) { [weak self] in
            self?.completeEnd(sessionID: id, token: token)
        }
    }

    private static func deliver(_ completions: [EndCompletion], finished: Bool) {
        guard !completions.isEmpty else { return }
        DispatchQueue.main.async {
            for completion in completions { completion(finished) }
        }
    }

    // MARK: - Clock thread

    private func tick(_ session: Session, at t: CFTimeInterval) {
        lock.lock()
        guard self.session === session, !session.finishing else {
            lock.unlock()
            return
        }
        session.ticking = true
        defer { endTick(session) }
        let motion = session.motion
        let source = session.source
        let ending = session.ending
        let inFlight = framesInFlight
        let needsRedraw = session.needsRedraw
        let sourceSwapped = session.sourceSwapped
        let observer = frameObserver
        lock.unlock()

        // The tick time: the presentation time minus the display lead (how far ahead the clock
        // asks, about 50 ms with CAMetalDisplayLink on the M3 Air), smoothed so the evaluation
        // times stay as evenly spaced as the presentation times.
        let measured = min(max(t - CACurrentMediaTime(), 0), Self.maxLead)
        let lead = session.lead.map { $0 + 0.1 * (measured - $0) } ?? measured
        session.lead = lead
        let tickTime = t - lead

        let snapshot = motion()
        var p: Double
        var defocus: Double?
        var tilt: Double?
        var referenceAngle: Double?
        if let stateAt = snapshot.stateAt {
            let state = stateAt(tickTime)
            p = state.progress
            defocus = state.defocus
            tilt = state.tilt.isFinite ? max(state.tilt, 0) : 0
            referenceAngle = state.referenceAngle.isFinite ? state.referenceAngle : LidVisualState.defaultReferenceAngle
        } else {
            p = snapshot.progressAt(tickTime)
            defocus = snapshot.defocusAt.map { $0(tickTime) }
        }
        p = p.isFinite ? min(max(p, 0), 1) : 0
        if let d = defocus { defocus = d.isFinite ? min(max(d, 0), 1) : 0 }
        if let ending {
            let ramp = ending.from > 0
                ? ending.from * (1 - (t - ending.start) / (Self.clearDuration * ending.from)) : 0
            let ramped = min(p, max(ramp, 0))
            // The defocus and tilt clear with the progress (as Mac Duo's clear scales them alike).
            if let d = defocus { defocus = p > 0 ? d * ramped / p : 0 }
            if let a = tilt { tilt = p > 0 ? a * ramped / p : 0 }
            p = ramped
            if p < 1e-4 {
                p = 0
                if defocus != nil { defocus = 0 }
                if tilt != nil { tilt = 0 }
            }
        }
        session.perf?.tick(at: t, effect: snapshot.effect.name)
        lock.lock()
        statistics.ticks += 1
        statistics.lastActive = snapshot.active
        statistics.lead = lead
        lock.unlock()

        let finalFrame = ending != nil && p == 0
        let token = ending?.token ?? 0
        let defocusMoved = defocus.map { d in session.lastDefocus.map { abs(d - $0) > Self.progressEpsilon } ?? true }
            ?? (session.lastDefocus != nil)
        let moved = (session.lastDrawn.map { abs(p - $0) > Self.progressEpsilon } ?? true) || defocusMoved
        let changed = moved || source.hasNewFrame || needsRedraw || (finalFrame && session.lastDrawn != 0)
        guard changed else {
            if finalFrame { finish(session, token: token) }
            return
        }
        guard session.clock.pacesDrawables || inFlight < Self.maxFramesInFlight else {
            // The glass is behind; skip this refresh rather than block. Can't draw the end frame
            // without the glass catching up, so a clear finishes without it.
            if finalFrame { finish(session, token: token) }
            return
        }
        CVMetalTextureCacheFlush(session.cache, 0)
        guard let frame = source.frame(forHostTime: t, cache: session.cache),
              let drawable = session.clock.nextDrawable(for: layer),
              let commandBuffer = renderer.queue.makeCommandBuffer() else {
            markNeedsRedraw(session)
            if finalFrame { finish(session, token: token) }
            return
        }
        commandBuffer.label = "Tesseract lid frame"
        let target = drawable.texture
        // The picture with the layer's aspect: cropped or letterboxed per the source's gravity.
        guard let picture = session.fitter.texture(for: frame, targetWidth: target.width, targetHeight: target.height,
                                                   commandBuffer: commandBuffer, renderer: renderer) else {
            markNeedsRedraw(session)
            if finalFrame { finish(session, token: token) }
            return
        }
        // The fade-in starts at the first frame's progress: a source whose first picture came late
        // (a video output's first buffer, a capture's first frame) still fades in from alpha 0
        // instead of popping in at full opacity.
        let fadeStart = session.fadeStart ?? min(p, 0.95)
        let uniforms = LidUniforms(
            progress: Float(p), blur: snapshot.blur ? LidRenderer.blurSoftness : 0,
            time: Float(t - session.start), defocus: defocus.map { Float($0) } ?? -1,
            resolution: SIMD2(Float(target.width), Float(target.height)),
            sourceSize: SIMD2(Float(picture.width), Float(picture.height)), fadeStart: Float(fadeStart),
            tilt: tilt.map { Float($0) } ?? -1,
            referenceAngle: Float(referenceAngle ?? LidVisualState.defaultReferenceAngle),
            perspective: LidRenderer.perspective(for: snapshot.effect))
        // The pyramid (for effects that read it) is rebuilt only for a picture it hasn't seen,
        // and at most every `pyramidRebuildInterval` while the source keeps changing (a new
        // source always rebuilds); a frame in between reuses the last one and asks for a redraw.
        // Effects (or moments) that read no pyramid just mark it stale.
        let readsPyramid = LidRenderer.pyramidLevelsNeeded(
            snapshot.effect, uniforms: uniforms, sourceWidth: picture.width, sourceHeight: picture.height) > 0
        let (sourceChanged, deferred) = Self.pyramidPlan(
            newPicture: frame.identity != session.pyramidIdentity, sourceSwapped: sourceSwapped,
            readsPyramid: readsPyramid, sinceLastBuild: t - session.pyramidBuiltAt)
        let levelsBefore = session.scratch.levelsEncoded
        let baseBuildsBefore = session.scratch.levelZeroEncodes
        guard renderer.encode(into: commandBuffer, source: picture, sourceChanged: sourceChanged,
                              target: target, effect: snapshot.effect, uniforms: uniforms,
                              scratch: session.scratch) else {
            markNeedsRedraw(session)
            if finalFrame { finish(session, token: token) }
            return
        }
        observer?(commandBuffer, target)
        session.fadeStart = fadeStart
        let levelsEncoded = session.scratch.levelsEncoded - levelsBefore
        let rebuiltBase = session.scratch.levelZeroEncodes > baseBuildsBefore
        // Level 0 always comes from this frame's picture; extra levels added for a growing blur
        // come from the picture already there, so only a level-0 build restarts the rate cap.
        if sourceChanged || rebuiltBase { session.pyramidIdentity = frame.identity }
        if rebuiltBase { session.pyramidBuiltAt = t }
        lock.lock()
        // Cleared only if no begin swapped the source again since this tick read the flag.
        if sourceSwapped, session.source === source { session.sourceSwapped = false }
        framesInFlight += 1
        lastFrameActivity = CACurrentMediaTime()
        statistics.drawnFrames += 1
        statistics.lastProgress = p
        statistics.lastDefocus = defocus
        statistics.lastTilt = tilt
        statistics.lastReferenceAngle = referenceAngle
        statistics.fadeStart = fadeStart
        statistics.pyramidLevelsEncoded += levelsEncoded
        if deferred { statistics.pyramidReuses += 1 }
        // A deferred rebuild draws again next refresh, so the newest picture gets its pyramid.
        session.needsRedraw = deferred
        // A `begin` that raced this tick cancelled the clear: this frame is no longer the last.
        let stillEnding = finalFrame && session.ending?.token == token
        if stillEnding { session.finishing = true }
        lock.unlock()
        let id = session.id
        let perf = session.perf
        let drawnProgress = p
        drawable.addPresentedHandler { [weak self] presented in
            perf?.presented(at: presented.presentedTime, progress: drawnProgress)
            self?.presented(sessionID: id, at: presented.presentedTime, endToken: stillEnding ? token : nil)
        }
        if let perf {
            perf.drawn()
            commandBuffer.addCompletedHandler { buffer in perf.gpu(buffer.gpuEndTime - buffer.gpuStartTime) }
        }
        // The source's texture (and its CVMetalTexture) must outlive the GPU work that reads it.
        let holder = KeepAlive(frame.keepAlive)
        commandBuffer.addCompletedHandler { _ in withExtendedLifetime(holder) {} }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        session.lastDrawn = p
        session.lastDefocus = defocus
        if stillEnding {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.presentFallback) { [weak self] in
                self?.completeEnd(sessionID: id, token: token)
            }
        }
    }

    /// Whether this frame rebuilds the blur pyramid (`rebuild`: the renderer is told the source
    /// changed) or draws with the last one and redraws next refresh (`deferred`): a new picture
    /// rebuilds at most every `pyramidRebuildInterval`, a new source always, and a frame that
    /// reads no pyramid just marks it stale.
    static func pyramidPlan(newPicture: Bool, sourceSwapped: Bool, readsPyramid: Bool,
                            sinceLastBuild: CFTimeInterval) -> (rebuild: Bool, deferred: Bool) {
        let rebuild = sourceSwapped || (newPicture && (!readsPyramid || sinceLastBuild >= pyramidRebuildInterval))
        return (rebuild, newPicture && !rebuild)
    }

    private func markNeedsRedraw(_ session: Session) {
        lock.lock()
        session.needsRedraw = true
        lock.unlock()
    }

    /// Any thread: a drawn frame reached the glass (or was dropped: time 0).
    private func presented(sessionID: Int, at time: CFTimeInterval, endToken: Int?) {
        lock.lock()
        framesInFlight = max(0, framesInFlight - 1)
        lastFrameActivity = CACurrentMediaTime()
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
        if let endToken {
            DispatchQueue.main.async { [weak self] in self?.completeEnd(sessionID: sessionID, token: endToken) }
        }
    }

    /// Clock thread: the clear is over without a frame to wait for.
    private func finish(_ session: Session, token: Int) {
        lock.lock()
        guard self.session === session, !session.finishing, session.ending?.token == token else {
            lock.unlock()
            return
        }
        session.finishing = true
        let id = session.id
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.completeEnd(sessionID: id, token: token) }
    }

    /// Clock thread, at the end of every tick that drew or tried to: frees the session's resources
    /// if its end came meanwhile (see `completeEnd`).
    private func endTick(_ session: Session) {
        lock.lock()
        session.ticking = false
        let release = session.releaseAfterTick
        session.releaseAfterTick = false
        lock.unlock()
        if release { Self.releaseResources(of: session) }
    }

    private static func releaseResources(of session: Session) {
        session.scratch.release()
        session.fitter.release()
        CVMetalTextureCacheFlush(session.cache, 0)
    }

    // MARK: - Main thread

    /// Ends the session if `token` is still its running `end` (not cancelled by a `begin`, not
    /// completed already): stops the clock (synchronously), drops the session's resources, then
    /// runs the completions. Always called from a main-queue block, never from `begin` or `end`.
    private func completeEnd(sessionID: Int, token: Int) {
        lock.lock()
        guard let session, session.id == sessionID, session.ending?.token == token else {
            lock.unlock()
            return
        }
        self.session = nil
        let completions = session.completions
        session.completions = []
        lock.unlock()
        session.clock.stop()
        session.perf?.finish()
        // `stop()` waits for a tick in flight, up to a backstop (`CVDisplayLinkClock`). If that ran
        // out, the tick is still drawing with the scratch and the fitter: it frees them itself
        // when it is done, instead of racing this.
        lock.lock()
        let ticking = session.ticking
        if ticking {
            session.releaseAfterTick = true
            statistics.releasesDeferredToTick += 1
        }
        lock.unlock()
        if ticking {
            LidRenderer.log.error("lid surface: ended while a tick was still drawing; its resources are freed when it finishes")
        } else {
            Self.releaseResources(of: session)
        }
        for completion in completions { completion(true) }
    }
}

/// Keeps an object alive until a command buffer completes. Only retained and released across
/// threads, never read.
private final class KeepAlive: @unchecked Sendable {
    let object: AnyObject
    init(_ object: AnyObject) { self.object = object }
}

/// An `NSView` that hosts a surface's layer and keeps its drawable size in step with the view's
/// size and backing scale, times `resolutionScale` (below 1 when the source has fewer pixels than
/// the screen: Core Animation scales the drawable up to the view). Main thread.
public final class LidSurfaceView: NSView {
    public let surface: LidSurface
    public let resolutionScale: CGFloat

    public init(surface: LidSurface, frame: NSRect, resolutionScale: CGFloat = 1) {
        self.surface = surface
        self.resolutionScale = min(max(resolutionScale, 0.1), 1)
        super.init(frame: frame)
        layer = surface.layer
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        updateDrawableSize()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The lowest scale `resolutionScale(shownWidth:…)` gives: the Whole-desktop surface's (the
    /// capture's half resolution), so an effect's own detail (cracks, glyphs, scan-lines) is never
    /// drawn coarser than in that mode.
    public static let minimumSourceScale: CGFloat = 0.5

    /// The drawable scale for a source shown at `shownWidth` × `shownHeight` pixels (turned and
    /// pixel-aspect-corrected) with `gravity` on a view of `viewWidth` × `viewHeight` pixels: the
    /// source's pixels per screen pixel once it covers (or fits in) the view, at most 1 and at least
    /// `minimumSourceScale`. More pixels than the source has add GPU work but no detail; Core
    /// Animation scales the drawable up to the view, as the player layer scales the video, so the
    /// fade-in still blends like with like. 1 when a size is unknown (0).
    public static func resolutionScale(shownWidth: Double, shownHeight: Double, gravity: LidSourceGravity,
                                       viewWidth: Double, viewHeight: Double) -> CGFloat {
        guard shownWidth > 0, shownHeight > 0, viewWidth > 0, viewHeight > 0,
              shownWidth.isFinite, shownHeight.isFinite else { return 1 }
        let across = shownWidth / viewWidth, down = shownHeight / viewHeight
        // Aspect fill crops the overflow, so the limiting axis is the smaller ratio; fit and
        // stretch show the whole picture, the larger ratio keeps every source pixel.
        let density = gravity == .aspectFill ? min(across, down) : max(across, down)
        return CGFloat(min(1, max(Double(minimumSourceScale), density)))
    }

    public override func layout() {
        super.layout()
        updateDrawableSize()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDrawableSize()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        surface.layer.contentsScale = scale
        let pixels = scale * resolutionScale
        surface.layer.drawableSize = CGSize(width: (bounds.width * pixels).rounded(),
                                            height: (bounds.height * pixels).rounded())
    }
}
