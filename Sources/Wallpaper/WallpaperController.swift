import AppKit
import AVFoundation
import IOKit.ps
import LidRender
import Metal
import os
import TesseractCore

/// The wallpaper-only lid effect to show on the built-in screen: what the lid session draws,
/// read by the surface once per display refresh on its clock thread (effect, blur, and the
/// progress and defocus at each frame's tick time).
public struct WallpaperLidState {
    public var motion: @Sendable () -> LidMotionSnapshot

    public init(motion: @escaping @Sendable () -> LidMotionSnapshot) {
        self.motion = motion
    }
}

/// The wallpaper lid session as it stands, for diagnostics (`--lid-demo` logging).
public struct WallpaperLidStatus: Equatable {
    /// A session is up (including its clear).
    public var running: Bool
    /// Where its pictures come from: "video", "still" or nil without a session.
    public var source: String?
    public var effect: LidEffect?
    /// The progress of the last frame drawn (nil before the first).
    public var progress: Double?
    public var drawnFrames: Int
    public var presentedFrames: Int
    /// The built-in screen's player layer is shown (it never is hidden); nil when the session's
    /// window has no player (the still host).
    public var playerVisible: Bool?

    public static let idle = WallpaperLidStatus(running: false, source: nil, effect: nil, progress: nil,
                                                drawnFrames: 0, presentedFrames: 0, playerVisible: nil)
}

/// What the wallpaper lid sessions need from the outside world, injectable so the routing can be
/// tested without a built-in screen, a system wallpaper or a display clock.
@MainActor
struct WallpaperLidEnvironment {
    var builtInScreen: () -> NSScreen?
    var desktopImageURL: (NSScreen) -> URL?
    /// Decodes the still (called on a background queue).
    var loadImage: @Sendable (URL, Int) -> CGImage?
    /// The player, how its layer shows the video, and the video's size as shown from the library
    /// (nil if unknown).
    var makeVideoSource: (AVPlayer, LidSourceGravity, CGSize?) -> WallpaperLidSource
    /// Makes a still's source (decode and upload: called on a background queue).
    var makeStillSource: @Sendable (CGImage, MTLDevice) -> WallpaperLidSource?
    var makeSurface: (LidRenderer) -> LidSurface

    static var live: WallpaperLidEnvironment {
        WallpaperLidEnvironment(
            builtInScreen: { WallpaperController.liveBuiltInScreen() },
            desktopImageURL: { NSWorkspace.shared.desktopImageURL(for: $0) },
            loadImage: { StillFrameSource.downsampledImage(at: $0, maxPixelSize: $1) },
            makeVideoSource: { VideoFrameSource(player: $0, gravity: $1, knownSize: $2) },
            makeStillSource: { StillFrameSource(image: $0, device: $1) },
            makeSurface: { renderer in
                let surface = LidSurface(renderer: renderer)
                surface.perfLabel = "wallpaper"
                return surface
            })
    }
}

/// Owns the desktop-level wallpaper windows and the looping players behind them, and
/// pauses playback according to the user's pause rules (covered, asleep/locked,
/// Low Power Mode, on battery).
///
/// - One `AVQueuePlayer` + `AVPlayerLooper` per distinct video, shared by every screen showing it.
/// - A picture is decoded and baked with its options (`PictureCompositor`) once per screen size
///   off the main thread, cached, and shown as a plain layer: no timers, no per-frame work. Its
///   gentle motion (if any) is a Core Animation that pauses under the same rules as a video.
/// - New content replaces the old once it is ready: a cut, or a 0.8 s crossfade
///   (`SlideshowSettings.transition`), the old windows staying up underneath until then.
/// - `apply(_:)` is idempotent: windows/players are rebuilt only when what is shown changes;
///   everything else just re-evaluates playback.
/// - Call `stop()` to release every window, player and observer.
/// - `setLid(_:)` drives the wallpaper-only lid effect on the built-in screen, drawn with Metal
///   (`LidSurface`) from the playing video (`VideoFrameSource`), or from a still: the picture
///   shown there, or the system wallpaper when that screen has no wallpaper of ours
///   (`StillFrameSource`). A still is built off the main thread and kept across sessions, keyed by
///   what it was made from (`LidStillOrigin`), so a session normally starts from it at once.
///   While it is non-nil the built-in screen's player ignores the automatic pause rules except
///   "covered" (an effect under other windows is seen by nobody, so a covered wallpaper still
///   stops decoding); an explicit user pause still wins. `nil` lets the surface clear, then
///   removes it.
///
/// Call stop() before releasing.
@MainActor
public final class WallpaperController {
    /// Called with `true` while any wallpaper is playing; fires only on actual changes.
    public var onStateChange: ((Bool) -> Void)?
    /// Called by the rotate timer (only scheduled when `rotateMinutes > 0`).
    public var onRotateRequest: (() -> Void)?
    public private(set) var isPlaying = false

    private let library: VideoLibrary
    private var settings: TesseractSettings?
    private var lastPlan: Plan?
    private var players: [UUID: SharedPlayer] = [:]
    private var placed: [PlacedWindow] = []
    /// The previous windows (and players only they used), kept on screen until the new ones are
    /// shown (and, with a crossfade, have faded in over them).
    private var retiring: (windows: [WallpaperWindow], players: [SharedPlayer]) = ([], [])
    /// Bumped per rebuild; a picture prepared for an older one is dropped.
    private var rebuildGeneration = 0
    /// The current rebuild's windows have been ordered in.
    private var revealed = true
    /// Baked pictures by file, options and screen pixel size (kept for what is shown).
    private var pictureCache: [PictureKey: CGImage] = [:]

