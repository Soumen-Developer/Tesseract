import AppKit
import Combine
import TesseractCore
import Wallpaper

/// The app's single source of truth: settings (persisted on every change), the video library and the
/// wallpaper engine. Every change that affects what is shown ends in `wallpaper.apply(settings)`.
@MainActor
final class AppState: ObservableObject {
    @Published var settings: TesseractSettings {
        didSet { settingsDidChange(from: oldValue) }
    }
    let library: VideoLibrary
    let wallpaper: WallpaperController

    @Published var isPlaying = false
    /// Overall progress (0...1) of the running `addVideos` batch; nil when idle.
    @Published var importProgress: Double?
    @Published var lastError: String?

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

    static let legacyVideo = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LiveWallpaper/wallpaper.mov")

    init(store: SettingsStore = SettingsStore(), libraryRoot: URL? = nil) {
        self.store = store
        settings = store.load()
        library = VideoLibrary(root: libraryRoot ?? VideoLibrary.defaultRoot)
        wallpaper = WallpaperController(library: library)
    }

    /// Starts showing the wallpaper. `startPaused` (the `--start-paused` launch argument) sets `userPaused`.
    func start(startPaused: Bool) {
        guard !started else { return }
        wallpaper.onStateChange = { [weak self] playing in self?.isPlaying = playing }
        wallpaper.onRotateRequest = { [weak self] in self?.nextWallpaper() }
        if startPaused { settings.userPaused = true }
        started = true
        wallpaper.apply(settings)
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
        wallpaper.apply(settings)
    }

    // MARK: - Playback actions

    func togglePause() {
        settings.userPaused.toggle()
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

    // MARK: - Settings plumbing

    /// Assigns `s`; if nothing changed, still re-applies so library changes are picked up.
    private func commit(_ s: TesseractSettings) {
        if s != settings {
            settings = s
        } else {
            wallpaper.apply(settings)
        }
    }

    private func settingsDidChange(from old: TesseractSettings) {
        guard settings != old else { return }
        store.save(settings)
        guard started else { return }

        var withoutSaved = settings
        withoutSaved.savedSystemWallpapers = old.savedSystemWallpapers
        if withoutSaved != old {   // more than the bookkeeping map changed
            wallpaper.apply(settings)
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

    /// Matches the system wallpaper to what is shown, or restores the original when nothing is shown.
    private func enqueueLockScreenSync() {
        enqueueLockScreen { state in
            let s = state.settings
            guard state.lockScreenActive(s) else { return }
            if state.isAnythingShown(s) {
                let updated = await SystemWallpaper.match(s.assignment, library: state.library,
                                                          saved: s.savedSystemWallpapers)
                // match only adds entries; merge so nothing recorded meanwhile is lost.
                state.settings.savedSystemWallpapers.merge(updated) { current, _ in current }
            } else {
                state.restoreSystemWallpaperNow()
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

    private func restoreSystemWallpaperNow() {
        SystemWallpaper.restore(saved: settings.savedSystemWallpapers, libraryRoot: library.root)
        settings.savedSystemWallpapers = [:]
    }

    private func isAnythingShown(_ s: TesseractSettings) -> Bool {
        let ids = Set(library.items.map(\.id))
        return NSScreen.screens.contains { screen in
            guard let id = s.assignment.resolve(screenKey: WallpaperController.screenKey(screen)) else { return false }
            return ids.contains(id)
        }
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
            s.assignment.allScreensVideoID = item.id
            commit(s)
        } catch {
            NSLog("Tesseract: could not migrate LiveWallpaper video: \(error)")
        }
    }
}
