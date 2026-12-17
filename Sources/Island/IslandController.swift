import AppKit
import Combine
import CoreGraphics
import OSLog
import TesseractCore

private let islandLog = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "island")

/// The notch island at runtime: one panel per placement, the state machine, Now Playing, hover and
/// full-screen handling. `AppState` hands it `settings.island` (`apply`) and forwards screen changes
/// and wake. Event-driven only: the timers it keeps are one-shots (hover delays, the paused grace,
/// the shown pop-up, the Wi-Fi settle deadline, the countdown's end and, while compact shows the
/// countdown, its next minute), and with the island off it holds no panels, observers, timers,
/// monitors or helper. Each alert monitor exists only while its switch is on.
@MainActor
public final class IslandController: ObservableObject {
    /// How long the mouse must be away before the open island closes.
    static let collapseDelay: TimeInterval = 0.3

    @Published public private(set) var model = IslandModel() {
        didSet { modelChanged() }
    }
    public let nowPlaying: NowPlayingService
    /// Whether Tesseract may use Bluetooth, read when Bluetooth alerts are switched on, on wake and
    /// when the Island page appears (never otherwise: reading it means loading CoreBluetooth).
    /// `.unknown` while they're off.
    @Published public private(set) var bluetoothAccess: BluetoothMonitor.Access = .unknown
    /// The preset countdown; no end date while none runs. One at a time: starting another replaces it.
    @Published public private(set) var timer = IslandTimer()
    /// Whether this Mac has an internal battery (the battery switch is hidden without one).
    public static var hasBattery: Bool { PowerSourceMonitor.hasBattery }

    public private(set) var placements: [IslandPlacement] = []
    public var panelCount: Int { windows.count }

    /// Tests set this to false: panels are made but never ordered front.
    var ordersPanelsFront = true
    /// Tests set this to false: a finished timer doesn't beep.
    var playsSound = true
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
    /// The pointer is over the drawn shape (the last hover event said so).
    private var hoverInside = false
    /// The seek knob is being dragged: leaving the island doesn't close it until the drag ends.
    private var seekDragging = false
    private var graceTimer: Timer?
    private var graceTimerDeadline: Date?
    private var popupTimer: Timer?
    private var popupTimerAlert: IslandAlert?

    private let clock: () -> Date
    /// One one-shot at the countdown's end date while a timer runs.
    private var endTimer: Timer?
    private var endTimerDeadline: Date?
    /// One one-shot at the countdown's next minute boundary, only while compact shows it.
    private var minuteTimer: Timer?
    private var minuteTimerDeadline: Date?

    private let monitors: IslandMonitors
    private var powerMonitor: IslandAlertMonitor?
    private var wifiMonitor: IslandAlertMonitor?
    private var bluetoothMonitor: IslandBluetoothMonitoring?
    private var batteryDetector = BatteryAlertDetector()
    private var wifiFilter = WiFiAlertFilter()
    private var bluetoothGate = BluetoothAlertGate()
    private var wifiSettleTimer: Timer?
    private var wifiSettleTimerDeadline: Date?
    /// A Wi-Fi settle timer that fires this much after its deadline was held up by sleep.
    static let lateSettleTolerance: TimeInterval = 2

    public init(helperLocation: HelperLocation? = HelperLocation.find(),
                screens: @escaping @MainActor () -> [IslandScreen] = IslandController.systemScreens,
                monitors: IslandMonitors = .system,
                clock: @escaping () -> Date = Date.init) {
        self.screens = screens
        self.monitors = monitors
        self.clock = clock
        viewState.timerState.clock = clock
        nowPlaying = NowPlayingService(helperLocation: helperLocation)
        fullScreen = FullScreenDetector(screens: screens)
        fullScreen.onChange = { [weak self] ids in self?.fullScreenChanged(ids) }
        viewState.onHover = { [weak self] inside in self?.hoverChanged(inside) }
        viewState.onClick = { [weak self] in self?.islandClicked() }
        viewState.onSeekDrag = { [weak self] active in self?.seekDragChanged(active) }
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
        viewState.onStartTimer = { [weak self] duration in self?.startTimer(duration) }
        viewState.onCancelTimer = { [weak self] in self?.cancelTimer() }
    }

