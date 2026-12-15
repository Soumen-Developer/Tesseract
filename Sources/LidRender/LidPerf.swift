import Foundation
import os
import QuartzCore

/// `--lid-perf`: smoothness numbers for every lid session, in the unified log (subsystem
/// `io.github.soumen-developer.tesseract`, category `perf`, public).
///
/// While a session runs, each surface logs one line per second of presentation time:
///
///     perf mode=… effect=… frames=… drawn=… ticks=… p50ms=… p95ms=… stalls=… velCV=… gpuMs=…/… mainBlockedPct=… mainMaxMs=…
///
/// and, when the session ends, one `perf session …` line with the same fields over the whole
/// session (plus `moving=` and `stallPct=`). The fields:
/// - `frames`: frames that reached the glass (`presentedTime` > 0); `drawn`: frames committed;
///   `ticks`: display-clock ticks (a stalled clock shows as ticks stopping).
/// - `p50ms`/`p95ms`: the interval between consecutive presented frames while moving (both
///   neighbouring steps change the progress).
/// - `stalls`: those intervals longer than 1.5 refresh periods.
/// - `velCV`: the stutter investigation's velocity CV: progress change per refresh between
///   presented frames, in chunks of 30 steps (0.5 s at 60 Hz), the coefficient of variation of
///   each chunk whose mean step is over 0.0008, the median of those (`-` when nothing moved).
/// - `gpuMs`: GPU time per command buffer (`gpuEndTime − gpuStartTime`), p50/p95.
/// - `mainBlockedPct`: a heartbeat posts to the main queue every 10 ms (one probe in flight at a
///   time); the summed probe latencies over the span. `mainMaxMs` is the longest probe.
///
/// Off (the default), none of it exists: no heartbeat timer, no completed handler for GPU
/// times, no per-frame bookkeeping. On, it costs a 100 Hz background timer and a few array
/// appends per frame, and only while a session runs.
public enum LidPerf {
    /// Set once at launch (`--lid-perf`), before any session begins.
    public static var isEnabled = false

    static let log = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "perf")

    /// A frame on the glass: when, and the progress it was drawn with.
    public struct Present: Equatable, Sendable {
        public var time: CFTimeInterval
        public var progress: Double
        public init(time: CFTimeInterval, progress: Double) {
            self.time = time
            self.progress = progress
        }
    }

    public struct Summary: Equatable, Sendable {
        public var frames = 0
        /// Present intervals counted as moving (see `summarize`).
        public var movingIntervals = 0
        public var p50Ms: Double?
        public var p95Ms: Double?
        public var stalls = 0
        public var velocityCV: Double?
        public var gpuP50Ms: Double?
        public var gpuP95Ms: Double?
        public var stallPct: Double {
            movingIntervals > 0 ? 100 * Double(stalls) / Double(movingIntervals) : 0
        }
    }

    /// A progress step below this is "not moving".
    static let movingEpsilon = 1e-4
    /// Steps per velocity-CV chunk (0.5 s at 60 Hz), and the smallest mean step a chunk needs.
    static let chunk = 30
    static let chunkMinimumMean = 0.0008

    /// The numbers for presented frames (any order; `anchor`, the last frame before them, if
    /// any, only gives the first step), the refresh period (s) and GPU times (s).
    public static func summarize(_ presents: [Present], anchor: Present? = nil, refresh: Double,
                                 gpu: [Double]) -> Summary {
        var summary = Summary()
        summary.frames = presents.count
        let frames = (anchor.map { [$0] } ?? []) + presents.sorted { $0.time < $1.time }
        let period = refresh > 0.001 ? refresh : 1.0 / 60
        // Steps between consecutive frames: the interval and the progress change per refresh.
        var intervals: [Double] = []
        var moved: [Bool] = []
        var velocities: [Double] = []
        for (a, b) in zip(frames, frames.dropFirst()) {
            let dt = b.time - a.time
            let refreshes = max(1, (dt / period).rounded())
            intervals.append(dt)
            moved.append(abs(b.progress - a.progress) > movingEpsilon)
            velocities.append((b.progress - a.progress) / refreshes)
        }
        // A moving interval: this step and the one before both change the progress, so the first
        // frame after a hold (or before the first) isn't counted as a stall.
        var moving: [Double] = []
        for i in intervals.indices where i > 0 && moved[i] && moved[i - 1] {
            moving.append(intervals[i])
            if intervals[i] > 1.5 * period { summary.stalls += 1 }
        }
        summary.movingIntervals = moving.count
        summary.p50Ms = percentile(moving, 0.5).map { $0 * 1000 }
        summary.p95Ms = percentile(moving, 0.95).map { $0 * 1000 }
        var cvs: [Double] = []
        var start = 0
        while start + chunk <= velocities.count {
            let window = velocities[start..<start + chunk]
            let mean = window.reduce(0, +) / Double(chunk)
            if abs(mean) > chunkMinimumMean {
                let variance = window.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(chunk)
                cvs.append(variance.squareRoot() / abs(mean))
            }
            start += chunk
        }
        summary.velocityCV = median(cvs)
        summary.gpuP50Ms = percentile(gpu, 0.5).map { $0 * 1000 }
        summary.gpuP95Ms = percentile(gpu, 0.95).map { $0 * 1000 }
        return summary
    }

    /// The analyser's percentile: the sorted value at `⌊q·n⌋` (nil when empty).
    static func percentile(_ values: [Double], _ q: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(q * Double(sorted.count)))]
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }

    /// The median spacing of display-clock ticks (their target times), within 4–50 ms; 1/60 s
    /// without enough ticks.
    static func refreshPeriod(_ ticks: [CFTimeInterval]) -> Double {
        let deltas = zip(ticks, ticks.dropFirst()).map { $1 - $0 }.filter { $0 > 0.004 && $0 < 0.05 }
        return median(deltas) ?? 1.0 / 60
    }

    static func format(_ summary: Summary, mainBlockedPct: Double, mainMaxMs: Double) -> String {
        func ms(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "-" }
        let cv = summary.velocityCV.map { String(format: "%.3f", $0) } ?? "-"
        return "frames=\(summary.frames) p50ms=\(ms(summary.p50Ms)) p95ms=\(ms(summary.p95Ms)) "
            + "stalls=\(summary.stalls) velCV=\(cv) gpuMs=\(ms(summary.gpuP50Ms))/\(ms(summary.gpuP95Ms)) "
            + String(format: "mainBlockedPct=%.2f mainMaxMs=%.1f", mainBlockedPct, mainMaxMs)
    }
}

