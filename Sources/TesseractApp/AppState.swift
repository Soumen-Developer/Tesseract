import AppKit
import Combine
import CoreGraphics
import Lid
import os
import TesseractCore
import Wallpaper

/// The app's single source of truth: settings (persisted on every change), the video library and the
/// wallpaper engine. Every change that affects what is shown ends in `wallpaper.apply(...)` with the
/// effective settings (the stored settings plus the non-persisted launch pause override).
@MainActor
final class AppState: ObservableObject {
    @Published var settings: TesseractSettings {
        didSet { settingsDidChange(from: oldValue) }
    }
    let library: VideoLibrary
    let wallpaper: WallpaperController
    /// Lid-angle effects. Its output drives the wallpaper-only effect on the built-in screen; in
    /// full-desktop mode it drives its own overlay and the wallpaper is left alone.
    let lid = LidController()
    /// `CGPreflightScreenCaptureAccess()` as of the last lid apply (refreshed when the app becomes
    /// active, so a permission granted in System Settings takes effect). Never requests it.
    @Published private(set) var screenCaptureAllowed = false
    /// True while the Lid Effects page's "Try it" demo plays.
    @Published private(set) var isLidDemoRunning = false
    /// True while a wallpaper-only "Try it" demo plays: the Settings window steps aside so the
    /// wallpaper can be seen. Cleared when the demo ends, or after 6 s at the latest.
    @Published private(set) var settingsStepsAside = false
    /// Why the last full-desktop session fell back to wallpaper-only; dropped once it no longer
    /// applies (see `LidBanner.keepsFailure`). Only the Lid Effects page shows it.
    @Published private(set) var lidCaptureFailure: LidCaptureFailure?
    /// Whether this Mac's lid-angle sensor was found; nil (unknown) until a built-in screen has
    /// been present to probe with (never probed in clamshell mode). A "not found" is probed again
    /// when the screens change and when the Lid Effects page opens (`refreshLidSensor()`), with
    /// lid effects on or off.
    @Published private(set) var lidSensorAvailable: Bool?

    /// What the Lid Effects page warns about right now.
    var lidBanner: LidBanner {
        LidBanner.make(requested: settings.lid.mode, screenCaptureAllowed: screenCaptureAllowed, failure: lidCaptureFailure)
    }

    @Published var isPlaying = false
    /// Overall progress (0...1) of the running `addVideos` batch; nil when idle.
    @Published var importProgress: Double?
    @Published var lastError: String?
    /// `--start-paused`: pauses this session only; never written to the stored settings.
    @Published private(set) var pauseOverride = false

    /// `--lid-demo`: the wallpaper-only preset forced for the demo; never written to the stored
    /// settings. Cleared when the demo's effect ends.
    private(set) var lidDemoPreset: WallpaperLidPreset?
    /// Called after each lid output has been applied to the wallpaper (only set by `--lid-demo`).
    private var lidDemoObserver: ((LidOutput) -> Void)?
    private var lidDemoSawActive = false
    /// `--lid-demo-mode desktop` with Screen Recording granted: outputs are routed by their mode.
    private var lidDemoDesktop = false
    /// Temporary, until the wallpaper effect moves onto LidRender (stage 2.1, Task 4): the
    /// controller no longer pushes per-frame outputs, so a main-queue timer samples
    /// `lid.progress` while a lid session is active and needs it: 60 Hz for the wallpaper-only
    /// effect (the CA transform path), 10 Hz when only a demo observer (logging) wants samples.
    /// It never runs outside a session.
    private var lidSampler: DispatchSourceTimer?
    private var lidSamplerHz = 0
    /// The last output from the controller (the sampler's mode and activity).
    private var lidOutput = LidOutput(progress: 0, mode: .wallpaperOnly, active: false)

