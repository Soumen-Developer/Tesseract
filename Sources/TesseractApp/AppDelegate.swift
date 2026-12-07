import AppKit
import Combine
import TesseractCore
import Wallpaper

/// App lifecycle, launch arguments and the status-item menu.
///
/// Launch arguments:
/// - `--restore-wallpaper-and-quit`: puts the original system wallpaper back, saves, quits (used by uninstall).
/// - `--start-paused`: starts paused for this session only, without saving it (used for resource checks).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private(set) var state: AppState?
    private var statusItem: NSStatusItem?
    private var pauseItem: NSMenuItem?
    private var nextItem: NSMenuItem?
    private var subscriptions: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let arguments = CommandLine.arguments
        if arguments.contains("--restore-wallpaper-and-quit") {
            restoreWallpaperAndQuit()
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
        state.start(startPaused: arguments.contains("--start-paused"))

        if !state.settings.onboardingDone {
            showOnboarding()
        }
    }

    // On quit nothing is restored on purpose: the system wallpaper keeps the still frame so the
    // lock screen keeps matching.

    // MARK: - Windows (Task 8 fills these in)

    func openSettings() {
        NSLog("Tesseract: openSettings() — settings window not implemented yet")
    }

    func showOnboarding() {
        NSLog("Tesseract: showOnboarding() — onboarding not implemented yet")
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
    }

    @objc private func togglePause() {
        state?.togglePause()
    }

    @objc private func nextWallpaper() {
        state?.nextWallpaper()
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
        NSApp.terminate(nil)
    }
}