/// One session's `--lid-perf` bookkeeping. `tick` and `drawn` come from the clock thread,
/// `presented` and `gpu` from Metal's threads, `finish` from main; one lock covers it all.
final class LidPerfRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private let mode: String
    private var effect = ""
    private var finished = false
    private let heartbeat: LidPerfHeartbeat
    // The current one-second window (presentation time).
    private var windowStart: CFTimeInterval?
    private var windowTicks: [CFTimeInterval] = []
    private var windowGPU: [Double] = []
    private var windowDrawn = 0
    private var windowMark: LidPerfHeartbeat.Mark
    /// Presents not yet assigned to a window (they arrive a frame or more after their tick).
    private var pending: [LidPerf.Present] = []
    private var anchor: LidPerf.Present?
    // The whole session.
    private var allPresents: [LidPerf.Present] = []
    private var allGPU: [Double] = []
    private var allTicks: [CFTimeInterval] = []
    private var totalDrawn = 0
    private let sessionMark: LidPerfHeartbeat.Mark
    private let sessionStart = CACurrentMediaTime()

    /// Presents later than this after their window's end are counted in the next one.
    static let presentGrace: CFTimeInterval = 0.15

    init(mode: String, heartbeat: LidPerfHeartbeat = .shared) {
        self.mode = mode
        self.heartbeat = heartbeat
        heartbeat.retain()
        let mark = heartbeat.mark()
        windowMark = mark
        sessionMark = mark
    }

    /// Clock thread, every tick: `t` is the frame's target presentation time.
    func tick(at t: CFTimeInterval, effect: String) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        self.effect = effect
        windowTicks.append(t)
        allTicks.append(t)
        let start = windowStart ?? t
        windowStart = start
        if t >= start + 1 + Self.presentGrace { flushWindow(end: start + 1) }
    }

    /// Clock thread: a frame was committed.
    func drawn() {
        lock.lock()
        defer { lock.unlock() }
        windowDrawn += 1
        totalDrawn += 1
    }

    /// Any thread: a drawn frame reached the glass (`time` > 0) or was dropped (0).
    func presented(at time: CFTimeInterval, progress: Double) {
        guard time > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        let present = LidPerf.Present(time: time, progress: progress)
        pending.append(present)
        allPresents.append(present)
    }

    /// Any thread: one command buffer's GPU time (s).
    func gpu(_ seconds: Double) {
        guard seconds > 0, seconds < 1 else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        windowGPU.append(seconds)
        allGPU.append(seconds)
    }

    /// Main: the session ended. Logs the last (partial) window and the session line.
    func finish() {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        // The last, partial window (logged only if it spans a quarter second; the session line
        // counts everything).
        if let start = windowStart {
            let end = max(pending.map(\.time).max() ?? start, windowTicks.last ?? start) + 1e-6
            flushWindow(end: end, log: end - start >= 0.25)
        }
        finished = true
        let refresh = LidPerf.refreshPeriod(allTicks)
        let summary = LidPerf.summarize(allPresents, refresh: refresh, gpu: allGPU)
        let span = CACurrentMediaTime() - sessionStart
        let (blocked, longest) = heartbeat.since(sessionMark)
        let line = "perf session mode=\(mode) effect=\(effect) seconds=\(String(format: "%.1f", span)) "
            + "drawn=\(totalDrawn) ticks=\(allTicks.count) moving=\(summary.movingIntervals) "
            + String(format: "stallPct=%.2f refreshMs=%.2f ", summary.stallPct, refresh * 1000)
            + LidPerf.format(summary, mainBlockedPct: span > 0 ? 100 * blocked / span : 0, mainMaxMs: longest * 1000)
        lock.unlock()
        heartbeat.release()
        LidPerf.log.log("\(line, privacy: .public)")
    }

    /// Lock held: logs the window [windowStart, end) and starts the next one at `end`.
    private func flushWindow(end: CFTimeInterval, log: Bool = true) {
        guard let start = windowStart else { return }
        let inWindow = pending.filter { $0.time < end }
        pending.removeAll { $0.time < end }
        let refresh = LidPerf.refreshPeriod(windowTicks)
        let summary = LidPerf.summarize(inWindow, anchor: anchor, refresh: refresh, gpu: windowGPU)
        if let last = inWindow.max(by: { $0.time < $1.time }) { anchor = last }
        let span = max(end - start, 0.001)
        let (blocked, longest) = heartbeat.since(windowMark)
        let line = "perf mode=\(mode) effect=\(effect) drawn=\(windowDrawn) ticks=\(windowTicks.count) "
            + LidPerf.format(summary, mainBlockedPct: min(100, 100 * blocked / span), mainMaxMs: longest * 1000)
        if log { LidPerf.log.log("\(line, privacy: .public)") }
        windowStart = end
        windowTicks.removeAll(keepingCapacity: true)
        windowGPU.removeAll(keepingCapacity: true)
        windowDrawn = 0
        windowMark = heartbeat.mark()
    }
}

