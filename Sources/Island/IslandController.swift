import AppKit
import Combine
import CoreGraphics
import OSLog
import TesseractCore

private let islandLog = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "island")

/// The notch island at runtime: one panel per placement, the state machine, Now Playing, hover and
/// full-screen handling. `AppState` hands it `settings.island` (`apply`) and forwards screen changes
/// and wake. Event-driven only: the timers it keeps are one-shots (hover delays, the paused grace,
/// the shown pop-up), and with the island off it holds no panels, observers, timers or helper.
@MainActor
public final class IslandController: ObservableObject {
    /// How long the mouse must be away before the open island closes.
    static let collapseDelay: TimeInterval = 0.3

    @Published public private(set) var model = IslandModel() {
        didSet { modelChanged() }
    }
    public let nowPlaying: NowPlayingService

    public private(set) var placements: [IslandPlacement] = []
    public var panelCount: Int { windows.count }

    /// Tests set this to false: panels are made but never ordered front.
    var ordersPanelsFront = true
    /// Test hook: the panels' identities, to check a rebuild kept them.
    var panelIdentities: [ObjectIdentifier] { windows.map { ObjectIdentifier($0.panel) } }
    /// Test hook: each panel's frame while shown, nil while ordered out.
    var panelFramesForTesting: [CGRect?] { windows.map(\.shownFrame) }

    private let screens: @MainActor () -> [IslandScreen]
    /// What the panels draw; internal so tests can read it.
    let viewState = IslandViewState()
    private let artworkCache = ArtworkCache()
    private let fullScreen: FullScreenDetector
    private var settings: IslandSettings?
    private var windows: [IslandWindowController] = []
    private var infoSubscription: AnyCancellable?
    private var sourceSubscription: AnyCancellable?
    private var hiddenSubscription: AnyCancellable?
    private var fullScreenIDs: Set<String> = []
    /// The last (hasTrack, isPlaying) given to the model, for the log.
    private var lastTrackState: (hasTrack: Bool, isPlaying: Bool)?

    private var hoverTimer: Timer?
    private var hoverTimerExpands = false
    private var graceTimer: Timer?
    private var graceTimerDeadline: Date?
    private var popupTimer: Timer?
    private var popupTimerAlert: IslandAlert?

    public init(helperLocation: HelperLocation? = HelperLocation.find(),
                screens: @escaping @MainActor () -> [IslandScreen] = IslandController.systemScreens) {
        self.screens = screens
        nowPlaying = NowPlayingService(helperLocation: helperLocation)
        fullScreen = FullScreenDetector(screens: screens)
        fullScreen.onChange = { [weak self] ids in self?.fullScreenChanged(ids) }
        viewState.onHover = { [weak self] inside in self?.hoverChanged(inside) }
        viewState.onClick = { [weak self] in self?.islandClicked() }
        viewState.onCollapse = { [weak self] in self?.collapseNow() }
        viewState.onCommand = { [weak self] command in
            guard let self else { return }
            islandLog.info("control \(String(describing: command), privacy: .public)")
            Task { await self.nowPlaying.perform(command) }
        }
        viewState.onSeek = { [weak self] seconds in
            guard let self else { return }
            islandLog.info("seek")
            Task { await self.nowPlaying.seek(toSeconds: seconds) }
        }
        viewState.onOpenPlayer = { [weak self] in self?.openPlayer() }
    }

    deinit {
        hoverTimer?.invalidate()
        graceTimer?.invalidate()
        popupTimer?.invalidate()
        let panels = windows.map(\.panel)
        if !panels.isEmpty {
            DispatchQueue.main.async { for panel in panels { panel.orderOut(nil); panel.close() } }
        }
    }