    private var observers: ObserverBag?
    private var screensAsleep = false
    private var sessionInactive = false
    private var screenLocked = false
    private var onBattery = false

    private var rotateTimer: Timer?
    private var rotateMinutes = 0

    /// Non-nil while the lid effect is wanted.
    private var lidMotion: (@Sendable () -> LidMotionSnapshot)?
    /// The session on the built-in screen (kept through its clear).
    private var lidSession: WallpaperLidSession?
    /// The compiled lid pipelines, kept for the controller's life (no GPU work outside sessions).
    private var lidRenderer: LidRenderer?
    /// The last session's numbers, kept after it is removed (diagnostics).
    private var lastLidStatus = WallpaperLidStatus.idle
    /// Bumped whenever a pending still load becomes stale.
    private var stillGeneration = 0
    private var stillLoading: String?
    /// The load in flight, cancelled when it goes stale (so it makes no texture).
    private var stillTicket: StillLoadTicket?
    /// Set when the system wallpaper had no URL or couldn't be decoded; no further attempts are
    /// made until the lid session ends.
    private var stillFailed = false
    /// The last still source built (a picture's or the system wallpaper's), kept across sessions.
    private var lidStill: LidStill?
    /// A picture still being built off main, and its generation (a newer build or `stop` makes it
    /// stale).
    private var pictureStillBuild: (origin: LidStillOrigin, generation: Int)?
    private var pictureStillGeneration = 0
    /// The still for the built-in screen is built ahead of the first session (lid effects on, in
    /// Wallpaper only).
    private var prepareStillAhead = false

