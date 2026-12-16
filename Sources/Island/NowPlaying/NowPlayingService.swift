import Foundation
import OSLog
import TesseractCore

private let serviceLog = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "island")

public enum NowPlayingSourceKind: Equatable { case off, allApps, spotifyAndMusic }

/// Restart back-off for the helper stream: 1 s, 5 s, 30 s; the fourth exit within the window means
/// "give up and use the fallback".
struct HelperRestartPolicy {
    enum Decision: Equatable { case restart(after: TimeInterval), fallback }

    let delays: [TimeInterval]
    let window: TimeInterval
    let maxExits: Int
    private var exits: [Date] = []

    init(delays: [TimeInterval] = [1, 5, 30], window: TimeInterval = 600, maxExits: Int = 4) {
        self.delays = delays; self.window = window; self.maxExits = maxExits
    }

    mutating func exited(at now: Date) -> Decision {
        exits.removeAll { now.timeIntervalSince($0) > window }
        exits.append(now)
        if exits.count >= maxExits { return .fallback }
        return .restart(after: delays[min(exits.count - 1, delays.count - 1)])
    }
}

/// Now Playing for the island: the helper's stream (any app), or the Spotify and Music fallback.
/// Also tracks which controls failed for the current player, so the island can hide them.
@MainActor
public final class NowPlayingService: ObservableObject {
    struct Timings {
        var verifyWindow: TimeInterval = 1
        var restartDelays: [TimeInterval] = [1, 5, 30]
        var restartWindow: TimeInterval = 600
        var selfTestRetryDelay: TimeInterval = 1
        init(verifyWindow: TimeInterval = 1, restartDelays: [TimeInterval] = [1, 5, 30],
             restartWindow: TimeInterval = 600, selfTestRetryDelay: TimeInterval = 1) {
            self.verifyWindow = verifyWindow; self.restartDelays = restartDelays
            self.restartWindow = restartWindow; self.selfTestRetryDelay = selfTestRetryDelay
        }
    }

    @Published public private(set) var info: NowPlayingInfo?
    @Published public private(set) var source: NowPlayingSourceKind = .off
    @Published public private(set) var hiddenCommands: Set<NowPlayingCommand> = []
    @Published public private(set) var seekHidden = false

    private let location: HelperLocation?
    private let clock: () -> Date
    private let timings: Timings
    private let runScript: (String) async -> Bool
    private var helper: NowPlayingHelper?
    private var parser = NowPlayingStreamParser()
    private var restartPolicy: HelperRestartPolicy
    private var fallback: FallbackSource?
    private var startTask: Task<Void, Never>?
    private var restartTask: Task<Void, Never>?
    private var generation = 0
    private var hiddenBundle: String?
    /// Each control press gets the next number; a check whose press isn't the latest is skipped.
    private var latestPress = 0
    /// Failed presses in a row per command, for `failurePlayer`; a command is hidden at two.
    private var failureRuns: [NowPlayingCommand: Int] = [:]
    private var failurePlayer: String?
    static let failuresToHide = 2
    /// Set once the helper is given up on (two failed self-tests, or too many exits); kept across
    /// stop() and start() so the fallback stays until the next launch.
    private var helperGivenUp = false

    public convenience init(helperLocation: HelperLocation?, clock: @escaping () -> Date = Date.init) {
        self.init(helperLocation: helperLocation, clock: clock, timings: Timings(),
                  runScript: { await FallbackSource.runAppleScript($0) })
    }

    init(helperLocation: HelperLocation?, clock: @escaping () -> Date = Date.init, timings: Timings,
         runScript: @escaping (String) async -> Bool) {
        self.location = helperLocation
        self.clock = clock
        self.timings = timings
        self.runScript = runScript
        self.restartPolicy = HelperRestartPolicy(delays: timings.restartDelays, window: timings.restartWindow)
    }

    public var helperPID: pid_t? { helper?.streamPID }

    // MARK: Lifecycle

