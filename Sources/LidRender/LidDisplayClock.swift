import CoreGraphics
import CoreVideo
import Foundation
import os
import QuartzCore

/// One tick per display refresh while a lid session runs.
///
/// - `tick` runs on the clock's own thread, never on main, with the time (seconds,
///   `CACurrentMediaTime` base) at which the frame drawn now is expected on the glass.
/// - `stop()` is synchronous and idempotent: once it returns, no tick is running and none will
///   start (`CVDisplayLink` waits at most `stopWaitLimit` for a tick in flight, then logs).
///   Calling it from inside `tick` stops the clock without waiting for itself.
/// - `nextDrawable(for:)`, called from inside `tick`, gives the drawable for this refresh. The
///   default takes one from the layer; `CAMetalDisplayLink` hands its own.
/// - `retarget(to:)` moves a running clock to another display (`CVDisplayLink`); clocks that
///   follow their layer's screen (`CAMetalDisplayLink`) ignore it.
/// - `pacesDrawables`: the clock itself only ticks when a drawable is free (`CAMetalDisplayLink`),
///   so the surface needn't hold back frames to keep `nextDrawable` from blocking.
public protocol LidDisplayClock: AnyObject {
    func start(on display: CGDirectDisplayID, _ tick: @escaping (_ targetPresentationTime: CFTimeInterval) -> Void)
    func stop()
    func nextDrawable(for layer: CAMetalLayer) -> CAMetalDrawable?
    func retarget(to display: CGDirectDisplayID)
    var pacesDrawables: Bool { get }
}

public extension LidDisplayClock {
    func nextDrawable(for layer: CAMetalLayer) -> CAMetalDrawable? { layer.nextDrawable() }
    func retarget(to display: CGDirectDisplayID) {}
    var pacesDrawables: Bool { false }
}

/// Makes the display clock for a surface's layer: `CAMetalDisplayLink` on macOS 14 and later
/// (it follows the layer's screen and hands out its drawables), `CVDisplayLink` on macOS 13
/// (synced to the given display).
public enum LidDisplayClocks {
    public static func make(for layer: CAMetalLayer) -> LidDisplayClock {
        if #available(macOS 14, *) { return MetalDisplayLinkClock(layer: layer) }
        return CVDisplayLinkClock()
    }

    static func seconds(hostTime: UInt64) -> CFTimeInterval {
        CFTimeInterval(hostTime) * timebase
    }

    private static let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()

    static let log = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "lid")
}

// MARK: - macOS 13: CVDisplayLink

/// Ticks on CoreVideo's display-link thread. A recursive lock is held while a tick runs, so
/// `stop()` can wait for one in flight (and returns at once when called from the tick itself).
final class CVDisplayLinkClock: LidDisplayClock, @unchecked Sendable {
    private let lock = NSLock()
    private let tickLock = NSRecursiveLock()
    private var link: CVDisplayLink?
    private var tick: ((CFTimeInterval) -> Void)?

    func start(on display: CGDirectDisplayID, _ tick: @escaping (CFTimeInterval) -> Void) {
        stop()
        var created: CVDisplayLink?
        guard CVDisplayLinkCreateWithCGDisplay(display, &created) == kCVReturnSuccess, let link = created else {
            LidDisplayClocks.log.error("lid clock: no CVDisplayLink for display \(display, privacy: .public)")
            return
        }
        lock.lock()
        self.link = link
        self.tick = tick
        lock.unlock()
        CVDisplayLinkSetOutputHandler(link) { [weak self] _, _, outputTime, _, _ in
            self?.fire(hostTime: outputTime.pointee.hostTime)
            return kCVReturnSuccess
        }
        CVDisplayLinkStart(link)
    }

    func retarget(to display: CGDirectDisplayID) {
        lock.lock()
        let link = self.link
        lock.unlock()
        guard let link else { return }
        if CVDisplayLinkSetCurrentCGDisplay(link, display) != kCVReturnSuccess {
            LidDisplayClocks.log.error("lid clock: couldn't move the CVDisplayLink to display \(display, privacy: .public)")
        }
    }