    private static let log = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "lid")
    /// Tests inject their own.
    var lidEnvironment = WallpaperLidEnvironment.live

    public init(library: VideoLibrary) {
        self.library = library
    }

    public static func screenKey(_ s: NSScreen) -> String {
        let number = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let displayID = CGDirectDisplayID(number?.uint32Value ?? 0)
        return "\(s.localizedName)#\(displayID)"
    }

    // MARK: - Public API

    public func apply(_ settings: TesseractSettings) {
        self.settings = settings
        installObserversIfNeeded()
        refresh()
        updateRotateTimer()
    }

    public func stop() {
        lidMotion = nil
        cancelStillLoad()
        lidSession?.tearDownNow()
        dropLidStill()
        rebuildGeneration += 1
        retireNow()
        pictureCache.removeAll()
        rotateTimer?.invalidate()
        rotateTimer = nil
        rotateMinutes = 0
        observers?.removeAll()
        observers = nil
        tearDownWindows()
        for p in players.values { p.invalidate() }
        players.removeAll()
        lastPlan = nil
        settings = nil
        setPlaying(false)
    }

    // MARK: - Plan / rebuild

    private struct Plan: Equatable {
        struct Screen: Equatable {
            let key: String
            let frame: CGRect
            let videoID: UUID
            let url: URL
            let kind: MediaKind
            /// A picture's options (nil for a video).
            let options: PictureOptions?
        }
        var fit: FitMode
        var screens: [Screen]

        func sameContent(as other: Plan) -> Bool { screens == other.screens }
    }

    private struct PlacedWindow {
        let window: WallpaperWindow
        let videoID: UUID
        let screenKey: String
        /// Shown on screen (a picture: once its image is ready).
        var ready: Bool
    }

    /// A baked picture: the file, its options (without motion, which doesn't change the image)
    /// and the screen's pixel size.
    private struct PictureKey: Hashable {
        let url: URL
        let options: PictureOptions
        let width: Int
        let height: Int
        let scale: CGFloat
    }

    /// What a lid still source was made from: the same origin always gives the same picture.
    enum LidStillOrigin: Equatable {
        /// The built-in screen's baked picture (by identity: options and placement are baked in)
        /// cropped to `rect`, what its motion shows (the whole picture without motion).
        case picture(ObjectIdentifier, rect: CGRect)
        /// The system wallpaper file, its modification date and the size it is decoded to.
        case system(URL, modified: Date?, maxPixels: Int)
    }

    /// A built lid still source. `image` keeps a picture's baked image alive, so its identity in
    /// `origin` can't be reused by another image while the source is kept.
    private struct LidStill {
        let origin: LidStillOrigin
        let image: CGImage?
        let source: WallpaperLidSource
    }

    /// The origin of the cached still (tests).
    var cachedLidStillOrigin: LidStillOrigin? { lidStill?.origin }

    /// The windows of the current layout (tests).
    var placedWindows: [WallpaperWindow] { placed.map(\.window) }

    private func makePlan(_ s: TesseractSettings) -> Plan {
        guard s.wallpaperEnabled else { return Plan(fit: s.fit, screens: []) }
        let fm = FileManager.default
        var screens: [Plan.Screen] = []
        for screen in NSScreen.screens {
            let key = Self.screenKey(screen)
            guard let id = s.assignment.resolve(screenKey: key),
                  let item = library.items.first(where: { $0.id == id }) else { continue }
            let url = library.fileURL(for: item)
            guard fm.fileExists(atPath: url.path) else { continue }
            screens.append(Plan.Screen(key: key, frame: screen.frame, videoID: id, url: url, kind: item.kind,
                                       options: item.isPicture ? s.options(for: id) : nil))
        }
        return Plan(fit: s.fit, screens: screens)
    }

    /// Diffs the desired layout against the last applied one, rebuilds only if needed,
    /// then re-evaluates playback.
    private func refresh() {
        guard let s = settings else { return }
        let plan = makePlan(s)
        if let last = lastPlan, last.sameContent(as: plan) {
            if last.fit != plan.fit {
                for p in placed { p.window.setFit(plan.fit) }
            }
        } else {
            rebuild(plan)
        }
        lastPlan = plan
        evaluatePlayback()
    }

    private func rebuild(_ plan: Plan) {
        // A session on a window about to go goes with it (a new one starts once the new windows show).
        if let session = lidSession, placed.contains(where: { $0.window === session.window }) {
            session.tearDownNow()
        }
        // A replacement still in progress finishes at once; the windows shown now stay up until
        // the new ones are ready, those never shown go now.
        retireNow()
        let shown = placed.filter(\.ready).map(\.window)
        for p in placed where !p.ready { p.window.tearDown() }
        placed.removeAll()

        var needed: [UUID: URL] = [:]
        for s in plan.screens where s.kind == .video { needed[s.videoID] = s.url }
        // Release players no longer shown (or whose file moved), after the old windows go; keep
        // the rest decoding-ready.
        var oldPlayers: [SharedPlayer] = []
        for (id, p) in players where needed[id] != p.url {
            players[id] = nil
            if shown.isEmpty { p.invalidate() } else { oldPlayers.append(p) }
        }
        for (id, url) in needed where players[id] == nil {
            players[id] = SharedPlayer(url: url)
        }
        retiring = (shown, oldPlayers)

        rebuildGeneration += 1
        let generation = rebuildGeneration
        revealed = false
        var byKey: [String: NSScreen] = [:]
        for screen in NSScreen.screens { byKey[Self.screenKey(screen)] = screen }
        placed = plan.screens.compactMap { s in
            guard let screen = byKey[s.key] else { return nil }
            if s.kind == .image {
                let w = WallpaperWindow(screen: screen, pictureMotion: s.options?.motion ?? .off)
                return PlacedWindow(window: w, videoID: s.videoID, screenKey: s.key, ready: false)
            }
            guard let p = players[s.videoID] else { return nil }
            let w = WallpaperWindow(screen: screen, player: p.player, fit: plan.fit)
            // Replacing something on screen: shown once it has a frame (no swap to black).
            return PlacedWindow(window: w, videoID: s.videoID, screenKey: s.key, ready: shown.isEmpty)
        }
        let transition = settings?.slideshow.transition ?? .crossfade
        for p in placed where !p.ready && p.window.hasPlayer {
            let key = p.screenKey
            p.window.whenReadyForDisplay(timeout: Self.videoReadyTimeout) { [weak self] in
                self?.windowReady(screenKey: key, generation: generation, transition: transition)
            }
        }
        for s in plan.screens where s.kind == .image {
            guard let screen = byKey[s.key] else { continue }
            preparePicture(s, screen: screen, generation: generation, transition: transition)
        }
        revealIfReady(generation: generation, transition: transition)
    }

    /// Bakes (or takes from the cache) the picture for screen `s`, off the main thread, then shows it.
    private func preparePicture(_ s: Plan.Screen, screen: NSScreen, generation: Int, transition: SlideTransition) {
        let scale = screen.backingScaleFactor
        let width = Int((s.frame.width * scale).rounded())
        let height = Int((s.frame.height * scale).rounded())
        var options = s.options ?? PictureOptions()
        options.motion = .off
        let key = PictureKey(url: s.url, options: options, width: width, height: height, scale: scale)
        if let cached = pictureCache[key] {
            pictureReady(cached, key: key, screenKey: s.key, generation: generation, transition: transition)
            return
        }
        let url = s.url
        // Decoded large enough for any placement, never the full size of a huge original.
        let maxPixels = max(width, height) * 2
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = StillFrameSource.downsampledImage(at: url, maxPixelSize: maxPixels).flatMap {
                PictureCompositor.render($0, options: options, width: width, height: height, scale: scale)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, generation == self.rebuildGeneration else { return }
                    if image == nil { Self.log.log("picture could not be shown file=\(url.lastPathComponent, privacy: .public)") }
                    self.pictureReady(image, key: key, screenKey: s.key, generation: generation, transition: transition)
                }
            }
        }
    }

    private func pictureReady(_ image: CGImage?, key: PictureKey, screenKey: String, generation: Int,
                              transition: SlideTransition) {
        guard generation == rebuildGeneration,
              let index = placed.firstIndex(where: { $0.screenKey == screenKey && !$0.ready }) else { return }
        if let image {
            pictureCache[key] = image
            placed[index].window.setPicture(image)
            placed[index].ready = true
        } else {
            // Undecodable: no window rather than a black one, so the system wallpaper shows there
            // (and a lid session uses its still).
            placed[index].window.tearDown()
            placed.remove(at: index)
        }
        revealIfReady(generation: generation, transition: transition)
    }

    /// The longest a swapped-in video waits for its first frame before it is shown anyway.
    static let videoReadyTimeout: TimeInterval = 1

    private func windowReady(screenKey: String, generation: Int, transition: SlideTransition) {
        guard generation == rebuildGeneration,
              let index = placed.firstIndex(where: { $0.screenKey == screenKey && !$0.ready }) else { return }
        placed[index].ready = true
        revealIfReady(generation: generation, transition: transition)
    }

    /// Once every new window is ready: orders them in (fading in over the old ones with a
    /// crossfade), then removes the old ones and drops cached pictures no longer shown.
    private func revealIfReady(generation: Int, transition: SlideTransition) {
        guard generation == rebuildGeneration, !revealed, placed.allSatisfy(\.ready) else { return }
        revealed = true
        let fade = transition == .crossfade && !retiring.windows.isEmpty && !placed.isEmpty
        var fading = placed.count
        for p in placed {
            p.window.orderFront(nil)
            if fade {
                p.window.fadeIn(seconds: SlideshowSettings.crossfadeSeconds) { [weak self] in
                    fading -= 1
                    guard fading == 0, let self, generation == self.rebuildGeneration else { return }
                    self.retireNow()
                }
            }
        }
        if !fade { retireNow() }
        let shownKeys = Set(placed.compactMap { p in p.window.pictureImage.map { ObjectIdentifier($0) } })
        pictureCache = pictureCache.filter { shownKeys.contains(ObjectIdentifier($0.value)) }
        // The lid is mid-effect: carry it over to the new built-in window (or a still).
        if lidMotion != nil { showLid() }
        evaluatePlayback()
        prepareLidStill()
        // A freshly ordered window's first occlusion notification can arrive late (or not at all if
        // nothing changes), which would leave playback paused. Read the occlusion state once more
        // shortly after ordering front.
        if !placed.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated { self?.evaluatePlayback() }
            }
        }
    }

    /// Removes the previous windows and releases the players only they used.
    private func retireNow() {
        for window in retiring.windows { window.tearDown() }
        for player in retiring.players { player.invalidate() }
        retiring = ([], [])
    }

    private func tearDownWindows() {
        for p in placed { p.window.tearDown() }
        placed.removeAll()
        revealed = true
    }

    // MARK: - Playback

    /// The built-in screen's player ignores the automatic pause rules (except "covered"): while
    /// the lid effect is wanted and until its session is removed (its clear included).
    var lidOverridesPauseRules: Bool { lidMotion != nil || lidSession != nil }

    private func evaluatePlayback() {
        guard let s = settings else { setPlaying(false); return }
        let asleep = screensAsleep || sessionInactive || screenLocked
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let rate = Float(s.speed)
        // While the lid effect shows, the built-in screen's video plays regardless of the automatic
        // rules (asleep/locked, Low Power Mode, battery); a user pause still applies, and so does
        // "covered": an effect under other windows is seen by nobody, so it isn't worth a decoder.
        let lidKey = lidOverridesPauseRules ? builtInScreen().map(Self.screenKey) : nil
        var anyPlaying = false
        for (id, p) in players {
            // Visibility is per player: a video whose every screen is covered stops decoding
            // even while another screen's video keeps playing.
            let visible = placed.contains { $0.videoID == id && $0.window.occlusionState.contains(.visible) }
            let lidOverride = lidKey.map { key in placed.contains { $0.videoID == id && $0.screenKey == key } } ?? false
            let conditions = PlaybackConditions(userPaused: s.userPaused, asleepOrLocked: asleep && !lidOverride,
                                                anyWindowVisible: visible,
                                                lowPowerMode: lowPower && !lidOverride,
                                                onBattery: onBattery && !lidOverride)
            let play = PlaybackPolicy.shouldPlay(conditions, rules: s.pause, wallpaperEnabled: s.wallpaperEnabled)
            if play {
                if p.player.rate != rate { p.player.rate = rate }
                anyPlaying = true
            } else if p.player.rate != 0 {
                p.player.pause()
            }
        }
        // A picture "plays" under the same rules: its gentle motion runs or holds still (a static
        // picture has nothing to pause, but counts as shown for the slideshow).
        // The built-in screen's picture holds its motion still for the whole lid session (the
        // clear included): the session's source is the frame shown when it began.
        for p in placed where p.window.isPicture && p.ready {
            let visible = p.window.occlusionState.contains(.visible)
            let conditions = PlaybackConditions(userPaused: s.userPaused, asleepOrLocked: asleep,
                                                anyWindowVisible: visible, lowPowerMode: lowPower,
                                                onBattery: onBattery)
            let play = PlaybackPolicy.shouldPlay(conditions, rules: s.pause, wallpaperEnabled: s.wallpaperEnabled)
            let heldForLid = lidKey == p.screenKey
            p.window.setMotionPaused(!play || heldForLid)
            if play { anyPlaying = true }
        }
        setPlaying(anyPlaying)
    }

    private func setPlaying(_ playing: Bool) {
        guard playing != isPlaying else { return }
        isPlaying = playing
        onStateChange?(playing)
    }

    // MARK: - Lid effect

    /// Shows the wallpaper-only lid effect on the built-in screen (`CGDisplayIsBuiltin`), or, with
    /// `nil`, lets it clear and removes it, then re-evaluates playback. A non-nil state while a
    /// session runs only swaps the motion (a session in its clear continues). External screens
    /// are never touched; without a built-in screen (clamshell) this does nothing.
    public func setLid(_ state: WallpaperLidState?) {
        let wasActive = lidMotion != nil
        guard let state, builtInScreen() != nil else {
            lidMotion = nil
            if wasActive { hideLid() }
            return
        }
        lidMotion = state.motion
        // Playback first, so the video output has frames to give.
        if !wasActive { evaluatePlayback() }
        showLid()
    }

    /// Compiles the lid shaders in the background, so the first session draws at once. Nothing
    /// is drawn or polled. With `prepareStill` (Wallpaper only), the built-in screen's still (its
    /// picture without motion, or the system wallpaper when it shows nothing of ours) is also
    /// built off the main thread now and whenever it changes, so a session starts from it at once;
    /// without, any kept still is dropped.
    public func warmUpLid(prepareStill: Bool = true) {
        lidRendererInstance()?.warmUp()
        prepareStillAhead = prepareStill
        if prepareStill { prepareLidStill() } else if lidMotion == nil, lidSession == nil { dropLidStill() }
    }

    /// Lid effects are off: drops the kept still (its texture) and builds none ahead.
    public func releaseLidStill() {
        prepareStillAhead = false
        dropLidStill()
    }

    private func dropLidStill() {
        lidStill = nil
        pictureStillBuild = nil
        pictureStillGeneration += 1
    }

    /// Outside a session, a still is kept only where one is built ahead: with prepare-ahead off
    /// (lid effects off, Whole desktop and its fallback, a demo) or for a picture with motion, a
    /// still built on demand is dropped once nothing needs it (about 22 MB at the panel's size).
    private func settleKeptStill() {
        guard lidMotion == nil, lidSession == nil else { return }
        if prepareStillAhead { prepareLidStill() } else { dropLidStill() }
    }

    /// Builds the built-in screen's still ahead of the next session if it isn't kept already (and
    /// drops a kept one that no longer matches what that screen shows). Not during a session, nor
    /// for a picture with motion (each session crops what shows then), nor for a video.
    private func prepareLidStill() {
        guard prepareStillAhead, lidMotion == nil, lidSession == nil, let screen = builtInScreen(),
              let renderer = lidRendererInstance() else { return }
        let key = Self.screenKey(screen)
        if let placedWindow = placed.first(where: { $0.screenKey == key }) {
            let window = placedWindow.window
            guard window.isPicture, placedWindow.ready, revealed, !window.hasPictureMotion,
                  let picture = window.pictureImage, let rect = window.visiblePictureRect() else {
                if !placedWindow.ready || !revealed { return }   // decided once it shows
                dropLidStill()
                return
            }
            let origin = LidStillOrigin.picture(ObjectIdentifier(picture), rect: rect)
            guard lidStill?.origin != origin else { return }
            lidStill = nil
            buildPictureStill(origin: origin, image: window.visiblePicture() ?? picture, retaining: picture,
                              device: renderer.device)
            return
        }
        guard !stillFailed, let url = lidEnvironment.desktopImageURL(screen) else { return }
        guard lidStill?.origin != Self.systemStillOrigin(url: url, screen: screen) else { return }
        lidStill = nil
        loadStill(for: screen, key: key)
    }

    /// Makes a picture's still source off the main thread (a draw and a 20-odd MB upload at the
    /// panel's size), keeps it, then starts the session if the lid effect is waiting for it.
    private func buildPictureStill(origin: LidStillOrigin, image: CGImage, retaining picture: CGImage,
                                   device: MTLDevice) {
        guard pictureStillBuild?.origin != origin else { return }
        // The built-in screen shows this picture now: a system-wallpaper load still in flight is
        // stale, and must not replace the picture's still when it lands.
        cancelStillLoad()
        pictureStillGeneration += 1
        let generation = pictureStillGeneration
        pictureStillBuild = (origin, generation)
        let make = lidEnvironment.makeStillSource
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let source = make(image, device)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.pictureStillBuild?.generation == generation else { return }
                    self.pictureStillBuild = nil
                    guard let source else {
                        Self.log.log("lid wallpaper still unavailable reason=picture-texture")
                        return
                    }
                    self.lidStill = LidStill(origin: origin, image: picture, source: source)
                    if self.lidMotion != nil { self.showLid() } else { self.settleKeptStill() }
                }
            }
        }
    }

    static func systemStillOrigin(url: URL, screen: NSScreen) -> LidStillOrigin {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return .system(url, modified: modified, maxPixels: systemStillMaxPixels(screen))
    }

    /// The system wallpaper is decoded to the screen's pixel size on its long side.
    private static func systemStillMaxPixels(_ screen: NSScreen) -> Int {
        Int((max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor).rounded())
    }

    /// The built-in screen's lid session (or the last one, once removed).
    public var lidStatus: WallpaperLidStatus {
        guard let session = lidSession else { return lastLidStatus }
        return status(of: session, running: true)
    }

    private func status(of session: WallpaperLidSession, running: Bool) -> WallpaperLidStatus {
        let stats = session.surface.stats
        return WallpaperLidStatus(running: running, source: session.source.kind, effect: session.effect,
                                  progress: stats.lastProgress, drawnFrames: stats.drawnFrames,
                                  presentedFrames: stats.presentedFrames,
                                  playerVisible: session.window.hasPlayer ? session.window.isPlayerLayerVisible : nil)
    }

    /// The renderer shared with the Whole-desktop overlay (`LidRenderer.shared()`).
    private func lidRendererInstance() -> LidRenderer? {
        if let lidRenderer { return lidRenderer }
        lidRenderer = LidRenderer.shared()
        return lidRenderer
    }

    /// Starts (or continues) the session on the built-in screen's video window, or on a host
    /// window with a still of the system wallpaper when that screen shows no video.
    private func showLid() {
        guard let motion = lidMotion, let screen = builtInScreen() else { return }
        let key = Self.screenKey(screen)
        if let placedWindow = placed.first(where: { $0.screenKey == key }), placedWindow.window.isPicture {
            cancelStillLoad()
            // Not shown yet: the session starts once it is (`revealIfReady`).
            guard revealed, placedWindow.ready else { return }
            if let session = lidSession, session.window === placedWindow.window, !session.isRemoved {
                session.begin(motion: motion)
                return
            }
            lidSession?.tearDownNow()
            // The motion is held still for the session (`evaluatePlayback`), then the source is the
            // frame on screen: the shown picture (options and placement baked in), cropped to what
            // the zoom and pan show. The aspect-fill fit scales the crop back exactly.
            evaluatePlayback()
            let window = placedWindow.window
            guard let picture = window.pictureImage, let rect = window.visiblePictureRect(),
                  let renderer = lidRendererInstance() else { return }
            let origin = LidStillOrigin.picture(ObjectIdentifier(picture), rect: rect)
            guard let still = lidStill, still.origin == origin else {
                // Not kept (a new picture, or another crop with motion on): built off the main
                // thread, then this runs again and starts from it. The fade-in starts at the
                // progress the first frame is drawn at.
                buildPictureStill(origin: origin, image: window.visiblePicture() ?? picture, retaining: picture,
                                  device: renderer.device)
                return
            }
            startSession(window: window, key: key, screen: screen, source: still.source, ownsWindow: false,
                         motion: motion)
            return
        }
        if let placedWindow = placed.first(where: { $0.screenKey == key }),
           let player = players[placedWindow.videoID]?.player {
            cancelStillLoad()
            // Not shown yet (a swapped-in video waiting for its first frame): the session starts
            // once it is (`revealIfReady`), never on a window still ordered out.
            guard revealed, placedWindow.ready else { return }
            if let session = lidSession, session.window === placedWindow.window, !session.isRemoved {
                session.begin(motion: motion)
                return
            }
            lidSession?.tearDownNow()
            let size = library.items.first { $0.id == placedWindow.videoID }.flatMap { item in
                item.pixelWidth > 0 && item.pixelHeight > 0
                    ? CGSize(width: item.pixelWidth, height: item.pixelHeight) : nil
            }
            let source = lidEnvironment.makeVideoSource(player, placedWindow.window.lidGravity, size)
            startSession(window: placedWindow.window, key: key, screen: screen, source: source, ownsWindow: false,
                         motion: motion)
            return
        }
        if let session = lidSession, session.ownsWindow, session.screenKey == key, !session.isRemoved {
            session.begin(motion: motion)
            return
        }
        lidSession?.tearDownNow()
        loadStill(for: screen, key: key)
    }

    private func startSession(window: WallpaperWindow, key: String, screen: NSScreen, source: WallpaperLidSource,
                              ownsWindow: Bool, motion: @escaping @Sendable () -> LidMotionSnapshot) {
        guard let renderer = lidRendererInstance() else {
            source.stop()
            if ownsWindow { window.tearDown() }
            return
        }
        let session = WallpaperLidSession(window: window, screenKey: key, displayID: Self.displayID(screen),
                                          surface: lidEnvironment.makeSurface(renderer), source: source,
                                          ownsWindow: ownsWindow)
        session.onRemoved = { [weak self] removed in self?.sessionRemoved(removed) }
        lidSession = session
        session.begin(motion: motion)
        let size = session.view.surface.layer.drawableSize
        // A covered wallpaper window draws nothing (the display clock waits until it is visible).
        let visible = window.occlusionState.contains(.visible)
        Self.log.log("lid wallpaper shown effect=\(session.effect?.name ?? "?", privacy: .public) source=\(source.kind, privacy: .public) drawable=\(Int(size.width), privacy: .public)x\(Int(size.height), privacy: .public) visible=\(visible, privacy: .public)")
    }

    private func sessionRemoved(_ session: WallpaperLidSession) {
        let status = status(of: session, running: false)
        lastLidStatus = status
        let stats = session.surface.stats
        Self.log.log("lid wallpaper removed source=\(session.source.kind, privacy: .public) ticks=\(stats.ticks, privacy: .public) drawn=\(stats.drawnFrames, privacy: .public) presented=\(stats.presentedFrames, privacy: .public) fadeStart=\(stats.fadeStart.map { String(format: "%.3f", $0) } ?? "none", privacy: .public)")
        guard lidSession === session else { return }
        lidSession = nil
        // The pause-rule override lasted until now (the clear included).
        evaluatePlayback()
        settleKeptStill()
    }

    private func hideLid() {
        // A load built ahead stays useful after a quick close and open (nothing else would build
        // it again before the next session); one only this session wanted is stale now.
        if !prepareStillAhead { cancelStillLoad() }
        stillFailed = false
        // The session stays `lidSession` through its clear, so a new `setLid` can continue it;
        // playback is re-evaluated once it is removed.
        if let session = lidSession {
            session.end()
        } else {
            evaluatePlayback()
            settleKeptStill()
        }
    }

    /// The system wallpaper can't be shown this session: logged once (no retry until it ends).
    private func stillUnavailable(_ reason: String) {
        stillFailed = true
        Self.log.log("lid wallpaper still unavailable reason=\(reason, privacy: .public)")
    }

    /// Starts a session with the built-in screen's system wallpaper on a transparent host window:
    /// at once from the kept still if it was made from the same file and size, otherwise once it
    /// has been decoded and uploaded off the main thread (if the lid effect still needs it then).
    /// Without a lid effect (`prepareLidStill`) it only builds and keeps the still.
    private func loadStill(for screen: NSScreen, key: String) {
        guard stillLoading != key, !stillFailed else { return }
        guard let url = lidEnvironment.desktopImageURL(screen) else {
            if lidMotion != nil { stillUnavailable("no-desktop-image-url") }
            return
        }
        let origin = Self.systemStillOrigin(url: url, screen: screen)
        if let still = lidStill, still.origin == origin {
            startStillSession(source: still.source, screen: screen, key: key)
            return
        }
        stillGeneration += 1
        let generation = stillGeneration
        let cancelled = StillLoadTicket()
        stillTicket?.cancel()
        stillTicket = cancelled
        stillLoading = key
        let maxPixels = Self.systemStillMaxPixels(screen)
        let loadImage = lidEnvironment.loadImage
        let makeSource = lidEnvironment.makeStillSource
        let device = lidRendererInstance()?.device
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = loadImage(url, maxPixels)
            // Stale already (the effect ended): no texture is made.
            let source = cancelled.isCancelled ? nil : image.flatMap { image in device.flatMap { makeSource(image, $0) } }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Stale (the effect ended or moved on meanwhile): nothing is made.
                    guard let self, generation == self.stillGeneration else { return }
                    self.stillLoading = nil
                    self.stillTicket = nil
                    let wanted = self.lidMotion != nil
                    guard image != nil else {
                        if wanted { self.stillUnavailable("decode-failed") }
                        return
                    }
                    guard let source else {
                        if wanted { self.stillUnavailable("no-texture") }
                        return
                    }
                    // Only while that screen still shows the system wallpaper (no window of ours,
                    // say a picture whose still is kept by now).
                    guard let screen = self.builtInScreen(), Self.screenKey(screen) == key,
                          !self.placed.contains(where: { $0.screenKey == key }) else { return }
                    self.lidStill = LidStill(origin: origin, image: nil, source: source)
                    guard wanted else { self.settleKeptStill(); return }
                    guard self.lidSession == nil || self.lidSession?.isRemoved == true else { return }
                    self.startStillSession(source: source, screen: screen, key: key)
                }
            }
        }
    }

    private func startStillSession(source: WallpaperLidSource, screen: NSScreen, key: String) {
        guard let motion = lidMotion else { return }
        let window = WallpaperWindow(lidHostOn: screen)
        window.orderFront(nil)
        startSession(window: window, key: key, screen: screen, source: source, ownsWindow: true, motion: motion)
    }

    private func cancelStillLoad() {
        stillGeneration += 1   // a load still in flight is now stale
        stillLoading = nil
        stillTicket?.cancel()
        stillTicket = nil
    }

    /// The built-in screen, as the environment reports it.
    private func builtInScreen() -> NSScreen? {
        lidEnvironment.builtInScreen()
    }

    /// The connected built-in display, if any (none in clamshell mode).
    static func liveBuiltInScreen() -> NSScreen? {
        let screens = NSScreen.screens
        let entries = screens.map { (key: screenKey($0), isBuiltIn: CGDisplayIsBuiltin(displayID($0)) != 0) }
        guard let key = LidTargets.builtInKey(entries) else { return nil }
        return screens.first { screenKey($0) == key }
    }

    private static func displayID(_ s: NSScreen) -> CGDirectDisplayID {
        let number = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return CGDirectDisplayID(number?.uint32Value ?? 0)
    }

    // MARK: - Rotate timer

    private func updateRotateTimer() {
        let minutes: Int
        if let s = settings, s.wallpaperEnabled { minutes = max(0, s.rotateMinutes) } else { minutes = 0 }
        guard minutes != rotateMinutes || (minutes > 0) != (rotateTimer != nil) else { return }
        rotateTimer?.invalidate()
        rotateTimer = nil
        rotateMinutes = minutes
        guard minutes > 0 else { return }
        let interval = TimeInterval(minutes * 60)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            // Self-cleaning if the controller is released without stop().
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                // Rotating while paused/asleep/covered would only spin up an unseen decoder, and
                // during a lid session it would swap the effect's source mid-fold.
                guard self.isPlaying, !self.lidOverridesPauseRules else { return }
                self.onRotateRequest?()
            }
        }
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        rotateTimer = timer
    }

    // MARK: - Observers

    private func installObserversIfNeeded() {
        guard observers == nil else { return }
        // State flags can't be queried; assume awake/unlocked when (re)starting.
        screensAsleep = false
        sessionInactive = false
        screenLocked = false
        onBattery = Self.isOnBattery()

        let bag = ObserverBag()
        let nc = NotificationCenter.default
        let ws = NSWorkspace.shared.notificationCenter

        bag.observe(nc, NSWindow.didChangeOcclusionStateNotification) { [weak self] note in
            guard let object = note.object as AnyObject? else { return }
            let windowID = ObjectIdentifier(object)
            MainActor.assumeIsolated {
                guard let self,
                      self.placed.contains(where: { ObjectIdentifier($0.window) == windowID }) else { return }
                self.evaluatePlayback()
            }
        }
        bag.observe(nc, NSApplication.didChangeScreenParametersNotification) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
                // A new size or built-in screen: the kept still may no longer match.
                self?.prepareLidStill()
            }
        }
        bag.observe(nc, .NSProcessInfoPowerStateDidChange) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluatePlayback() }
        }
        bag.observe(ws, NSWorkspace.screensDidSleepNotification) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensAsleep = true; self?.evaluatePlayback() }
        }
        bag.observe(ws, NSWorkspace.screensDidWakeNotification) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensAsleep = false; self?.evaluatePlayback() }
        }
        bag.observe(ws, NSWorkspace.sessionDidResignActiveNotification) { [weak self] _ in
            MainActor.assumeIsolated { self?.sessionInactive = true; self?.evaluatePlayback() }
        }
        bag.observe(ws, NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] _ in
            MainActor.assumeIsolated { self?.sessionInactive = false; self?.evaluatePlayback() }
        }
        // Accessory apps are usually inactive, so ask for immediate (not deferred) delivery.
        bag.observeDistributedImmediately(Notification.Name("com.apple.screenIsLocked")) { [weak self] in
            MainActor.assumeIsolated { self?.screenLocked = true; self?.evaluatePlayback() }
        }
        bag.observeDistributedImmediately(Notification.Name("com.apple.screenIsUnlocked")) { [weak self] in
            MainActor.assumeIsolated { self?.screenLocked = false; self?.evaluatePlayback() }
        }
        bag.observePowerSources { [weak self] in
            MainActor.assumeIsolated { self?.powerSourceChanged() }
        }
        observers = bag
    }

    private func powerSourceChanged() {
        let battery = Self.isOnBattery()
        guard battery != onBattery else { return }
        onBattery = battery
        evaluatePlayback()
    }

    private static func isOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }
}

