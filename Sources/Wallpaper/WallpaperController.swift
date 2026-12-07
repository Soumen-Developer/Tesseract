import AppKit
import AVFoundation
import IOKit.ps
import TesseractCore

/// Owns the desktop-level wallpaper windows and the looping players behind them, and
/// pauses playback according to the user's pause rules (covered, asleep/locked,
/// Low Power Mode, on battery).
///
/// - One `AVQueuePlayer` + `AVPlayerLooper` per distinct video, shared by every screen showing it.
/// - `apply(_:)` is idempotent: windows/players are rebuilt only when what is shown changes;
///   everything else just re-evaluates playback.
/// - Call `stop()` to release every window, player and observer.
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

    private var observers: ObserverBag?
    private var screensAsleep = false
    private var sessionInactive = false
    private var screenLocked = false
    private var onBattery = false

    private var rotateTimer: Timer?
    private var rotateMinutes = 0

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
        }
        var fit: FitMode
        var screens: [Screen]

        func sameContent(as other: Plan) -> Bool { screens == other.screens }
    }

    private struct PlacedWindow {
        let window: WallpaperWindow
        let videoID: UUID
    }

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
            screens.append(Plan.Screen(key: key, frame: screen.frame, videoID: id, url: url))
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
        tearDownWindows()

        var needed: [UUID: URL] = [:]
        for s in plan.screens { needed[s.videoID] = s.url }
        // Release players no longer shown (or whose file moved); keep the rest decoding-ready.
        for (id, p) in players where needed[id] != p.url {
            p.invalidate()
            players[id] = nil
        }
        for (id, url) in needed where players[id] == nil {
            players[id] = SharedPlayer(url: url)
        }

        var byKey: [String: NSScreen] = [:]
        for screen in NSScreen.screens { byKey[Self.screenKey(screen)] = screen }
        placed = plan.screens.compactMap { s in
            guard let screen = byKey[s.key], let p = players[s.videoID] else { return nil }
            let w = WallpaperWindow(screen: screen, player: p.player, fit: plan.fit)
            w.orderFront(nil)
            return PlacedWindow(window: w, videoID: s.videoID)
        }
        // A freshly ordered window's first occlusion notification can arrive late (or not at all if
        // nothing changes), which would leave playback paused. Read the occlusion state once more
        // shortly after ordering front.
        if !placed.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated { self?.evaluatePlayback() }
            }
        }
    }

    private func tearDownWindows() {
        for p in placed { p.window.tearDown() }
        placed.removeAll()
    }

    // MARK: - Playback

    private func evaluatePlayback() {
        guard let s = settings else { setPlaying(false); return }
        let asleep = screensAsleep || sessionInactive || screenLocked
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let rate = Float(s.speed)
        var anyPlaying = false
        for (id, p) in players {
            // Visibility is per player: a video whose every screen is covered stops decoding
            // even while another screen's video keeps playing.
            let visible = placed.contains { $0.videoID == id && $0.window.occlusionState.contains(.visible) }
            let conditions = PlaybackConditions(userPaused: s.userPaused, asleepOrLocked: asleep,
                                                anyWindowVisible: visible, lowPowerMode: lowPower,
                                                onBattery: onBattery)
            let play = PlaybackPolicy.shouldPlay(conditions, rules: s.pause, wallpaperEnabled: s.wallpaperEnabled)
            if play {
                if p.player.rate != rate { p.player.rate = rate }
                anyPlaying = true
            } else if p.player.rate != 0 {
                p.player.pause()
            }
        }
        setPlaying(anyPlaying)
    }

    private func setPlaying(_ playing: Bool) {
        guard playing != isPlaying else { return }
        isPlaying = playing
        onStateChange?(playing)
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
                // Rotating while paused/asleep/covered would only spin up an unseen decoder.
                guard self.isPlaying else { return }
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
            MainActor.assumeIsolated { self?.refresh() }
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