    deinit {
        hoverTimer?.invalidate()
        graceTimer?.invalidate()
        popupTimer?.invalidate()
        wifiSettleTimer?.invalidate()
        endTimer?.invalidate()
        minuteTimer?.invalidate()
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
        if !s.timer {
            cancelTimer()
            if old?.enabled == true, old?.timer == true { model.dropAlerts(of: .timer) }
        }
        if viewState.timerState.presetsShown != s.timer { viewState.timerState.presetsShown = s.timer }
        updateExpandable()
        syncMonitors(s)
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
    /// Devices and Wi-Fi reconnecting now are quiet (the Bluetooth gate restarts its quiet period; Wi-Fi
    /// changes in the next 5 s only update its baseline).
    public func systemDidWake() {
        guard settings?.enabled == true else { return }
        let now = Date()
        if wifiMonitor != nil {
            wifiFilter.suppress(until: now.addingTimeInterval(5))
            syncWiFiSettleTimer()
        }
        if let bluetoothMonitor {
            bluetoothGate.started(at: now)
            setBluetoothAccess(bluetoothMonitor.currentAccess)
        }
        model.pausedGraceEnded(now: now)
        timerWoke()
        rebuild()
        fullScreen.refresh()
    }

    /// Reads Bluetooth access again (the Island page calls this when it appears, since the answer
    /// to the first prompt arrives after switch-on). Only while the island and Bluetooth alerts are
    /// both on: otherwise nothing Bluetooth is read.
    public func refreshBluetoothAccess() {
        guard settings?.enabled == true, settings?.bluetoothAlerts == true, let bluetoothMonitor else { return }
        setBluetoothAccess(bluetoothMonitor.currentAccess)
    }

    /// The app is quitting: stop the music helper now (it gets SIGTERM before Tesseract exits). The
    /// helper's parent watch stays as the net for a crash.
    public func stopForQuit() {
        nowPlaying.stop()
    }

    private func tearDown() {
        cancelHoverTimer()
        hoverInside = false
        seekDragging = false
        clearTimer()
        if viewState.timerState.presetsShown { viewState.timerState.presetsShown = false }
        stopPowerMonitor()
        stopWiFiMonitor()
        stopBluetoothMonitor()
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
        hoverInside = false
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
    /// With a track and a running timer, the open island is a timer row taller.
    private func updateWindows(animated: Bool) {
        let timerRow = lastTrackState?.hasTrack == true && timer.endDate != nil
        for window in windows {
            let shape = IslandShapeState.drawn(model.presentation, isPill: window.layout.isPill,
                                               fullScreen: fullScreenIDs.contains(window.layout.screenID),
                                               timerRow: timerRow)
            window.show(shape, presentation: model.presentation, animated: animated)
        }
        syncMinuteTimer()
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
        let trackChanged = lastTrackState?.hasTrack != hasTrack
        lastTrackState = (hasTrack, isPlaying)
        model.setNowPlaying(hasTrack: hasTrack, isPlaying: isPlaying, now: Date())
        updateExpandable()
        // The open island's height depends on the track while a timer runs.
        if trackChanged, timer.endDate != nil, model.presentation == .expanded { updateWindows(animated: true) }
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
        syncMinuteTimer()
        if hoverTimer != nil, !hoverTimerExpands, model.presentation != .expanded { cancelHoverTimer() }
        if model.presentation != .expanded { seekDragging = false }   // the seek bar went with it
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

    // MARK: - Timer

    /// The timer can run: the island and its timer switch are both on.
    public var timerAvailable: Bool { settings?.enabled == true && settings?.timer == true }

    /// Starts a countdown of `duration` seconds, replacing a running one. Ignored while the timer
    /// isn't available. The open island stays open.
    public func startTimer(_ duration: TimeInterval) {
        guard timerAvailable else { return }
        islandLog.info("timer start \(Int(duration), privacy: .public)s")
        timer.start(duration: duration, now: clock())
        timerChanged()
    }

    /// Stops a running countdown without a pop-up.
    public func cancelTimer() {
        guard timer.endDate != nil else { return }
        islandLog.info("timer cancelled")
        timer.cancel()
        timerChanged()
    }

    /// The end timer fired (tests call this directly). Before the end date (a clock change) it is
    /// only scheduled again; at or after it, "Timer done" is queued once, with the system alert sound
    /// (which follows the user's alert volume and mute), and the timer is cancelled.
    func timerFired() {
        endTimer?.invalidate(); endTimer = nil; endTimerDeadline = nil
        guard timer.endDate != nil else { return }
        guard timer.isFinished(at: clock()) else { syncEndTimer(); return }
        islandLog.info("timer done")
        model.enqueue(.timerDone)
        if playsSound { NSSound.beep() }
        timer.cancel()
        timerChanged()
    }

    /// After wake: a countdown that ended during sleep pops up now; one still running gets fresh
    /// one-shots (run-loop timers don't count sleep) and its ring restarts from the end date.
    private func timerWoke() {
        guard timer.endDate != nil else { return }
        if timer.isFinished(at: clock()) {
            timerFired()
            return
        }
        endTimer?.invalidate(); endTimer = nil; endTimerDeadline = nil
        minuteTimer?.invalidate(); minuteTimer = nil; minuteTimerDeadline = nil
        syncEndTimer()
        let state = viewState.timerState
        state.minutes = timer.minutesLabel(at: clock())
        state.ringEpoch &+= 1
        syncMinuteTimer()
    }

    /// The island is going off: the countdown and its one-shots go without touching the panels (they
    /// close next, and the model starts afresh).
    private func clearTimer() {
        endTimer?.invalidate(); endTimer = nil; endTimerDeadline = nil
        minuteTimer?.invalidate(); minuteTimer = nil; minuteTimerDeadline = nil
        guard timer.endDate != nil else { return }
        islandLog.info("timer cancelled: island off")
        timer.cancel()
        viewState.timerState.timer = timer
    }

    /// The timer started, was replaced, cancelled or finished: the model, the views and the one-shots
    /// follow it.
    private func timerChanged() {
        let state = viewState.timerState
        if state.timer != timer { state.timer = timer }
        let minutes = timer.minutesLabel(at: clock())
        if state.minutes != minutes { state.minutes = minutes }
        syncEndTimer()
        model.setTimerRunning(timer.endDate != nil)   // modelChanged() syncs the minute timer
        updateWindows(animated: true)   // the open island's timer row
    }

    private func syncEndTimer() {
        let deadline = timer.endDate
        guard deadline != endTimerDeadline || (deadline != nil && endTimer == nil) else { return }
        endTimer?.invalidate(); endTimer = nil
        endTimerDeadline = deadline
        guard let deadline else { return }
        endTimer = oneShot(at: deadline) { [weak self] in self?.timerFired() }
    }

    /// One one-shot at the next minute boundary while compact shows the countdown; none otherwise.
    /// Showing it also brings the minutes up to date (they don't change while it's not shown).
    private func syncMinuteTimer() {
        let shown = model.presentation == .compact(.timer) && windows.contains { $0.shape == .compact }
        if shown {
            let minutes = timer.minutesLabel(at: clock())
            if viewState.timerState.minutes != minutes { viewState.timerState.minutes = minutes }
        }
        let deadline = shown ? timer.nextMinuteBoundary(after: clock()) : nil
        guard deadline != minuteTimerDeadline || (deadline != nil && minuteTimer == nil) else { return }
        minuteTimer?.invalidate(); minuteTimer = nil
        minuteTimerDeadline = deadline
        guard let deadline else { return }
        minuteTimer = oneShot(at: deadline) { [weak self] in self?.minuteTimerFired() }
    }

    /// A minute boundary passed while compact showed the countdown: new minutes, and the next one-shot.
    func minuteTimerFired() {
        minuteTimer?.invalidate(); minuteTimer = nil; minuteTimerDeadline = nil
        let minutes = timer.minutesLabel(at: clock())
        if viewState.timerState.minutes != minutes { viewState.timerState.minutes = minutes }
        syncMinuteTimer()
    }

    /// Test hook: the end timer's fire date, nil while none is scheduled.
    var endTimerDeadlineForTesting: Date? { endTimerDeadline }
    /// Test hook: the minute timer's fire date, nil while none is scheduled.
    var minuteTimerDeadlineForTesting: Date? { minuteTimerDeadline }

    // MARK: - Alerts

    /// Each monitor runs only while its switch is on (the island being on is checked by the caller).
    /// Switching a kind off stops its monitor and drops its pop-ups, shown or waiting.
    private func syncMonitors(_ s: IslandSettings) {
        if s.batteryAlerts, powerMonitor == nil {
            batteryDetector = BatteryAlertDetector()
            let monitor = monitors.power { [weak self] reading in self?.batteryReading(reading) }
            powerMonitor = monitor
            monitor.start()
            islandLog.info("battery alerts on")
        } else if !s.batteryAlerts, powerMonitor != nil {
            stopPowerMonitor()
            model.dropAlerts(of: .battery)
        }

        if s.wifiAlerts, wifiMonitor == nil {
            wifiFilter = WiFiAlertFilter()
            let monitor = monitors.wifi { [weak self] connected in self?.wifiChanged(connected) }
            wifiMonitor = monitor
            monitor.start()
            islandLog.info("wifi alerts on")
        } else if !s.wifiAlerts, wifiMonitor != nil {
            stopWiFiMonitor()
            model.dropAlerts(of: .wifi)
        }

        // Nothing Bluetooth is made or read before this point: the monitor's start is the first
        // IOBluetooth call, which is what asks for access on macOS 14+.
        if s.bluetoothAlerts, bluetoothMonitor == nil {
            bluetoothGate = BluetoothAlertGate()
            bluetoothGate.started(at: Date())
            let monitor = monitors.bluetooth { [weak self] connected, name, major, minor in
                self?.bluetoothEvent(connected: connected, name: name, major: major, minor: minor)
            }
            bluetoothMonitor = monitor
            monitor.start()
            setBluetoothAccess(monitor.currentAccess)
            islandLog.info("bluetooth alerts on")
        } else if !s.bluetoothAlerts, bluetoothMonitor != nil {
            stopBluetoothMonitor()
            model.dropAlerts(of: .bluetooth)
        }
    }

    private func stopPowerMonitor() {
        guard let monitor = powerMonitor else { return }
        monitor.stop()
        powerMonitor = nil
        if viewState.batteryPercent != nil { viewState.batteryPercent = nil }
        islandLog.info("battery alerts off")
    }

    private func stopWiFiMonitor() {
        guard let monitor = wifiMonitor else { return }
        monitor.stop()
        wifiMonitor = nil
        wifiSettleTimer?.invalidate(); wifiSettleTimer = nil; wifiSettleTimerDeadline = nil
        islandLog.info("wifi alerts off")
    }

    private func stopBluetoothMonitor() {
        guard let monitor = bluetoothMonitor else { return }
        monitor.stop()
        bluetoothMonitor = nil
        setBluetoothAccess(.unknown)   // not known while off: it's read again when switched on
        islandLog.info("bluetooth alerts off")
    }

    private func setBluetoothAccess(_ access: BluetoothMonitor.Access) {
        guard access != bluetoothAccess else { return }
        bluetoothAccess = access
        islandLog.info("bluetooth access \(String(describing: access), privacy: .public)")
    }

    private func batteryReading(_ reading: BatteryReading) {
        guard powerMonitor != nil else { return }
        if viewState.batteryPercent != reading.percent { viewState.batteryPercent = reading.percent }
        guard let alert = batteryDetector.observe(reading) else { return }
        islandLog.info("battery alert \(String(describing: alert), privacy: .public)")
        model.enqueue(alert)
    }

    private func wifiChanged(_ connected: Bool) {
        guard wifiMonitor != nil else { return }
        islandLog.info("wifi \(connected ? "connected" : "disconnected", privacy: .public)")
        wifiFilter.observe(connected: connected, at: Date())
        syncWiFiSettleTimer()
    }

    /// One one-shot timer, at the filter's settle deadline.
    private func syncWiFiSettleTimer() {
        let deadline = wifiFilter.settleDeadline
        guard deadline != wifiSettleTimerDeadline else { return }
        wifiSettleTimer?.invalidate(); wifiSettleTimer = nil
        wifiSettleTimerDeadline = deadline
        guard let deadline else { return }
        wifiSettleTimer = oneShot(at: deadline) { [weak self] in
            self?.wifiSettleTimerFired(now: Date())
        }
    }

    /// The settle deadline passed. A timer held up well past it was asleep meanwhile (the run loop's
    /// timers don't run during sleep): the change still becomes the baseline, without a pop-up.
    func wifiSettleTimerFired(now: Date) {
        let deadline = wifiSettleTimerDeadline
        wifiSettleTimer?.invalidate(); wifiSettleTimer = nil; wifiSettleTimerDeadline = nil
        guard wifiMonitor != nil, let deadline else { return }
        let alert = wifiFilter.settle(now: max(now, deadline))
        syncWiFiSettleTimer()
        guard let alert else { return }
        if now.timeIntervalSince(deadline) > Self.lateSettleTolerance {
            islandLog.info("wifi change settled across sleep: no pop-up")
            return
        }
        model.enqueue(alert)
    }

    private func bluetoothEvent(connected: Bool, name: String, major: UInt32, minor: UInt32) {
        guard bluetoothMonitor != nil else { return }
        let kind = BluetoothAlertGate.kind(major: major, minor: minor)
        // The name stays out of the log.
        let what = "\(connected ? "connected" : "disconnected") kind=\(String(describing: kind))"
        guard bluetoothGate.allows(at: Date()) else {
            islandLog.info("bluetooth \(what, privacy: .public) (quiet period)")
            return
        }
        islandLog.info("bluetooth \(what, privacy: .public)")
        model.enqueue(connected ? .bluetoothConnected(name: name, kind: kind)
                                : .bluetoothDisconnected(name: name, kind: kind))
    }

    /// Test hook: the Wi-Fi settle timer's deadline, nil while none is scheduled.
    var wifiSettleDeadlineForTesting: Date? { wifiSettleTimerDeadline }

    /// Test hook: move the Bluetooth quiet period's start.
    func bluetoothGateStartedForTesting(at date: Date) { bluetoothGate.started(at: date) }

    // MARK: - Hover and clicks

    /// The mouse entered or left the drawn shape. Opening waits `hoverDelay`; closing waits 0.3 s.
    func hoverChanged(_ inside: Bool) {
        guard let s = settings, s.enabled else { return }
        islandLog.info("hover \(inside ? "in" : "out", privacy: .public)")
        hoverInside = inside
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
            // Dragging the seek knob past the island's edge mustn't close it under the drag; the
            // drag's end arms the close instead.
            guard model.presentation == .expanded, !seekDragging else { return }
            armCollapse()
        }
    }

    /// A seek drag started or ended. While it runs, leaving the island doesn't close it; if the
    /// pointer is outside when it ends, the island closes after the usual delay.
    func seekDragChanged(_ active: Bool) {
        guard settings?.enabled == true, active != seekDragging else { return }
        seekDragging = active
        if active {
            if hoverTimer != nil, !hoverTimerExpands { cancelHoverTimer() }
        } else if !hoverInside, model.presentation == .expanded {
            armCollapse()
        }
    }

    private func armCollapse() {
        cancelHoverTimer()
        hoverTimerExpands = false
        hoverTimer = oneShot(at: Date().addingTimeInterval(Self.collapseDelay)) { [weak self] in
            self?.hoverTimer = nil
            self?.model.setExpanded(false)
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

    private func cancelHoverTimer() {
        hoverTimer?.invalidate()
        hoverTimer = nil
    }
}
