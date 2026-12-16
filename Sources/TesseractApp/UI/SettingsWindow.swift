import AppKit
import Combine
import SwiftUI
import TesseractCore

// The settings window: a glass sidebar (General, Wallpaper, Lid Effects, Island, Advanced, About)
// and the selected page.

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, wallpaper, lid, island, advanced, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .wallpaper: return "Wallpaper"
        case .lid: return "Lid Effects"
        case .island: return "Island"
        case .advanced: return "Advanced"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .wallpaper: return "play.rectangle.fill"
        case .lid: return SymbolCompat.resolve("macbook")
        case .island: return SymbolCompat.resolve("capsule.fill")
        case .advanced: return "slider.horizontal.3"
        case .about: return "info.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .general: return Color(red: 0.45, green: 0.48, blue: 0.56)
        case .wallpaper: return Theme.deepCyan
        case .lid: return Color(red: 0.90, green: 0.36, blue: 0.58)
        case .island: return Color(red: 0.95, green: 0.58, blue: 0.16)
        case .advanced: return Color(red: 0.42, green: 0.32, blue: 0.92)
        case .about: return Color(red: 0.20, green: 0.48, blue: 0.95)
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var page: SettingsPage? = .general
    /// True while the window is in the Dock: pages stop any live sampling.
    @Published var isMiniaturized = false
    /// `--render-screenshots` only: an anchor for the Lid Effects page to scroll to.
    @Published var lidScrollTarget: String?
}

/// What the wallpaper is doing right now, in one word: shared by the sidebar footer and General.
enum PlaybackStatus {
    case off, paused, noVideo, playing, autoPaused

    @MainActor
    init(state: AppState) {
        if !state.settings.wallpaperEnabled { self = .off }
        else if state.isUserPaused { self = .paused }
        else if state.library.items.isEmpty { self = .noVideo }
        else { self = state.isPlaying ? .playing : .autoPaused }
    }

    var title: String {
        switch self {
        case .off: return "Wallpaper off"
        case .paused: return "Paused"
        case .noVideo: return "No video yet"
        case .playing: return "Playing"
        case .autoPaused: return "Paused automatically"
        }
    }

    var detail: String {
        switch self {
        case .off: return "Turn on Live wallpaper to play your video."
        case .paused: return "The video is frozen until you press Play."
        case .noVideo: return "Add a video on the Wallpaper page to get started."
        case .playing: return "Tesseract also pauses by itself when no one can see the desktop."
        case .autoPaused: return "Resting while the desktop is hidden or a pause rule applies. It resumes by itself."
        }
    }

    var symbol: String {
        switch self {
        case .off: return "power"
        case .paused: return "pause.fill"
        case .noVideo: return "film"
        case .playing: return "play.fill"
        case .autoPaused: return "moon.zzz.fill"
        }
    }

    var color: Color {
        switch self {
        case .off, .noVideo: return .gray
        case .paused: return .orange
        case .playing: return .green
        case .autoPaused: return Theme.cyan
        }
    }
}

// MARK: - Window

/// A window for an accessory app (no main menu): handles ⌘W and the standard text-editing
/// shortcuts itself, and can be placed off screen for `--render-screenshots`.
final class TesseractWindow: NSWindow {
    var allowsOffscreenPlacement = false

    /// Offscreen snapshot windows draw as if focused, so controls show their accent colours.
    override var isKeyWindow: Bool { allowsOffscreenPlacement || super.isKeyWindow }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        allowsOffscreenPlacement ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            let action: Selector?
            switch key {
            case "w": action = #selector(NSWindow.performClose(_:))
            case "x": action = #selector(NSText.cut(_:))
            case "c": action = #selector(NSText.copy(_:))
            case "v": action = #selector(NSText.paste(_:))
            case "a": action = #selector(NSResponder.selectAll(_:))
            case "z": action = Selector(("undo:"))
            default: action = nil
            }
            if let action, NSApp.sendAction(action, to: nil, from: self) { return true }
        } else if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
            if NSApp.sendAction(Selector(("redo:")), to: nil, from: self) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// A transparent-titlebar window with a full-size content view.
    static func glass(size: NSSize, resizable: Bool, title: String) -> TesseractWindow {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        if resizable { style.insert(.resizable) }
        let window = TesseractWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style,
                                     backing: .buffered, defer: false)
        window.title = title
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0.03, green: 0.03, blue: 0.08, alpha: 1)
        // The content runs under the transparent titlebar, so the whole frame is `size`.
        window.setFrame(NSRect(origin: .zero, size: size), display: false)
        window.center()
        return window
    }
}