    public func start() {
        guard source == .off, startTask == nil else { return }
        generation += 1
        let gen = generation
        guard let location, !helperGivenUp else { useFallback(); return }
        startTask = Task { [weak self] in
            // Before any helper of this service exists, so nothing is excluded.
            await Task.detached { NowPlayingHelper.killLeftovers(matching: location) }.value
            guard let self, self.generation == gen else { return }
            let helper = NowPlayingHelper(location: location)
            var ok = await helper.selfTest()
            if !ok, self.generation == gen {
                try? await Task.sleep(nanoseconds: UInt64(self.timings.selfTestRetryDelay * 1e9))
                if self.generation == gen { ok = await helper.selfTest() }
            }
            guard self.generation == gen else { return }
            self.startTask = nil
            if ok {
                self.helper = helper
                self.source = .allApps
                self.beginStream()
            } else {
                serviceLog.error("music helper self-test failed twice; using the Spotify and Music fallback")
                self.helperGivenUp = true
                self.useFallback()
            }
        }
    }

    public func stop() {
        generation += 1
        startTask?.cancel(); startTask = nil
        restartTask?.cancel(); restartTask = nil
        helper?.stop(); helper = nil
        fallback?.stop(); fallback = nil
        parser = NowPlayingStreamParser()
        source = .off
        info = nil
        resetHidden()
        failureRuns = [:]; failurePlayer = nil
    }

    private func beginStream() {
        guard source == .allApps, let helper else { return }
        let gen = generation
        parser = NowPlayingStreamParser()
        helper.startStream(
            onLine: { [weak self] line in
                guard let self, self.generation == gen else { return }
                self.ingest(line: line)
            },
            onExit: { [weak self] status in
                guard let self, self.generation == gen else { return }
                self.streamExited(status)
            })
    }