    private static let lidLog = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "lid")

    /// What the user sees as paused: the stored choice or the launch override.
    var isUserPaused: Bool { settings.userPaused || pauseOverride }

    private let store: SettingsStore
    private var importQueue: [URL] = []
    private var isImporting = false
    /// False until `start()`: settings changes are only saved, nothing is shown or matched.
    private var started = false

    /// Lock-screen work (`SystemWallpaper.match` / `restore`) runs strictly one at a time on this chain.
    private var lockScreenTask: Task<Void, Never>?
    /// Bumped per enqueued lock-screen operation; a queued operation that is no longer the latest is
    /// skipped, because the latest one reads the current settings and supersedes it.
    private var lockScreenGeneration = 0
    private var screenObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    /// Bumped per "Try it" demo, so a stale fallback reset can't end a newer demo.
    private var lidDemoGeneration = 0

    static let legacyVideo = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LiveWallpaper/wallpaper.mov")

    init(store: SettingsStore = SettingsStore(), libraryRoot: URL? = nil) {
        self.store = store
        settings = store.load()
        library = VideoLibrary(root: libraryRoot ?? VideoLibrary.defaultRoot)
        wallpaper = WallpaperController(library: library)
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    /// Starts showing the wallpaper. `startPaused` (the `--start-paused` launch argument) pauses this
    /// session without changing the stored settings.
    func start(startPaused: Bool) {
        guard !started else { return }
        wallpaper.onStateChange = { [weak self] playing in self?.isPlaying = playing }
        wallpaper.onRotateRequest = { [weak self] in self?.nextWallpaper() }
        lid.onOutput = { [weak self] output in self?.lidOutputChanged(output) }
        lid.onCaptureFailure = { [weak self] message in self?.lidCaptureFailed(message) }
        lid.onSensorAvailabilityChange = { [weak self] found in self?.lidSensorAvailable = found }
        pauseOverride = startPaused
        started = true
        applyWallpaper()
        applyLid()
        // Probes only with a built-in screen present; in clamshell mode it stays unknown.
        lidSensorAvailable = lid.knownSensorAvailability
        // Back from System Settings: a Screen Recording grant takes effect without a relaunch.
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshScreenCaptureAccess() }
        }
        // Screens plugged in or rearranged: the lid sensor stops in clamshell mode and starts again
        // when the built-in screen is back; re-match the lock screen (the controller rebuilds its
        // own windows).
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lid.screenParametersChanged()
                self.lidSensorAvailable = self.lid.knownSensorAvailability
                guard self.lockScreenActive(self.settings) else { return }
                self.enqueueLockScreenSync()
            }
        }
        // After sleep: no fold left over from before it, and a freshly opened sensor.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.lid.systemDidWake() }
        }
        if lockScreenActive(settings) {
            enqueueLockScreenSync()
        } else if !settings.savedSystemWallpapers.isEmpty {
            enqueueLockScreenRestore()   // matching was turned off but the restore never happened
        }
        Task { [weak self] in await self?.migrateLegacyIfNeeded() }
    }

    // MARK: - Library actions

    /// Imports `urls` one after another. If a batch is already running, the files join it and this call
    /// returns at once. The first import also becomes the all-screens video when none is selected.
    func addVideos(_ urls: [URL]) async {
        importQueue.append(contentsOf: urls)
        guard !isImporting, !importQueue.isEmpty else { return }
        isImporting = true
        lastError = nil
        defer { isImporting = false; importProgress = nil }

        let maxSide = Self.maxLongSide()
        var done = 0
        var errors: [String] = []
        importProgress = 0
        while !importQueue.isEmpty {
            let url = importQueue.removeFirst()
            let total = Double(done + 1 + importQueue.count)
            let base = Double(done)
            do {
                let item = try await library.importVideo(from: url, optimize: settings.optimizeOnImport,
                                                         maxLongSide: maxSide) { [weak self] fraction in
                    // Called on any thread: hop to the main actor before touching published state.
                    Task { @MainActor [weak self] in
                        guard let self, let current = self.importProgress else { return }
                        self.importProgress = max(current, (base + min(max(fraction, 0), 1)) / total)
                    }
                }
                var s = settings
                if s.assignment.allScreensVideoID.map({ id in !library.items.contains { $0.id == id } }) ?? true {
                    s.assignment.allScreensVideoID = item.id
                }
                commit(s)   // applies even when the selection didn't change
            } catch {
                errors.append(error.localizedDescription)
            }
            done += 1
            importProgress = Double(done) / Double(done + importQueue.count)
        }
        if !errors.isEmpty { lastError = errors.joined(separator: "\n") }
    }

    /// Shows `id` on every screen (`screenKey == nil`) or on one screen (switches to per-screen mode).
    func select(_ id: UUID, screenKey: String?) {
        guard library.items.contains(where: { $0.id == id }) else { return }
        var s = settings
        if let screenKey {
            s.assignment.perScreen[screenKey] = id
            s.assignment.usePerScreen = true
        } else {
            s.assignment.allScreensVideoID = id
        }
        commit(s)
    }

    /// Deletes a video. If it was the all-screens selection, its neighbour takes over; if nothing is
    /// left to show, the original system wallpaper is restored (when lock-screen matching is on).
    func removeVideo(_ id: UUID) {
        // Neighbour must be computed before removal; with a single item, next(after:) returns the item itself.
        var neighbour = library.next(after: id)
        if neighbour == id { neighbour = nil }
        library.remove(id)

        var s = settings
        if s.assignment.allScreensVideoID == id { s.assignment.allScreensVideoID = neighbour }
        s.assignment.perScreen = s.assignment.perScreen.filter { $0.value != id }
        commit(s)
    }

    func rename(_ id: UUID, to name: String) {
        library.rename(id, to: name)
        applyWallpaper()
    }

    // MARK: - Playback actions

    /// Pauses, or resumes (which also clears the `--start-paused` override).
    func togglePause() {
        if isUserPaused {
            pauseOverride = false
            var s = settings
            s.userPaused = false
            commit(s)
        } else {
            settings.userPaused = true
        }
    }

    /// Advances the all-screens video (and each per-screen video) to the next one in the library.
    func nextWallpaper() {
        guard library.items.count > 1 else { return }
        var s = settings
        s.assignment.allScreensVideoID = library.next(after: s.assignment.allScreensVideoID)
        for (key, id) in s.assignment.perScreen {
            s.assignment.perScreen[key] = library.next(after: id)
        }
        commit(s)
    }

    /// Turning the wallpaper off restores the original system wallpaper (via `settingsDidChange`).
    func setWallpaperEnabled(_ on: Bool) {
        settings.wallpaperEnabled = on
    }

    // MARK: - Lid effects

    /// Wallpaper-only mode shows the effect on the built-in screen's wallpaper while the lid is
    /// active; anything else (inactive, or full-desktop mode, whose overlay the controller drives)
    /// clears it.
    private func lidOutputChanged(_ output: LidOutput) {
        lidOutput = output
        applyLidToWallpaper(output)
        updateLidSampler()
        if let observer = lidDemoObserver {
            observer(output)
            if !output.active, lidDemoSawActive {
                lidDemoPreset = nil
                lidDemoObserver = nil
                lidDemoSawActive = false
                lidDemoDesktop = false
                isLidDemoRunning = false
                settingsStepsAside = false
            } else if output.active {
                lidDemoSawActive = true
            }
        }
    }

    /// The mode the wallpaper routing uses: a wallpaper-only `--lid-demo` forces wallpaper-only.
    private func routedMode(_ output: LidOutput) -> LidMode {
        lidDemoPreset == nil || lidDemoDesktop ? output.mode : .wallpaperOnly
    }

    private func applyLidToWallpaper(_ output: LidOutput) {
        let preset = lidDemoPreset ?? settings.lid.wallpaperPreset
        let state = output.active && routedMode(output) == .wallpaperOnly
            ? WallpaperLidState(progress: output.progress, preset: preset, blur: settings.lid.blur)
            : nil
        wallpaper.setLid(state)
    }

    /// Runs the temporary progress sampler only while an active session needs it (see
    /// `lidSampler`).
    private func updateLidSampler() {
        let wallpaperEffect = lidOutput.active && routedMode(lidOutput) == .wallpaperOnly
        let hz = wallpaperEffect ? 60 : (lidOutput.active && lidDemoObserver != nil ? 10 : 0)
        guard hz != lidSamplerHz else { return }
        lidSampler?.cancel()
        lidSampler = nil
        lidSamplerHz = hz
        guard hz > 0 else { return }
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.sampleLid() }
        }
        let interval = DispatchTimeInterval.nanoseconds(1_000_000_000 / hz)
        source.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(2))
        lidSampler = source
        source.resume()
    }

    private func sampleLid() {
        guard lidOutput.active else { return }
        let sample = LidOutput(progress: lid.progress, mode: lidOutput.mode, active: true)
        // In Whole desktop the overlay draws by itself: the wallpaper was cleared by the output.
        if routedMode(sample) == .wallpaperOnly { applyLidToWallpaper(sample) }
        lidDemoObserver?(sample)
    }

    /// The full-desktop effect failed (or can't run): log it and keep the reason for the Lid
    /// Effects page (never the shared `lastError`, which other pages show).
    private func lidCaptureFailed(_ message: String) {
        Self.lidLog.log("lid capture failure: \(message, privacy: .public)")
        lidCaptureFailure = message == LidController.screenRecordingMessage ? .permission : .error
    }

    /// Probes the lid sensor again if it wasn't found and a built-in screen is present (the Lid
    /// Effects page calls this when it opens). A one-shot check, never a poll.
    func refreshLidSensor() {
        guard started else { return }
        lid.refreshSensorAvailability()
        lidSensorAvailable = lid.knownSensorAvailability
    }

    /// The Lid Effects page's dismiss button on a capture failure.
    func dismissLidCaptureFailure() {
        lidCaptureFailure = nil
    }

    /// Hands the stored lid settings to the controller with the current Screen Recording state
    /// (a preflight, never a request). Runs at start, when `settings.lid` changes and when the
    /// permission changes.
    private func applyLid() {
        guard started else { return }
        let wasAllowed = screenCaptureAllowed
        screenCaptureAllowed = CGPreflightScreenCaptureAccess()
        if !LidBanner.keepsFailure(requested: settings.lid.mode, wasAllowed: wasAllowed, isAllowed: screenCaptureAllowed) {
            lidCaptureFailure = nil
        }
        lid.apply(settings.lid, screenCaptureAllowed: screenCaptureAllowed)
    }

    /// Re-checks Screen Recording (the app became active, maybe back from System Settings) and
    /// re-applies the lid settings only if the answer changed.
    private func refreshScreenCaptureAccess() {
        guard started, CGPreflightScreenCaptureAccess() != screenCaptureAllowed else { return }
        applyLid()
    }

    /// Asks macOS for Screen Recording. Call it only when the user has just chosen "Whole desktop";
    /// nothing else may trigger the request. Returns whether access is allowed now (the first
    /// request usually returns false while macOS shows its prompt; the grant is picked up when the
    /// app becomes active again).
    @discardableResult
    func requestScreenCapture() -> Bool {
        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
        }
        let allowed = CGPreflightScreenCaptureAccess()
        if allowed != screenCaptureAllowed { applyLid() }
        return allowed
    }

    /// The Lid Effects page's "Try it": plays the 3 s demo sweep with the selected presets in the
    /// effective mode (full desktop only with Screen Recording already allowed), through the same
    /// override path as `--lid-demo`. Never changes the stored settings; ignored while one plays.
    func tryLidEffect() {
        guard started, !isLidDemoRunning else { return }
        let mode = LidModeResolver.effectiveMode(requested: settings.lid.mode,
                                                 screenCaptureAllowed: CGPreflightScreenCaptureAccess())
        isLidDemoRunning = true
        lidDemoGeneration += 1
        let generation = lidDemoGeneration
        let played = runLidDemo(preset: settings.lid.wallpaperPreset,
                                desktopEffect: mode == .fullDesktop ? settings.lid.effect : nil) { _ in }
        // The wallpaper sits behind Settings: step aside while it plays. (The full-desktop overlay
        // is above every window, so it needs nothing.)
        settingsStepsAside = played == .wallpaperOnly
        // The demo ends with its effect (see lidOutputChanged); this is the safety net that brings
        // Settings back and re-enables the button if that end never arrives.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self, self.lidDemoGeneration == generation else { return }
            self.isLidDemoRunning = false
            self.settingsStepsAside = false
        }
    }

    /// `--lid-demo`: plays the controller's 3 s demo sweep with `preset` in wallpaper-only mode,
    /// without changing the stored settings. With `desktopEffect` (`--lid-demo-mode desktop`) it
    /// plays in full-desktop mode instead, but only if Screen Recording is already granted
    /// (`CGPreflightScreenCaptureAccess`, never a request); otherwise it logs the fallback, reports
    /// it like a capture failure and plays the wallpaper-only demo. `observer` sees every output
    /// after it has been applied, and the sampled progress while the effect is active (60 Hz on
    /// the wallpaper, 10 Hz in full desktop); the overrides and the observer are dropped once the
    /// effect has ended. Returns the mode the demo plays in.
    @discardableResult
    func runLidDemo(preset: WallpaperLidPreset, desktopEffect: LidEffect? = nil,
                    observer: @escaping (LidOutput) -> Void) -> LidMode {
        guard started else { return .wallpaperOnly }
        lidDemoPreset = preset
        lidDemoObserver = observer
        lidDemoSawActive = false
        lidDemoDesktop = false
        if let desktopEffect {
            if CGPreflightScreenCaptureAccess() {
                lidDemoDesktop = true
                lid.runDemo(duration: 3, mode: .fullDesktop, effect: desktopEffect)
                return .fullDesktop
            }
            Self.lidLog.log("lid-demo desktop: Screen Recording not granted, falling back to wallpaper-only preset=\(preset.rawValue, privacy: .public)")
            lidCaptureFailed(LidController.screenRecordingMessage)
        }
        lid.runDemo(duration: 3, mode: .wallpaperOnly)
        return .wallpaperOnly
    }

    // MARK: - Settings plumbing

    /// Assigns `s`; if nothing changed, still re-applies so library changes are picked up.
    private func commit(_ s: TesseractSettings) {
        if s != settings {
            settings = s
        } else {
            applyWallpaper()
        }
    }

    /// Applies the stored settings, with the launch pause override on top (never persisted).
    private func applyWallpaper() {
        guard started else { return }
        var effective = settings
        if pauseOverride { effective.userPaused = true }
        wallpaper.apply(effective)
    }

    private func settingsDidChange(from old: TesseractSettings) {
        guard settings != old else { return }
        store.save(settings)
        guard started else { return }

        var withoutSaved = settings
        withoutSaved.savedSystemWallpapers = old.savedSystemWallpapers
        withoutSaved.lid = old.lid   // the wallpaper engine doesn't read the lid settings
        if withoutSaved != old {   // more than the bookkeeping map (or the lid settings) changed
            applyWallpaper()
        }
        if settings.lid != old.lid {
            applyLid()
        }

        let active = lockScreenActive(settings)
        let wasActive = lockScreenActive(old)
        if active, !wasActive || settings.assignment != old.assignment {
            enqueueLockScreenSync()
        } else if !active, wasActive {
            enqueueLockScreenRestore()
        }
    }

    private func lockScreenActive(_ s: TesseractSettings) -> Bool {
        s.matchLockScreen && s.wallpaperEnabled
    }

    // MARK: - Lock screen (serialized)

    /// Matches the system wallpaper to what is shown. Screens left with no video get their original
    /// back; when nothing is shown anywhere, everything is restored.
    private func enqueueLockScreenSync() {
        enqueueLockScreen { state in
            let s = state.settings
            guard state.lockScreenActive(s) else { return }
            let empty = state.screenKeysShowingNothing(s)
            if empty.count == NSScreen.screens.count {
                state.restoreSystemWallpaperNow()
                return
            }
            let updated = await SystemWallpaper.match(s.assignment, library: state.library,
                                                      saved: s.savedSystemWallpapers)
            // match only adds entries; merge so nothing recorded meanwhile is lost.
            state.settings.savedSystemWallpapers.merge(updated) { current, _ in current }
            if !empty.isEmpty {
                state.restoreSystemWallpaperNow(onlyKeys: empty)
            }
        }
    }

    private func enqueueLockScreenRestore() {
        enqueueLockScreen { state in state.restoreSystemWallpaperNow() }
    }

    /// Runs `operation` after every earlier lock-screen operation has finished, unless a newer one has
    /// been enqueued meanwhile (the newer one supersedes it).
    private func enqueueLockScreen(_ operation: @escaping @MainActor (AppState) async -> Void) {
        lockScreenGeneration += 1
        let generation = lockScreenGeneration
        let previous = lockScreenTask
        lockScreenTask = Task { [weak self] in
            await previous?.value
            guard let self, generation == self.lockScreenGeneration else { return }
            await operation(self)
        }
    }

    /// Restores the originals (all screens, or just `onlyKeys`) and forgets the restored entries.
    private func restoreSystemWallpaperNow(onlyKeys: Set<String>? = nil) {
        SystemWallpaper.restore(saved: settings.savedSystemWallpapers, libraryRoot: library.root, onlyKeys: onlyKeys)
        if let onlyKeys {
            settings.savedSystemWallpapers = settings.savedSystemWallpapers.filter { !onlyKeys.contains($0.key) }
        } else {
            settings.savedSystemWallpapers = [:]
        }
    }

    /// Keys of connected screens whose assignment resolves to no video in the library.
    private func screenKeysShowingNothing(_ s: TesseractSettings) -> Set<String> {
        let ids = Set(library.items.map(\.id))
        var keys: Set<String> = []
        for screen in NSScreen.screens {
            let key = WallpaperController.screenKey(screen)
            if let id = s.assignment.resolve(screenKey: key), ids.contains(id) { continue }
            keys.insert(key)
        }
        return keys
    }

    // MARK: - Helpers

    /// Longest side of the largest connected screen, in pixels.
    static func maxLongSide() -> Int {
        let largest = NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }.max()
        return Int((largest ?? 3840).rounded())
    }

    /// One-time migration from the LiveWallpaper prototype: import its (already optimized) video on
    /// first launch while the library is still empty, and show it on all screens. The old folder is
    /// left alone; the installer deals with the old app.
    private func migrateLegacyIfNeeded() async {
        guard !settings.onboardingDone, library.items.isEmpty,
              FileManager.default.fileExists(atPath: Self.legacyVideo.path) else { return }
        do {
            let item = try await library.importVideo(from: Self.legacyVideo, optimize: false,
                                                     maxLongSide: Self.maxLongSide()) { _ in }
            var s = settings
            // Only take over the selection if nothing valid was chosen while the import ran.
            if s.assignment.allScreensVideoID.map({ id in !library.items.contains { $0.id == id } }) ?? true {
                s.assignment.allScreensVideoID = item.id
            }
            commit(s)
        } catch {
            NSLog("Tesseract: could not migrate LiveWallpaper video: \(error)")
        }
    }
}