/// Owns the single settings window. The SwiftUI content is built when the window is shown and torn
/// down when it closes, so nothing (such as the resource dashboard's timer) runs while it's hidden.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static let size = NSSize(width: 860, height: 580)

    let navigation = SettingsNavigation()
    private let state: AppState
    private let showOnboarding: () -> Void
    private let snapshotMode: Bool
    private var stepAsideSubscription: AnyCancellable?
    /// True while the window is faded out for a wallpaper-only "Try it" demo.
    private var steppedAside = false

    init(state: AppState, showOnboarding: @escaping () -> Void, snapshotMode: Bool = false) {
        self.state = state
        self.showOnboarding = showOnboarding
        self.snapshotMode = snapshotMode
        let window = TesseractWindow.glass(size: Self.size, resizable: true, title: "Tesseract Settings")
        window.minSize = Self.size
        if !snapshotMode { window.setFrameAutosaveName("TesseractSettings") }
        super.init(window: window)
        window.delegate = self
        stepAsideSubscription = state.$settingsStepsAside
            .removeDuplicates()
            .sink { [weak self] aside in self?.stepAside(aside) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Fades the window out (and lets clicks through) while a wallpaper-only "Try it" demo plays,
    /// then fades it back in and makes it key again.
    private func stepAside(_ aside: Bool) {
        guard let window else { return }
        if aside {
            guard window.isVisible, !window.isMiniaturized else { return }
            steppedAside = true
            window.ignoresMouseEvents = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                window.animator().alphaValue = 0
            }
        } else {
            guard steppedAside else { return }
            steppedAside = false
            window.ignoresMouseEvents = false
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                window.animator().alphaValue = 1
            }
            if window.isVisible {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    /// Brings the window to the front, optionally on `page`.
    func show(page: SettingsPage? = nil) {
        installContentIfNeeded()
        if let page { navigation.page = page }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        // Always come back visible and clickable: a window closed during the "Try it" fade-out can
        // finish that animation at alpha 0. The zero-length animation replaces any fade still running.
        if let window {
            steppedAside = false
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                window.animator().alphaValue = 1
            }
            window.alphaValue = 1
            window.ignoresMouseEvents = false
        }
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// For `--render-screenshots`: builds the content and orders the window in far off screen.
    func showOffscreen() {
        guard let window = window as? TesseractWindow else { return }
        installContentIfNeeded()
        window.allowsOffscreenPlacement = true
        window.setFrame(NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: Self.size), display: false)
        window.orderFrontRegardless()
    }

    private func installContentIfNeeded() {
        guard let window, !(window.contentView is NSHostingView<AnyView>) else { return }
        let root = SettingsRootView(navigation: navigation, library: state.library, showOnboarding: showOnboarding)
            .environmentObject(state)
            .environmentObject(navigation)
            .environment(\.snapshotMode, snapshotMode)
            .environment(\.assumeLidSensor, snapshotMode)   // screenshots show the lid controls
        let hosting = NSHostingView(rootView: AnyView(root))
        hosting.sizingOptions = []   // the window owns its size (minSize); SwiftUI mustn't grow it
        window.contentView = hosting
    }

    func windowDidMiniaturize(_ notification: Notification) {
        navigation.isMiniaturized = true
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        navigation.isMiniaturized = false
    }

    func windowWillClose(_ notification: Notification) {
        if steppedAside {   // closed mid-demo: come back at full opacity next time
            steppedAside = false
            window?.alphaValue = 1
            window?.ignoresMouseEvents = false
        }
        // Tear the SwiftUI tree down once the window is gone (onDisappear stops any timers).
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.window, !window.isVisible else { return }
            window.contentView = NSView()
        }
    }
}

// MARK: - Content