    private func fire(hostTime: UInt64) {
        tickLock.lock()
        defer { tickLock.unlock() }
        lock.lock()
        let tick = self.tick
        lock.unlock()
        tick?(LidDisplayClocks.seconds(hostTime: hostTime))
    }

    func stop() {
        lock.lock()
        let link = self.link
        self.link = nil
        tick = nil
        lock.unlock()
        guard let link else { return }
        CVDisplayLinkStop(link)
        // Wait for a tick in flight (no wait on the clock thread itself: the lock is recursive).
        // A tick is bounded (the surface's layer gives up on `nextDrawable` after 1 s), so this
        // wait is too; the deadline is a backstop that keeps main from hanging if it ever isn't.
        if tickLock.lock(before: Date(timeIntervalSinceNow: Self.stopWaitLimit)) {
            tickLock.unlock()
        } else {
            LidDisplayClocks.log.error("lid clock: a tick still running after \(Self.stopWaitLimit, privacy: .public) s; stopped without waiting for it")
        }
    }

    /// The longest `stop()` waits for a tick in flight.
    static let stopWaitLimit: TimeInterval = 2
}

// MARK: - macOS 14+: CAMetalDisplayLink

/// A `CAMetalDisplayLink` on the surface's layer, scheduled on a dedicated thread's run loop.
/// Each update carries the drawable and its target presentation time; `nextDrawable(for:)`
/// returns that drawable (once) instead of asking the layer for another.
@available(macOS 14, *)
final class MetalDisplayLinkClock: NSObject, LidDisplayClock, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    /// Frames between an update and its presentation: the shortest queue, as the stutter
    /// investigation recommends.
    static let frameLatency: Float = 1

    private weak var layer: CAMetalLayer?
    private let lock = NSLock()
    private var tick: ((CFTimeInterval) -> Void)?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var finished: DispatchSemaphore?
    /// Clock thread only.
    private var pendingDrawable: CAMetalDrawable?

    init(layer: CAMetalLayer) {
        self.layer = layer
        super.init()
    }

    func start(on display: CGDirectDisplayID, _ tick: @escaping (CFTimeInterval) -> Void) {
        stop()
        guard let layer else { return }
        let ready = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        lock.lock()
        self.tick = tick
        self.finished = finished
        lock.unlock()
        let thread = Thread { [weak self] in
            let link = CAMetalDisplayLink(metalLayer: layer)
            link.preferredFrameLatency = Self.frameLatency
            link.delegate = self
            link.add(to: .current, forMode: .default)
            self?.lock.lock()
            self?.runLoop = CFRunLoopGetCurrent()
            self?.lock.unlock()
            ready.signal()
            CFRunLoopRun()
            link.invalidate()
            finished.signal()
        }
        thread.name = "Tesseract lid clock"
        thread.qualityOfService = .userInteractive
        lock.lock()
        self.thread = thread
        lock.unlock()
        thread.start()
        ready.wait()
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        lock.lock()
        let tick = self.tick
        lock.unlock()
        guard let tick else { return }
        pendingDrawable = update.drawable
        tick(update.targetPresentationTimestamp)
        pendingDrawable = nil
    }

    var pacesDrawables: Bool { true }

    func nextDrawable(for layer: CAMetalLayer) -> CAMetalDrawable? {
        defer { pendingDrawable = nil }
        return pendingDrawable
    }

    func stop() {
        lock.lock()
        let runLoop = self.runLoop
        let thread = self.thread
        let finished = self.finished
        self.runLoop = nil
        self.thread = nil
        self.finished = nil
        tick = nil
        lock.unlock()
        guard let runLoop else { return }
        // The run loop returns after the update in flight; the thread then invalidates the link.
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(runLoop) }
        CFRunLoopWakeUp(runLoop)
        if thread != Thread.current { finished?.wait() }
    }
}