    /// The screens as the geometry sees them. `isMain` is the menu-bar screen (`NSScreen.screens.first`),
    /// not `NSScreen.main` (the screen with the key window).
    public static func systemScreens() -> [IslandScreen] {
        let all = NSScreen.screens
        let menuBarID = all.first.flatMap(displayID(of:))
        return all.compactMap { screen in
            guard let id = displayID(of: screen) else { return nil }
            return IslandScreen(id: String(id), frame: screen.frame, visibleFrame: screen.visibleFrame,
                                leftArea: screen.auxiliaryTopLeftArea, rightArea: screen.auxiliaryTopRightArea,
                                safeTop: screen.safeAreaInsets.top, isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                                isMain: id == menuBarID)
        }
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    // MARK: - Settings

    /// Starts or stops everything to match `s`. Applying the same settings again changes nothing.
    public func apply(_ s: IslandSettings) {
        let old = settings
        settings = s
        guard s.enabled else { tearDown(); return }

        if s.nowPlaying {
            if infoSubscription == nil {
                infoSubscription = nowPlaying.$info
                    .removeDuplicates()
                    .sink { [weak self] info in self?.nowPlayingChanged(info) }
            }
            if hiddenSubscription == nil {
                hiddenSubscription = nowPlaying.$hiddenCommands
                    .combineLatest(nowPlaying.$seekHidden)
                    .sink { [weak self] commands, seek in self?.showHidden(commands, seekHidden: seek) }
            }
            if sourceSubscription == nil {
                sourceSubscription = nowPlaying.$source
                    .removeDuplicates()
                    .sink { source in islandLog.info("now playing source: \(String(describing: source), privacy: .public)") }
            }
            nowPlaying.start()   // no-op while already running
        } else {
            infoSubscription = nil
            sourceSubscription = nil
            hiddenSubscription = nil
            if nowPlaying.source != .off { islandLog.info("now playing source: off") }
            nowPlaying.stop()
            showTrack(nil)
            showHidden([], seekHidden: false)
            setTrackState(hasTrack: false, isPlaying: false)
        }
        updateExpandable()
        fullScreen.start()   // no-op while already observing
        if old?.enabled != true || old?.screen != s.screen {
            rebuild()
        }
    }

    /// Screens were added, removed or rearranged (`didChangeScreenParametersNotification`).
    public func screensChanged() {
        guard settings?.enabled == true else { return }
        rebuild()
        fullScreen.refresh()
    }

    /// Back from sleep: screens may have changed, and a paused grace may have run out meanwhile.
    public func systemDidWake() {
        guard settings?.enabled == true else { return }
        model.pausedGraceEnded(now: Date())
        rebuild()
        fullScreen.refresh()
    }

    private func tearDown() {
        cancelHoverTimer()
        infoSubscription = nil
        sourceSubscription = nil
        hiddenSubscription = nil
        nowPlaying.stop()
        showTrack(nil)
        showHidden([], seekHidden: false)
        fullScreen.stop()
        fullScreenIDs = []
        lastTrackState = nil
        for window in windows { window.close() }
        if !windows.isEmpty { islandLog.info("island off: panels closed, now playing stopped") }
        windows = []
        placements = []
        model = IslandModel()   // modelChanged() cancels the grace and pop-up timers
    }

    /// One panel per placement: panels whose placement still exists are kept, the rest are closed.
    private func rebuild() {
        guard let s = settings, s.enabled else { return }
        let next = IslandGeometry.placements(screens(), choice: s.screen)
        guard next != placements || windows.count != next.count else { return }
        cancelHoverTimer()   // a pending hover belonged to the old panels
        var kept: [IslandWindowController] = []
        for window in windows {
            if next.contains(window.placement), !kept.contains(where: { $0.placement == window.placement }) {
                kept.append(window)
            } else {
                window.close()
            }
        }
        windows = next.map { placement in
            if let window = kept.first(where: { $0.placement == placement }) { return window }
            islandLog.info("panel created for \(Self.describe(placement), privacy: .public)")
            return IslandWindowController(placement: placement, actions: viewState, orderFront: ordersPanelsFront)
        }
        placements = next
        islandLog.info("placements: \(next.count, privacy: .public)")
        updateWindows(animated: false)
    }

    /// Each panel shows the model's presentation as drawn on its screen.
    private func updateWindows(animated: Bool) {
        for window in windows {
            let shape = IslandShapeState.drawn(model.presentation, isPill: window.layout.isPill,
                                               fullScreen: fullScreenIDs.contains(window.layout.screenID))
            window.show(shape, animated: animated)
        }
    }

    private func fullScreenChanged(_ ids: Set<String>) {
        guard ids != fullScreenIDs else { return }
        fullScreenIDs = ids
        islandLog.info("full-screen screens: [\(ids.sorted().joined(separator: ","), privacy: .public)]")
        cancelHoverTimer()
        updateWindows(animated: true)
    }

    private static func describe(_ placement: IslandPlacement) -> String {
        switch placement {
        case let .notch(id, rect):
            return "notch screen=\(id) rect=\(describe(rect))"
        case let .pill(id, top):
            return "pill screen=\(id) top=\(top.x),\(top.y)"
        }
    }

    private static func describe(_ r: CGRect) -> String {
        "\(r.minX),\(r.minY) \(r.width)x\(r.height)"
    }

    // MARK: - Model

    /// `$info` publishes before the property changes, so this works from the value it's given.
    private func nowPlayingChanged(_ info: NowPlayingInfo?) {
        showTrack(info)
        setTrackState(hasTrack: info != nil, isPlaying: info?.isPlaying ?? false)
    }

    /// Hands the track to the views: the art goes through the cache (decoded once per track, scaled
    /// down) and the raw bytes stay out of the view state. Unchanged values aren't republished, and
    /// compact gets only what it draws, so a position-only update reaches the open island alone.
    private func showTrack(_ info: NowPlayingInfo?) {
        let key = info.map { "\($0.bundleID ?? "")\u{1F}\($0.title)\u{1F}\($0.album ?? "")" } ?? ""
        let art = artworkCache.image(for: info?.artworkData, trackKey: key)
        let player = viewState.player
        if player.artwork !== art { player.artwork = art }
        var shown = info
        shown?.artworkData = nil
        shown?.artworkMIME = nil
        if player.track != shown { player.track = shown }
        let compact = info.map { CompactTrack(title: $0.title, isPlaying: $0.isPlaying, artwork: art) }
        if viewState.compactTrack != compact { viewState.compactTrack = compact }
    }

    private func showHidden(_ commands: Set<NowPlayingCommand>, seekHidden: Bool) {
        let player = viewState.player
        if player.hiddenCommands != commands { player.hiddenCommands = commands }
        if player.seekHidden != seekHidden { player.seekHidden = seekHidden }
    }

    /// The artwork was clicked: bring the player to the front, the way a Dock click does. Nothing
    /// happens without a bundle ID or when the player isn't running.
    func openPlayer() {
        guard let id = viewState.player.track?.bundleID,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { return }
        islandLog.info("open player \(id, privacy: .public)")
        if let url = app.bundleURL {
            // Tesseract is never the active app here, so on macOS 14+ a plain activate() can be
            // refused (cooperative activation); opening the running app always brings it forward.
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                guard error != nil else { return }
                islandLog.info("open player failed: \(id, privacy: .public)")
            }
        } else {
            app.activate(options: [])
        }
    }