struct SettingsRootView: View {
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject var library: VideoLibrary
    let showOnboarding: () -> Void
    @EnvironmentObject private var state: AppState

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 240)
        } detail: {
            ZStack {
                TesseractBackdrop()
                page
            }
        }
        .tint(Theme.deepCyan)
        .preferredColorScheme(.dark)
    }

    @Environment(\.snapshotMode) private var snapshotMode

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                TesseractLogo()
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Tesseract")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Live wallpaper")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 40)
            .padding(.bottom, 12)

            List(SettingsPage.allCases, selection: $navigation.page) { page in
                Label {
                    Text(page.title)
                } icon: {
                    IconBadge(symbol: page.symbol, tint: page.tint, size: 22)
                }
                .padding(.vertical, 3)
                .tag(page)
            }
            .listStyle(.sidebar)

            statusFooter
                .padding(14)
        }
        .background(
            // The sidebar's live material doesn't survive cacheDisplay: stand in a darker glass tint.
            Group {
                if snapshotMode {
                    ZStack {
                        TesseractBackdrop()
                        Color.black.opacity(0.35)
                        Color.white.opacity(0.03)
                    }
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(Color.white.opacity(0.08)).frame(width: 0.5)
                    }
                    .ignoresSafeArea()
                }
            }
        )
    }

    /// Is the wallpaper playing? A one-glance answer with a play/pause button.
    private var statusFooter: some View {
        let status = PlaybackStatus(state: state)
        return HStack(spacing: 8) {
            Circle()
                .fill(status.color)
                .frame(width: 8, height: 8)
                .shadow(color: status.color.opacity(0.8), radius: 3)
            Text(status.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if state.settings.wallpaperEnabled {
                Button {
                    state.togglePause()
                } label: {
                    Image(systemName: state.isUserPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 26, height: 22)
                }
                .buttonStyle(.borderless)
                .help(state.isUserPaused ? "Play the wallpaper" : "Pause the wallpaper")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassCard(cornerRadius: 12)
    }

    @ViewBuilder
    private var page: some View {
        switch navigation.page ?? .general {
        case .general: GeneralPage(library: library, showOnboarding: showOnboarding)
        case .wallpaper: WallpaperPage(library: library)
        case .lid: LidPage()
        case .island: IslandPage(island: state.island, nowPlaying: state.island.nowPlaying)
        case .advanced: AdvancedPage()
        case .about: AboutPage()
        }
    }
}

/// Scrollable page body with consistent margins (and room for the transparent titlebar).
/// `scrollTarget` (an `.id` inside the content) scrolls there when it is set.
struct PageScroll<Content: View>: View {
    var scrollTarget: String?
    @ViewBuilder var content: Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    content
                }
                .padding(.horizontal, 24)
                .padding(.top, 34)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: scrollTarget) { target in
                if let target { proxy.scrollTo(target, anchor: .top) }
            }
        }
    }
}

// MARK: - Screenshots (--render-screenshots <dir>)