// MARK: - Shared player

@MainActor
private final class SharedPlayer {
    let url: URL
    let player: AVQueuePlayer
    private var looper: AVPlayerLooper?

    init(url: URL) {
        self.url = url
        player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.automaticallyWaitsToMinimizeStalling = false
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 2   // keep only ~2 s decoded ahead
        looper = AVPlayerLooper(player: player, templateItem: item)
    }

    /// Stops looping and drops all items so the decoder is released.
    func invalidate() {
        looper?.disableLooping()
        looper = nil
        player.pause()
        player.removeAllItems()
    }
}

// MARK: - Observer bookkeeping

/// Holds notification tokens and the IOKit power-source run-loop source. Everything is
/// removed in `removeAll()` or, as a safety net, when the bag is deallocated.
private final class ObserverBag {
    /// Retained by the IOKit callback context; outlives nothing but this bag.
    private final class PowerCallbackBox {
        let fire: () -> Void
        init(_ fire: @escaping () -> Void) { self.fire = fire }
    }

    private var tokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var powerSource: CFRunLoopSource?
    private var powerBox: Unmanaged<PowerCallbackBox>?
    private var distributedTargets: [DistributedTarget] = []

    /// Selector target for distributed notifications (the block API has no suspension behaviour).
    private final class DistributedTarget: NSObject {
        private let handler: @Sendable () -> Void
        init(_ handler: @escaping @Sendable () -> Void) { self.handler = handler }