    private func setTrackState(hasTrack: Bool, isPlaying: Bool) {
        if lastTrackState?.hasTrack != hasTrack || lastTrackState?.isPlaying != isPlaying {
            islandLog.info("now playing hasTrack=\(hasTrack, privacy: .public) isPlaying=\(isPlaying, privacy: .public)")
        }
        lastTrackState = (hasTrack, isPlaying)
        model.setNowPlaying(hasTrack: hasTrack, isPlaying: isPlaying, now: Date())
        updateExpandable()
    }

    /// The island can open while a track is present or the timer feature is on.
    private var canExpand: Bool { lastTrackState?.hasTrack == true || settings?.timer == true }

    private func updateExpandable() {
        guard settings != nil else { return }
        model.setExpandable(canExpand)
    }

    /// Runs after every model change: shows the new state and keeps the one-shot timers in step.
    private func modelChanged() {
        if viewState.presentation != model.presentation {
            let old = Self.describe(viewState.presentation), new = Self.describe(model.presentation)
            islandLog.info("presentation \(old, privacy: .public) -> \(new, privacy: .public)")
            viewState.presentation = model.presentation
            // A pending hover-open was armed over the old shape; it may be gone or moved from under
            // the cursor (compact -> hidden, or a pill ordered out), so drop it.
            if hoverTimer != nil, hoverTimerExpands { cancelHoverTimer() }
            updateWindows(animated: true)
        }
        syncGraceTimer()
        syncPopupTimer()
        if hoverTimer != nil, !hoverTimerExpands, model.presentation != .expanded { cancelHoverTimer() }
    }

