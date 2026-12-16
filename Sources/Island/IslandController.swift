import AppKit
import Combine
import CoreGraphics
import OSLog
import TesseractCore

private let controllerLog = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "island")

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

    private let screens: @MainActor () -> [IslandScreen]
    private let viewState = IslandViewState()
    private let fullScreen: FullScreenDetector
    private var settings: IslandSettings?
    private var windows: [IslandWindowController] = []
    private var infoSubscription: AnyCancellable?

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
        fullScreen.onChange = { [weak self] ids in self?.viewState.fullScreenIDs = ids }
        viewState.onHover = { [weak self] inside in self?.hoverChanged(inside) }
        viewState.onClick = { [weak self] in self?.islandClicked() }
        viewState.onCollapse = { [weak self] in self?.collapseNow() }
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
            nowPlaying.start()   // no-op while already running
        } else {
            infoSubscription = nil
            nowPlaying.stop()
            model.setNowPlaying(hasTrack: false, isPlaying: false, now: Date())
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
        nowPlaying.stop()
        fullScreen.stop()
        viewState.fullScreenIDs = []
        for window in windows { window.close() }
        windows = []
        placements = []
        model = IslandModel()   // modelChanged() cancels the grace and pop-up timers
    }

    /// One panel per placement: panels whose placement still exists are kept, the rest are closed.
    private func rebuild() {
        guard let s = settings, s.enabled else { return }
        let next = IslandGeometry.placements(screens(), choice: s.screen)
        guard next != placements || windows.count != next.count else { return }
        var kept: [IslandWindowController] = []
        for window in windows {
            if next.contains(window.placement), !kept.contains(where: { $0.placement == window.placement }) {
                kept.append(window)
            } else {
                window.close()
            }
        }
        windows = next.map { placement in
            kept.first(where: { $0.placement == placement })
                ?? IslandWindowController(placement: placement, state: viewState, orderFront: ordersPanelsFront)
        }
        placements = next
        controllerLog.log("island placements: \(next.count, privacy: .public)")
    }

    // MARK: - Model

    private func nowPlayingChanged(_ info: NowPlayingInfo?) {
        model.setNowPlaying(hasTrack: info != nil, isPlaying: info?.isPlaying ?? false, now: Date())
        updateExpandable()
    }

    /// The island can open while a track is present or the timer feature is on.
    private var canExpand: Bool { nowPlaying.info != nil || settings?.timer == true }

    private func updateExpandable() {
        guard settings != nil else { return }
        model.setExpandable(canExpand)
    }

    /// Runs after every model change: shows the new state and keeps the one-shot timers in step.
    private func modelChanged() {
        if viewState.presentation != model.presentation { viewState.presentation = model.presentation }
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

    /// A click on the island: dismisses a pop-up; with "open on hover" off, opens or closes it.
    func islandClicked() {
        guard let s = settings, s.enabled else { return }
        if case .popup = model.presentation {
            finishPopup()
            return
        }
        guard !s.openOnHover else { return }
        cancelHoverTimer()
        model.setExpanded(model.presentation != .expanded)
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