        @objc func fire(_ note: Notification) {
            if Thread.isMainThread {
                handler()
            } else {
                DispatchQueue.main.async { [handler] in handler() }
            }
        }
    }

    func observe(_ center: NotificationCenter, _ name: Notification.Name,
                 _ handler: @escaping @Sendable (Notification) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main, using: handler)
        tokens.append((center, token))
    }

    /// Registers a distributed-notification observer delivered even while the app is inactive.
    /// The handler always runs on the main thread.
    func observeDistributedImmediately(_ name: Notification.Name, _ handler: @escaping @Sendable () -> Void) {
        let target = DistributedTarget(handler)
        DistributedNotificationCenter.default().addObserver(
            target, selector: #selector(DistributedTarget.fire(_:)), name: name, object: nil,
            suspensionBehavior: .deliverImmediately)
        distributedTargets.append(target)
    }

    /// Registers for power-source changes on the main run loop (callback runs on main).
    func observePowerSources(_ fire: @escaping () -> Void) {
        let box = Unmanaged.passRetained(PowerCallbackBox(fire))
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            Unmanaged<PowerCallbackBox>.fromOpaque(context).takeUnretainedValue().fire()
        }
        guard let source = IOPSNotificationCreateRunLoopSource(callback, box.toOpaque())?.takeRetainedValue() else {
            box.release()
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        powerSource = source
        powerBox = box
    }

    func removeAll() {
        for t in tokens { t.center.removeObserver(t.token) }
        tokens.removeAll()
        for t in distributedTargets { DistributedNotificationCenter.default().removeObserver(t) }
        distributedTargets.removeAll()
        if let source = powerSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
            powerSource = nil
        }
        powerBox?.release()
        powerBox = nil
    }

    deinit { removeAll() }
}

/// Marks a system-wallpaper load stale from the main thread, read on the loading queue. Any thread.
private final class StillLoadTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}