    private func syncGraceTimer() {
        let deadline = model.pausedGraceDeadline
        guard deadline != graceTimerDeadline else { return }
        graceTimer?.invalidate(); graceTimer = nil
        graceTimerDeadline = deadline
        guard let deadline else { return }
        graceTimer = oneShot(at: deadline) { [weak self] in
            guard let self else { return }
            self.graceTimer = nil
            self.graceTimerDeadline = nil
            self.model.pausedGraceEnded(now: Date())
        }
    }

    private func syncPopupTimer() {
        guard case let .popup(alert) = model.presentation else {
            popupTimer?.invalidate(); popupTimer = nil; popupTimerAlert = nil
            return
        }
        if popupTimer != nil, popupTimerAlert == alert { return }
        popupTimer?.invalidate()
        popupTimerAlert = alert
        popupTimer = oneShot(at: Date().addingTimeInterval(alert.duration)) { [weak self] in
            self?.finishPopup()
        }
    }

    /// The shown pop-up's time is up, or it was clicked. The timer is cleared first, so an identical
    /// alert shown next gets its own full duration.
    private func finishPopup() {
        popupTimer?.invalidate(); popupTimer = nil; popupTimerAlert = nil
        model.popupFinished()
    }

    private func oneShot(at date: Date, _ action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(fire: date, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    // MARK: - Hover and clicks

    /// The mouse entered or left the drawn shape. Opening waits `hoverDelay`; closing waits 0.3 s.
    func hoverChanged(_ inside: Bool) {
        guard let s = settings, s.enabled else { return }
        islandLog.info("hover \(inside ? "in" : "out", privacy: .public)")
        cancelHoverTimer()
        if inside {
            // Nothing playing and the timer off: hovering does nothing (and arms no timer).
            guard s.openOnHover, model.presentation != .expanded, canExpand else { return }
            hoverTimerExpands = true
            hoverTimer = oneShot(at: Date().addingTimeInterval(s.hoverDelay)) { [weak self] in
                self?.hoverTimer = nil
                self?.model.setExpanded(true)
            }
        } else {
            guard model.presentation == .expanded else { return }
            hoverTimerExpands = false
            hoverTimer = oneShot(at: Date().addingTimeInterval(Self.collapseDelay)) { [weak self] in
                self?.hoverTimer = nil
                self?.model.setExpanded(false)
            }
        }
    }

    /// A click on the island dismisses a pop-up, or opens the island at once (with or without "open on
    /// hover"). With "open on hover" off, a click on the open island closes it; with it on, leaving does.
    func islandClicked() {
        guard let s = settings, s.enabled else { return }
        let shown = Self.describe(model.presentation)
        islandLog.info("click (\(shown, privacy: .public))")
        if case .popup = model.presentation {
            finishPopup()
            return
        }
        cancelHoverTimer()
        if model.presentation != .expanded {
            model.setExpanded(true)
        } else if !s.openOnHover {
            model.setExpanded(false)
        }
    }

    /// For the log: no titles, no device names.
    static func describe(_ p: IslandPresentation) -> String {
        switch p {
        case .hidden: return "hidden"
        case .compact(.nowPlaying): return "compact.nowPlaying"
        case .compact(.timer): return "compact.timer"
        case .expanded: return "expanded"
        case let .popup(alert): return "popup.\(alert.kind)"
        }
    }

    private func collapseNow() {
        cancelHoverTimer()
        model.setExpanded(false)
    }

    private func cancelHoverTimer() {
        hoverTimer?.invalidate()
        hoverTimer = nil
    }
}