    func streamExited(_ status: Int32) {
        guard source == .allApps else { return }
        switch restartPolicy.exited(at: clock()) {
        case .restart(let delay):
            serviceLog.error("music helper exited (\(status)); restarting in \(delay, privacy: .public) s")
            let gen = generation
            restartTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
                guard let self, !Task.isCancelled, self.generation == gen else { return }
                self.restartTask = nil
                self.beginStream()
            }
        case .fallback:
            serviceLog.error("music helper keeps exiting; using the Spotify and Music fallback")
            helperGivenUp = true
            helper?.stop(); helper = nil
            useFallback()
        }
    }

    private func useFallback() {
        source = .spotifyAndMusic
        setInfo(nil)
        if fallback == nil {
            fallback = FallbackSource { [weak self] player, userInfo in
                self?.ingestFallback(userInfo: userInfo, player: player)
            }
        }
        fallback?.start()
    }

    /// Test hook: behave as if the helper stream were running (no process).
    func adoptAllAppsForTesting() { source = .allApps }

    // MARK: Data

    /// Test hook: feed a helper line as if streamed.
    func ingest(line: String) {
        guard source == .allApps else { return }  // late lines after stop() or a fallback switch
        if parser.consume(line: line) { setInfo(parser.current) }
    }

    func ingestFallback(userInfo: [AnyHashable: Any], player: FallbackPlayer) {
        guard source == .spotifyAndMusic else { return }
        // Spotify and Music both post; the newest message wins. A Stopped message from the other
        // app must not clear a track that the first app is playing.
        let next = FallbackNowPlaying.info(from: userInfo, player: player, now: clock())
        if next == nil, let current = info, current.bundleID != player.rawValue { return }
        if next != info { setInfo(next) }
    }

    private func setInfo(_ next: NowPlayingInfo?) {
        if let bundle = next?.bundleID, bundle != hiddenBundle { resetHidden() }
        info = next
    }

    private func resetHidden() {
        if !hiddenCommands.isEmpty { hiddenCommands = [] }
        if seekHidden { seekHidden = false }
        hiddenBundle = nil
    }

    // MARK: Controls

    /// Sends a control, then checks that the player reacted within `verifyWindow`. A press that a
    /// later press (of any control) replaced is not checked: its effect may already be undone (pause,
    /// then play again). A button is hidden only after two failed presses in a row.
    public func perform(_ command: NowPlayingCommand) async {
        let press = pressBegan()
        let before = info
        let player = before?.bundleID
        let ok: Bool
        switch source {
        case .allApps:
            guard let helper else { return }
            ok = await helper.send(command)
        case .spotifyAndMusic:
            guard let id = player, let p = FallbackPlayer(rawValue: id),
                  let script = FallbackNowPlaying.script(for: command, player: p) else { return }
            ok = await runScript(script)
        case .off:
            return
        }
        guard ok, let before else { commandFinished(command, succeeded: ok, player: player); return }
        // The exit status says the call went through; the player has to actually react within the window.
        try? await Task.sleep(nanoseconds: UInt64(timings.verifyWindow * 1e9))
        guard source != .off else { return }
        verifyReaction(command, press: press, before: before, player: player)
    }

    /// Test hook: numbers a press.
    func pressBegan() -> Int {
        latestPress += 1
        return latestPress
    }

    /// Test hook: judges press `press` of `command` against the current state, unless a later press
    /// replaced it.
    func verifyReaction(_ command: NowPlayingCommand, press: Int, before: NowPlayingInfo, player: String?) {
        guard press == latestPress else { return }
        let reacted = Self.reacted(to: command, before: before, after: info, now: clock())
        commandFinished(command, succeeded: reacted, player: player)
    }

    public func seek(toSeconds seconds: Double) async {
        _ = pressBegan()   // a seek moves the position: an earlier next or previous can't be judged by it
        let player = info?.bundleID
        let ok: Bool
        switch source {
        case .allApps:
            guard let helper else { return }
            ok = await helper.seek(toSeconds: seconds)
        case .spotifyAndMusic:
            guard let id = player, let p = FallbackPlayer(rawValue: id),
                  let script = FallbackNowPlaying.seekScript(toSeconds: seconds, player: p) else { return }
            ok = await runScript(script)
        case .off:
            return
        }
        seekFinished(succeeded: ok, player: player)
    }

    /// Test hook: report a command result. Two failures in a row (for the same player) hide the
    /// command; a success starts the count again.
    func commandFinished(_ command: NowPlayingCommand, succeeded: Bool, player: String?) {
        guard player == info?.bundleID else { return }  // the player changed meanwhile: stale
        if failurePlayer != player { failureRuns = [:]; failurePlayer = player }
        guard !succeeded else { failureRuns[command] = 0; return }
        let run = (failureRuns[command] ?? 0) + 1
        failureRuns[command] = run
        guard run >= Self.failuresToHide else { return }
        hiddenBundle = player
        hiddenCommands.insert(command)
    }

    func seekFinished(succeeded: Bool, player: String?) {
        guard !succeeded, player == info?.bundleID else { return }
        hiddenBundle = player
        seekHidden = true
    }

    /// Whether the player reacted to `command`. Next and previous count a new title, or a position
    /// that jumped back more than `jumpBack` (Previous partway into a song restarts it; so does Next
    /// on a one-song queue): `before` extrapolated to `now` against the newest reading.
    static func reacted(to command: NowPlayingCommand, before: NowPlayingInfo, after: NowPlayingInfo?, now: Date) -> Bool {
        guard let after, after.bundleID == before.bundleID else { return true }  // player went away or changed: not a control failure
        switch command {
        case .play: return after.isPlaying
        case .pause: return !after.isPlaying
        case .toggle: return after.isPlaying != before.isPlaying
        case .next, .previous:
            if after.title != before.title { return true }
            guard let expected = before.elapsed(at: now), let actual = after.elapsed(at: now) else { return false }
            return actual < expected - jumpBack
        }
    }

    /// Seconds the position must move back to count as a restart (more than a reading's jitter).
    static let jumpBack: Double = 1
}
