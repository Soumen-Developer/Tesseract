import AppKit
import Combine
import Island
import Lid
import LidRender
import os
import ServiceManagement
import TesseractCore
import Wallpaper

/// App lifecycle, launch arguments and the status-item menu.
///
/// Launch arguments (`LaunchArguments`: `-h`/`--help` prints them and quits; an unknown `--` flag
/// prints an error and exits 2; a launch that isn't a one-shot job quits if another copy of the app
/// is already running):
/// - `--restore-wallpaper-and-quit`: puts the original system wallpaper back, saves, unregisters the
///   Open at login item (`SMAppService.mainApp`), quits (used by uninstall).
/// - `--start-paused`: starts paused for this session only, without saving it (used for resource checks).
/// - `--render-screenshots <dir>`: draws the settings pages and the first onboarding step into
///   `<dir>/<page>.png` with demo data (plus `lid-effects.png`, the whole effect grid,
///   `lid-finetune.png` and `picture-options.png`, the Picture Options sheet), then quits. Never plays or touches the system wallpaper.
/// - `--render-lid-frames <effect> <dir> [image] [p,p,…]`: renders a built-in test picture (or
///   `image`) through the lid effect (`duo`, `fade`, `iris`, `tilt`, … by stored name) offscreen at
///   p = 0, 0.25, 0.5, 0.75 and 0.9 (or the comma-separated progress values given) into
///   `<dir>/<effect>-<p>.png`, then quits. Never starts AppState.
/// - `--background`: starts without opening Settings (used by the installer, so updates don't pop up
///   a window).
/// - `--lid-diagnostics`: reads the lid-angle sensor for 10 s with lid effects on, printing the
///   angle, polling rate, target and progress about 4 times a second, then quits. Prints
///   `lid sensor: not available` and exits 0 on Macs without the sensor. Never starts AppState.
/// - `--now-playing-check`: checks the bundled music helper and prints `helper: found|missing`,
///   `self-test: pass|fail`, `playing: yes|no`, `player: <bundle id or ->` and `commands: <names>`
///   (never a title), then exits 0 when the self-test passes and 1 otherwise. Never starts AppState
///   or touches the settings or the wallpaper.
/// - `--lid-demo [effect]`: starts normally, then plays the 3 s lid demo sweep in wallpaper-only
///   mode with that effect (any stored effect name: `duo`, `fade`, `iris`, `tilt`, …; default
///   duo), drawn with Metal from the playing video (or a still of the system wallpaper), without
///   changing the saved settings. Logs (unified log, subsystem
///   `io.github.soumen-developer.tesseract`, category `lid`, public)
///   `lid-demo effect=… p=… source=… surface=… drawn=… presentedFrames=… player=… playing=…`
///   (read from the built-in screen's lid surface) when progress first reaches 0.5, at its peak,
///   when the effect ends, and `lid-demo after-end …` 2 s later (the surface removed, the video
///   playing as before). Tesseract keeps running afterwards.
/// - `--lid-demo-mode desktop` (with `--lid-demo <effect>`, any stored effect name: `duo`, `fade`,
///   `iris`, `tilt`, …): plays the demo in full-desktop mode instead, if Screen Recording is
///   already granted (it is never requested here); logs
///   `lid-demo desktop p=… window=… level=… stream=… frames=… clock=… drawn=… presented=…` at the
///   same points, and
///   `lid-demo desktop after-end …` 2 s after the effect ends. Without the permission it logs the
///   fallback and the capture-failure message, then plays the wallpaper-only demo.
/// - `--lid-demo-duration <s>` (with `--lid-demo`): the demo sweep's length in seconds, 1...20
///   (clamped; default 3). 10 s sweeps at 25°/s, a typical hand speed.
/// - `--lid-perf`: every lid session (a demo's or the real lid's, either mode) logs one line per
///   second, `perf mode=… effect=… drawn=… ticks=… frames=… p50ms=… p95ms=… stalls=… velCV=…
///   gpuMs=p50/p95 mainBlockedPct=… mainMaxMs=…`, and a `perf session …` line over the whole
///   session when it ends (unified log, category `perf`, public; see `LidPerf`). Off by default;
///   off, nothing of it runs (no heartbeat, no GPU timing). `scripts/lid-perf.sh` records a run.
///
/// A launch the user started (Finder, Spotlight, `open`) opens Settings, or the guide if it isn't
/// finished, because the menu-bar icon can be hidden behind the notch. A login launch stays in the
/// background. Login launches are detected by `keyAELaunchedAsLogInItem` in the open-application
/// Apple event; `SMAppService.mainApp` login launches are not documented to set it and carry no
/// arguments, so a launch less than 120 s after boot also counts as a login launch.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private(set) var state: AppState?
    private var statusItem: NSStatusItem?
    private var pauseItem: NSMenuItem?
    private var nextItem: NSMenuItem?
    private var lidItem: NSMenuItem?
    private var islandItem: NSMenuItem?
    /// The Timer submenu: hidden unless the island's timer is available.
    private var timerItem: NSMenuItem?
    private var cancelTimerItem: NSMenuItem?
    private var cancelTimerSeparator: NSMenuItem?
    private var subscriptions: Set<AnyCancellable> = []
    private var settingsWindow: SettingsWindowController?
    private var onboardingWindow: OnboardingWindowController?
    /// Set in `applicationWillFinishLaunching`, while the open-application event is still current.
    private var launchedInBackground = false
    /// Only set while `--lid-diagnostics` runs.
    private var lidDiagnostics: LidController?
    /// Samples the demo's state for its log lines (10 Hz), only while a `--lid-demo` plays.
    private var lidDemoSampler: DispatchSourceTimer?

    func applicationWillFinishLaunching(_ notification: Notification) {
        launchedInBackground = CommandLine.arguments.contains("--background")
            || Self.launchedAsLoginItem()
            || ProcessInfo.processInfo.systemUptime < 120
    }

    /// True if the open-application Apple event says this launch came from a login item.
    private static func launchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == kCoreEventClass, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = CommandLine.arguments
        if LaunchArguments.wantsHelp(arguments) {
            print(LaunchArguments.help)
            fflush(stdout)
            exit(0)
        }
        let unknown = LaunchArguments.unknownFlags(arguments)
        if !unknown.isEmpty {
            FileHandle.standardError.write(Data(
                "Tesseract: unknown option \(unknown.joined(separator: ", ")); see --help\n".utf8))
            exit(2)
        }
        // One copy at a time: a second full instance (started from a shell, say) would run its own
        // wallpaper windows, sensor and status item beside the first. One-shot jobs may run beside it.
        if !LaunchArguments.isOneShot(arguments), let other = Self.otherRunningInstance() {
            Self.lidLog.log("another Tesseract is already running (pid \(other.processIdentifier, privacy: .public)); quitting")
            FileHandle.standardError.write(Data("Tesseract is already running.\n".utf8))
            exit(0)
        }
        if arguments.contains("--restore-wallpaper-and-quit") {
            restoreWallpaperAndQuit()
            return
        }
        if arguments.contains("--lid-diagnostics") {
            // Before AppState: no wallpaper windows, no status item.
            runLidDiagnostics()
            return
        }
        if arguments.contains("--now-playing-check") {
            // Before AppState: no wallpaper windows, no status item, no settings.
            runNowPlayingCheck()
            return
        }
        if let index = arguments.firstIndex(of: "--render-lid-frames") {
            // Before AppState: no wallpaper windows, no status item, no sensor.
            renderLidFrames(arguments: Array(arguments.dropFirst(index + 1)))
            return
        }
        if let index = arguments.firstIndex(of: "--render-screenshots") {
            // Before AppState.start: no playback, no system-wallpaper changes, no status item.
            NSApp.setActivationPolicy(.accessory)
            let path = index + 1 < arguments.count ? arguments[index + 1] : "screenshots"
            let dir = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            Task { await ScreenshotRenderer.run(outputDirectory: dir) }
            return
        }

        NSApp.setActivationPolicy(.accessory)
        let state = AppState()
        self.state = state
        installStatusItem()
        state.$settings.map(\.userPaused)
            .combineLatest(state.$pauseOverride) { $0 || $1 }
            .removeDuplicates()
            .sink { [weak self] paused in self?.statusItem?.button?.appearsDisabled = paused }
            .store(in: &subscriptions)
        if arguments.contains("--lid-perf") { LidPerf.isEnabled = true }
        state.start(startPaused: arguments.contains("--start-paused"))
        if let index = arguments.firstIndex(of: "--lid-demo") {
            let name = index + 1 < arguments.count ? arguments[index + 1] : ""
            let modeIndex = arguments.firstIndex(of: "--lid-demo-mode")
            let desktop = modeIndex.map { $0 + 1 < arguments.count && arguments[$0 + 1] == "desktop" } ?? false
            let effect = LidEffect(name: name)
            if effect == nil, !name.isEmpty, !name.hasPrefix("--") {
                let known = LidEffect.allCases.map(\.name).joined(separator: ", ")
                Self.lidLog.warning("lid-demo: unknown effect '\(name, privacy: .public)', playing duo; one of: \(known, privacy: .public)")
            }
            runLidDemo(effect: effect ?? .duo, desktop: desktop, duration: Self.lidDemoDuration(arguments))
        }

        if !state.settings.onboardingDone {
            showOnboarding()
        } else if !launchedInBackground {
            openSettings()
        }
    }

    /// Opening the app again (Finder double-click, `open`, Spotlight) while it runs shows a window,
    /// since an accessory app has no Dock icon and its menu-bar icon can hide behind the notch.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let state else { return false }
        if state.settings.onboardingDone {
            openSettings()
        } else {
            showOnboarding()
        }
        return false
    }

    // On quit nothing is restored on purpose: the system wallpaper keeps the still frame so the
    // lock screen keeps matching.

    /// Quitting: the music helper gets SIGTERM now, before Tesseract exits (its parent watch is the
    /// net for a crash or `kill -9`).
    func applicationWillTerminate(_ notification: Notification) {
        state?.island.stopForQuit()
    }

    // MARK: - Windows (one instance each, kept for the app's lifetime)

    func openSettings() {
        guard let state else { return }
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(state: state) { [weak self] in self?.showOnboarding() }
        }
        settingsWindow?.show()
    }

    func showOnboarding() {
        guard let state else { return }
        if onboardingWindow == nil {
            onboardingWindow = OnboardingWindowController(state: state)
        }
        onboardingWindow?.show()
    }

    // MARK: - Status item

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = TesseractMark.menuBarImage()
        item.button?.toolTip = "Tesseract"

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        let pause = NSMenuItem(title: "Pause Wallpaper", action: #selector(togglePause), keyEquivalent: "")
        pause.target = self
        menu.addItem(pause)

        let next = NSMenuItem(title: "Next Wallpaper", action: #selector(nextWallpaper), keyEquivalent: "")
        next.target = self
        menu.addItem(next)

        // Hidden on Macs without the lid-angle sensor; checked while on (see updateMenu).
        let lid = NSMenuItem(title: "Lid Effects", action: #selector(toggleLidEffects), keyEquivalent: "")
        lid.target = self
        menu.addItem(lid)

        // Checked while the island is on (see updateMenu).
        let island = NSMenuItem(title: "Island", action: #selector(toggleIsland), keyEquivalent: "")
        island.target = self
        menu.addItem(island)

        // Shown only while the island and its timer switch are on (see updateMenu).
        let timer = NSMenuItem(title: "Timer", action: nil, keyEquivalent: "")
        let timerMenu = NSMenu(title: "Timer")
        timerMenu.autoenablesItems = false
        for duration in IslandTimer.presets {
            let minutes = Int(duration / 60)
            let preset = NSMenuItem(title: minutes == 1 ? "1 Minute" : "\(minutes) Minutes",
                                    action: #selector(startTimer(_:)), keyEquivalent: "")
            preset.target = self
            preset.representedObject = duration
            timerMenu.addItem(preset)
        }
        let cancelSeparator = NSMenuItem.separator()
        timerMenu.addItem(cancelSeparator)
        let cancelTimer = NSMenuItem(title: "Cancel Timer", action: #selector(cancelTimer), keyEquivalent: "")
        cancelTimer.target = self
        timerMenu.addItem(cancelTimer)
        timer.submenu = timerMenu
        menu.addItem(timer)

        menu.addItem(.separator())

        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        settings.keyEquivalentModifierMask = .command
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Tesseract", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.keyEquivalentModifierMask = .command
        quit.target = NSApp
        menu.addItem(quit)

        item.menu = menu
        statusItem = item
        pauseItem = pause
        nextItem = next
        lidItem = lid
        islandItem = island
        timerItem = timer
        cancelTimerItem = cancelTimer
        cancelTimerSeparator = cancelSeparator
        updateMenu()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateMenu()
    }

    private func updateMenu() {
        guard let state else { return }
        pauseItem?.title = state.isUserPaused ? "Play Wallpaper" : "Pause Wallpaper"
        pauseItem?.isEnabled = state.settings.wallpaperEnabled
        nextItem?.isEnabled = state.settings.wallpaperEnabled && state.library.items.count > 1
        let lidOn = state.settings.lid.enabled
        lidItem?.isHidden = state.lidSensorAvailable != true
        lidItem?.state = lidOn ? .on : .off
        lidItem?.toolTip = lidOn ? "Click to turn lid effects off." : "Click to turn lid effects on."
        let islandOn = state.settings.island.enabled
        islandItem?.state = islandOn ? .on : .off
        islandItem?.toolTip = islandOn ? "Click to turn the island off." : "Click to turn the island on."
        timerItem?.isHidden = !state.island.timerAvailable
        let running = state.island.timer.endDate != nil
        cancelTimerItem?.isHidden = !running
        cancelTimerSeparator?.isHidden = !running
    }

    @objc private func togglePause() {
        state?.togglePause()
    }

    @objc private func nextWallpaper() {
        state?.nextWallpaper()
    }

    @objc private func toggleLidEffects() {
        state?.settings.lid.enabled.toggle()
    }

    @objc private func toggleIsland() {
        state?.settings.island.enabled.toggle()
    }

    @objc private func startTimer(_ sender: NSMenuItem) {
        guard let duration = sender.representedObject as? TimeInterval else { return }
        state?.island.startTimer(duration)
    }

    @objc private func cancelTimer() {
        state?.island.cancelTimer()
    }

    @objc private func openSettingsFromMenu() {
        openSettings()
    }

    // MARK: - Launch arguments

    private func restoreWallpaperAndQuit() {
        let store = SettingsStore()
        var settings = store.load()
        SystemWallpaper.restore(saved: settings.savedSystemWallpapers, libraryRoot: VideoLibrary.defaultRoot)
        settings.savedSystemWallpapers = [:]
        store.save(settings)
        // The uninstaller runs this; an SMAppService login item would otherwise outlive the app.
        try? SMAppService.mainApp.unregister()
        NSApp.terminate(nil)
    }

    private static let lidLog = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "lid")

    /// `--lid-demo-duration <s>`: the demo's length, clamped to 1...20 s (3 s without it, or when
    /// the value isn't a number).
    /// Another process of this app (same bundle identifier) that is still running. Nil for a bare
    /// executable with no bundle (`swift run`).
    private static func otherRunningInstance() -> NSRunningApplication? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first { $0.processIdentifier != me && !$0.isTerminated }
    }

    static func lidDemoDuration(_ arguments: [String]) -> TimeInterval {
        guard let index = arguments.firstIndex(of: "--lid-demo-duration"), index + 1 < arguments.count,
              let seconds = Double(arguments[index + 1]), seconds.isFinite else { return 3 }
        return min(max(seconds, 1), 20)
    }

    /// Plays the lid demo and logs its state at the 0.5 crossing, at the peak (the first sample at
    /// 0.999 or more, else the highest one), when the effect ends and 2 s after. The controller
    /// reports only transitions, so a demo-only 10 Hz sampler reads the progress in between; it
    /// runs from the demo's start until its end (the demo's length + 7 s at most).
    private func runLidDemo(effect: LidEffect, desktop wantsDesktop: Bool, duration: TimeInterval) {
        guard let state else { return }
        var loggedHalf = false
        var loggedPeak = false
        var ended = false
        var peak: (progress: Double, line: String)?
        let wallpaper = state.wallpaper
        let lid = state.lid
        var desktop = false
        func desktopLine(_ prefix: String) -> String {
            let s = lid.desktopOverlayStatus
            return "\(prefix) window=\(s.windowVisible ? "visible" : "hidden") level=\(s.windowLevel.map(String.init) ?? "none") stream=\(s.streamRunning ? "running" : "stopped") frames=\(s.framesReceived) clock=\(s.clockRunning ? "running" : "stopped") drawn=\(s.framesDrawn) presented=\(s.framesPresented)"
        }
        func wallpaperLine(_ prefix: String) -> String {
            let s = wallpaper.lidStatus
            let p = s.progress.map { String(format: "%.3f", $0) } ?? "none"
            return "\(prefix) effect=\(s.effect?.name ?? "none") p=\(p) source=\(s.source ?? "none") surface=\(s.running ? "up" : "removed") drawn=\(s.drawnFrames) presentedFrames=\(s.presentedFrames) player=\(s.playerVisible.map { $0 ? "visible" : "hidden" } ?? "none") playing=\(wallpaper.isPlaying)"
        }
        /// The progress the logs follow: the controller's in full desktop, else the surface's last
        /// drawn frame.
        func progress() -> Double {
            desktop ? lid.progress : (wallpaper.lidStatus.progress ?? 0)
        }
        func line(_ p: Double) -> String {
            desktop ? desktopLine(String(format: "lid-demo desktop p=%.3f", p)) : wallpaperLine("lid-demo")
        }
        let log = Self.lidLog
        func emit(_ text: String) { log.log("\(text, privacy: .public)") }
        func sample() {
            guard !ended else { return }
            let p = progress()
            if !loggedHalf, p >= 0.5 {
                loggedHalf = true
                emit(line(p))
            }
            if !loggedPeak {
                if p >= 0.999 {
                    loggedPeak = true
                    emit(line(p))
                } else if let best = peak, p < best.progress - 0.001 {
                    // Past the peak without reaching 1: log the state recorded at the peak.
                    loggedPeak = true
                    emit(best.line)
                } else if p > (peak?.progress ?? 0) {
                    peak = (p, line(p))
                }
            }
        }
        func stopSampler() {
            lidDemoSampler?.cancel()
            lidDemoSampler = nil
        }
        let mode = state.runLidDemo(effect: effect, desktop: wantsDesktop, duration: duration) { [weak self] output in
            desktop = output.mode == .fullDesktop
            guard !output.active, loggedHalf || peak != nil, !ended else { return }
            sample()
            ended = true
            self?.lidDemoSampler?.cancel()
            self?.lidDemoSampler = nil
            if !loggedPeak, let best = peak { emit(best.line) }
            emit(desktop ? line(lid.progress) : wallpaperLine("lid-demo end"))
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                emit(desktop ? desktopLine("lid-demo desktop after-end") : wallpaperLine("lid-demo after-end"))
            }
        }
        desktop = mode == .fullDesktop
        stopSampler()
        let sampler = DispatchSource.makeTimerSource(queue: .main)
        let started = CACurrentMediaTime()
        sampler.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                sample()
                if CACurrentMediaTime() - started > duration + 7 {
                    self?.lidDemoSampler?.cancel()
                    self?.lidDemoSampler = nil
                }
            }
        }
        sampler.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(10))
        lidDemoSampler = sampler
        sampler.resume()
        // The demo's first output comes on a later tick, so this line still comes first.
        emit("lid-demo start effect=\(effect.name) mode=\(mode.rawValue)")
    }

    private func renderLidFrames(arguments: [String]) {
        NSApp.setActivationPolicy(.accessory)
        let name = arguments.first ?? ""
        guard let effect = LidEffect(name: name) else {
            print("render-lid-frames: unknown effect '\(name)'; one of: \(LidEffect.allCases.map(\.name).joined(separator: ", "))")
            fflush(stdout)
            NSApp.terminate(nil)
            return
        }
        let path = arguments.count > 1 ? arguments[1] : "lid-frames"
        let dir = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        do {
            // Optional: an image, then a progress list (either may come alone).
            var extra = Array(arguments.dropFirst(2).prefix { !$0.hasPrefix("--") }.prefix(2))
            var progress = LidFrameDump.progressValues
            if let last = extra.last, let list = LidFrameDump.progressList(last) {
                progress = list
                extra.removeLast()
            }
            let image = extra.first.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            for url in try LidFrameDump.write(effect: effect, to: dir, image: image, progress: progress) {
                print(url.path)
            }
        } catch {
            print("render-lid-frames: \(error)")
        }
        fflush(stdout)
        NSApp.terminate(nil)
    }

    private func runNowPlayingCheck() {
        Task { @MainActor in
            var passed = false
            if let location = HelperLocation.find() {
                print("helper: found")
                let helper = NowPlayingHelper(location: location)
                passed = await helper.selfTest()
                print("self-test: \(passed ? "pass" : "fail")")
                if passed {
                    let info = await helper.currentInfo()
                    print("playing: \(info?.isPlaying == true ? "yes" : "no")")
                    print("player: \(info?.bundleID ?? "-")")
                    let names = (info?.commands ?? []).sorted { $0.rawValue < $1.rawValue }.map { "\($0)" }
                    print("commands: \(names.isEmpty ? "-" : names.joined(separator: ","))")
                }
            } else {
                print("helper: missing")
                print("self-test: fail")
            }
            fflush(stdout)
            exit(passed ? 0 : 1)
        }
    }

    private func runLidDiagnostics() {
        guard LidSensor.isAvailable() else {
            print("lid sensor: not available")
            fflush(stdout)
            NSApp.terminate(nil)
            return
        }
        let controller = LidController()
        lidDiagnostics = controller
        var settings = LidSettings()
        settings.enabled = true
        controller.apply(settings, screenCaptureAllowed: false)
        Task { @MainActor in
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 250_000_000)
                let angle = controller.lastAngle.map { String(format: "%.0f", $0) } ?? "--"
                print(String(format: "angle=%@° rate=%dHz target=%.3f progress=%.3f",
                             angle, Int32(controller.currentRate), controller.target, controller.progress))
                fflush(stdout)
            }
            controller.stop()
            self.lidDiagnostics = nil
            NSApp.terminate(nil)
        }
    }
}