/// `--lid-perf`'s main-thread heartbeat: while any session records, a background timer posts a
/// probe to the main queue every 10 ms (never more than one in flight) and sums how long each
/// waited. Not running otherwise.
final class LidPerfHeartbeat: @unchecked Sendable {
    static let shared = LidPerfHeartbeat()
    static let interval: DispatchTimeInterval = .milliseconds(10)

    struct Mark {
        let blocked: Double
        let probes: Int
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "Tesseract lid perf heartbeat", qos: .userInteractive)
    private var users = 0
    private var timer: DispatchSourceTimer?
    private var inFlight = false
    /// Summed probe latency (s) and every probe's latency, in order (the longest since a mark).
    private var blocked: Double = 0
    private var latencies: [Double] = []

    func retain() {
        lock.lock()
        defer { lock.unlock() }
        users += 1
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + Self.interval, repeating: Self.interval, leeway: .milliseconds(1))
        source.setEventHandler { [weak self] in self?.probe() }
        timer = source
        source.resume()
    }

    func release() {
        lock.lock()
        defer { lock.unlock() }
        users = max(0, users - 1)
        guard users == 0 else { return }
        timer?.cancel()
        timer = nil
        latencies.removeAll()
        blocked = 0
    }

    /// The heartbeat timer exists (tests).
    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timer != nil
    }

    func mark() -> Mark {
        lock.lock()
        defer { lock.unlock() }
        return Mark(blocked: blocked, probes: latencies.count)
    }

    /// Blocked seconds and the longest probe since `mark`.
    func since(_ mark: Mark) -> (blocked: Double, longest: Double) {
        lock.lock()
        defer { lock.unlock() }
        let from = min(mark.probes, latencies.count)
        return (max(0, blocked - mark.blocked), latencies[from...].max() ?? 0)
    }

    private func probe() {
        lock.lock()
        guard !inFlight, timer != nil else {
            lock.unlock()
            return
        }
        inFlight = true
        lock.unlock()
        let sent = CACurrentMediaTime()
        DispatchQueue.main.async { [weak self] in
            let latency = CACurrentMediaTime() - sent
            guard let self else { return }
            self.lock.lock()
            self.inFlight = false
            if self.timer != nil {
                self.blocked += latency
                self.latencies.append(latency)
            }
            self.lock.unlock()
        }
    }
}