/// Draws each settings page into `<dir>/<page>.png` and the first and features steps of the guide
/// into `onboarding.png` and `onboarding-features.png` (plus `lid-effects.png`, the whole effect
/// grid in a window made tall enough for it, and `lid-finetune.png`, the Lid Effects page scrolled
/// to Fine-tune with "Fixed starting angle" on), at 2×, using a throwaway demo library and
/// settings domain, then quits. Never starts playback or touches the system wallpaper. The lid
/// controls are drawn as if the Mac had the lid-angle sensor (`assumeLidSensor`).
@MainActor
enum ScreenshotRenderer {
    static func run(outputDirectory dir: URL) async {
        let fm = FileManager.default
        // A throwaway key in the app's own defaults: removing it afterwards leaves nothing behind.
        let settingsKey = "tesseract.screenshotDemoSettings"
        let demoRoot = fm.temporaryDirectory.appendingPathComponent("TesseractScreenshots-\(UUID().uuidString)")
        defer {
            try? fm.removeItem(at: demoRoot)
            UserDefaults.standard.removeObject(forKey: settingsKey)
            NSApp.terminate(nil)
        }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let items = try DemoLibrary.write(to: demoRoot)
            UserDefaults.standard.removeObject(forKey: settingsKey)
            let state = AppState(store: SettingsStore(defaults: .standard, key: settingsKey), libraryRoot: demoRoot)
            var s = TesseractSettings()
            s.assignment.allScreensVideoID = items.first?.id
            s.speed = 1.25
            s.rotateMinutes = 30
            s.onboardingDone = true
            s.lid.enabled = true   // the page and the guide show lid effects switched on
            state.settings = s
            state.isPlaying = true   // as it would look with the wallpaper running

            let settings = SettingsWindowController(state: state, showOnboarding: {}, snapshotMode: true)
            settings.showOffscreen()
            for page in SettingsPage.allCases {
                // Controls draw their accent colours only in the active app (nothing appears on screen;
                // macOS drops an accessory app with no visible window again, so re-activate each time).
                NSApp.activate(ignoringOtherApps: true)
                settings.navigation.page = page
                // The Advanced page needs a few one-second samples for its numbers and sparklines.
                try await Task.sleep(nanoseconds: page == .advanced ? 3_200_000_000 : 700_000_000)
                try capture(settings.window, to: dir.appendingPathComponent("\(page.rawValue).png"))
                if page == .lid, let window = settings.window {
                    // The whole effect grid: the window grows to fit it, scrolled to the section.
                    let frame = window.frame
                    window.setFrame(NSRect(origin: frame.origin,
                                           size: NSSize(width: frame.width, height: Self.effectsWindowHeight)),
                                    display: false)
                    settings.navigation.lidScrollTarget = LidPage.effectsAnchor
                    try await Task.sleep(nanoseconds: 900_000_000)
                    try capture(window, to: dir.appendingPathComponent("lid-effects.png"))
                    window.setFrame(frame, display: false)
                    // The lower half of the page: the starting angle, the clear time and Soft blur,
                    // with the fixed angle on so its slider shows.
                    state.settings.lid.useFixedStart = true
                    settings.navigation.lidScrollTarget = LidPage.fineTuneAnchor
                    try await Task.sleep(nanoseconds: 700_000_000)
                    try capture(window, to: dir.appendingPathComponent("lid-finetune.png"))
                    settings.navigation.lidScrollTarget = nil
                    state.settings.lid.useFixedStart = false
                }
            }
            settings.close()

            // The Picture Options sheet, for the demo picture, with a few options set.
            if let picture = items.first(where: \.isPicture) {
                var options = PictureOptions()
                options.placement = .fit
                options.dim = 0.15
                options.tint = RGBColor(red: 0.55, green: 0.35, blue: 0.95)
                options.motion = .subtle
                state.settings.pictureOptions[picture.id] = options
                NSApp.activate(ignoringOtherApps: true)
                try await capturePictureOptions(state: state, item: picture,
                                                to: dir.appendingPathComponent("picture-options.png"))
            }

            let onboarding = OnboardingWindowController(state: state, snapshotMode: true)
            for (step, name) in [(0, "onboarding"), (2, "onboarding-features")] {
                onboarding.showOffscreen(step: step)
                NSApp.activate(ignoringOtherApps: true)
                try await Task.sleep(nanoseconds: 700_000_000)
                try capture(onboarding.window, to: dir.appendingPathComponent("\(name).png"))
            }
            onboarding.close()
            NSLog("Tesseract: screenshots written to \(dir.path)")
        } catch {
            NSLog("Tesseract: --render-screenshots failed: \(error)")
        }
    }

    private struct CaptureError: Error {}

    /// Hosts the Picture Options sheet in an offscreen window of its own size, waits for its
    /// preview to bake, and captures it.
    @MainActor
    private static func capturePictureOptions(state: AppState, item: VideoItem, to url: URL) async throws {
        // Snapshot mode draws the glass as a flat tint (Liquid Glass can't be cached offscreen).
        let sheet = PictureOptionsSheet(item: item, pictureURL: state.library.fileURL(for: item))
            .environmentObject(state)
            .environment(\.snapshotMode, true)
        let hosting = NSHostingView(rootView: sheet)
        let size = hosting.fittingSize
        let window = KeySnapshotWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                                       styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        // Key, so switches and segments draw their active (accent) colours.
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        // The preview decodes and bakes off the main thread.
        try await Task.sleep(nanoseconds: 1_800_000_000)
        try capture(window, to: url)
    }

    /// Tall enough for the Lid Effects page's whole Effect section (its three groups of tiles).
    static let effectsWindowHeight: CGFloat = 1000

    /// `bitmapImageRepForCachingDisplay` + `cacheDisplay`, at 2× whatever the backing scale.
    static func capture(_ window: NSWindow?, to url: URL) throws {
        guard let view = window?.contentView else { throw CaptureError() }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bounds = view.bounds
        var rep = view.bitmapImageRepForCachingDisplay(in: bounds)
        if rep?.pixelsWide != Int(bounds.width * 2) {
            rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2),
                                   pixelsHigh: Int(bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)
            rep?.size = bounds.size
        }
        guard let rep else { throw CaptureError() }
        view.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CaptureError() }
        try png.write(to: url, options: .atomic)
    }
}

/// A borderless offscreen window that can be key (a plain borderless one can't).
private final class KeySnapshotWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// A few made-up library entries with painted thumbnails, so screenshots show a real-looking grid.
private enum DemoLibrary {
    struct Scene {
        let name: String
        let colors: [CGColor]
        let width: Int, height: Int, duration: Double
        /// A picture (a painted JPEG at its full size) instead of a video.
        var isPicture = false
    }

    static let scenes: [Scene] = [
        Scene(name: "Aurora Ridge", colors: [rgb(0.05, 0.10, 0.22), rgb(0.10, 0.75, 0.62), rgb(0.55, 0.30, 0.90)],
              width: 3840, height: 2160, duration: 24),
        Scene(name: "Neon Rain", colors: [rgb(0.10, 0.02, 0.18), rgb(0.95, 0.20, 0.60), rgb(0.20, 0.80, 1.00)],
              width: 2560, height: 1440, duration: 18),
        Scene(name: "Ocean Drift", colors: [rgb(0.01, 0.12, 0.25), rgb(0.05, 0.45, 0.70), rgb(0.70, 0.90, 0.95)],
              width: 3840, height: 2160, duration: 42),
        Scene(name: "Desert Dusk", colors: [rgb(0.20, 0.08, 0.20), rgb(0.95, 0.45, 0.25), rgb(1.00, 0.80, 0.45)],
              width: 1920, height: 1080, duration: 31),
        Scene(name: "Violet Hour", colors: [rgb(0.08, 0.05, 0.20), rgb(0.55, 0.35, 0.85), rgb(1.00, 0.70, 0.55)],
              width: 1920, height: 1280, duration: 0, isPicture: true),
    ]

    static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }

    static func write(to root: URL) throws -> [VideoItem] {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var items: [VideoItem] = []
        for (index, scene) in scenes.enumerated() {
            let id = UUID()
            let item = VideoItem(id: id, name: scene.name,
                                 fileName: scene.isPicture ? "\(id.uuidString)-picture.jpg" : "\(id.uuidString).mov",
                                 thumbnailName: "\(id.uuidString).jpg", pixelWidth: scene.width,
                                 pixelHeight: scene.height, duration: scene.duration,
                                 addedAt: Date(timeIntervalSince1970: 1_790_000_000 + Double(index) * 3600),
                                 kind: scene.isPicture ? .image : .video)
            if scene.isPicture {
                // The Picture Options sheet decodes the picture itself for its preview.
                try paint(scene, seed: UInt64(index + 1), width: scene.width, height: scene.height)
                    .write(to: root.appendingPathComponent(item.fileName))
            } else {
                try Data().write(to: root.appendingPathComponent(item.fileName))
            }
            try paint(scene, seed: UInt64(index + 1)).write(to: root.appendingPathComponent(item.thumbnailName))
            items.append(item)
        }
        try JSONEncoder().encode(items).write(to: root.appendingPathComponent("library.json"))
        return items
    }

    /// A soft landscape: sky gradient, a glow and two layered hills.
    private static func paint(_ scene: Scene, seed: UInt64, width w: Int = 640, height h: Int = 360) throws -> Data {
        let unit = CGFloat(h) / 360   // the shapes below are laid out for 640×360
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let sky = CGGradient(colorsSpace: space, colors: [scene.colors[0], scene.colors[1]] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: 0, y: 0), options: [])
        let glow = CGGradient(colorsSpace: space, colors: [scene.colors[2], scene.colors[2].copy(alpha: 0)!] as CFArray,
                              locations: [0, 1])!
        let center = CGPoint(x: CGFloat(w) * (0.3 + 0.12 * CGFloat(seed % 4)), y: CGFloat(h) * 0.55)
        ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: 170 * unit, options: [])
        for (layer, alpha) in [(0, 0.55), (1, 0.9)] {
            let path = CGMutablePath()
            let base = CGFloat(h) * (layer == 0 ? 0.42 : 0.26)
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: 0, y: base))
            let phase = CGFloat(seed) * 1.7 + CGFloat(layer) * 2.3
            for x in stride(from: 0, through: w, by: 8) {
                let fx = CGFloat(x)
                let y = base + unit * (28 * sin(fx / (90 * unit) + phase) + 14 * sin(fx / (37 * unit) + phase * 2))
                path.addLine(to: CGPoint(x: fx, y: y))
            }
            path.addLine(to: CGPoint(x: CGFloat(w), y: 0))
            path.closeSubpath()
            ctx.addPath(path)
            ctx.setFillColor(scene.colors[0].copy(alpha: alpha)!)
            ctx.fillPath()
        }
        guard let image = ctx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return jpeg
    }
}
