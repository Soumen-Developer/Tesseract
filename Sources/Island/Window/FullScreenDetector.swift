import AppKit
import CoreGraphics
import TesseractCore

/// Which screens show a full-screen app. There's no notification for that, so on a space change, an
/// app activation and a screen change (`refresh()`, called by the controller) it makes one
/// `CGWindowListCopyWindowInfo` call and looks for a visible layer-0 window of a regular (Dock) app
/// other than Tesseract that covers either
/// - the whole screen, or
/// - on a notched screen, the whole screen below the notch (the frame minus the top `safeTop`): that's
///   where macOS puts a full-screen app there, as the notch hides anything level with it. Only while
///   that screen shows no menu bar (the Window Server's visible, menu-bar-high layer-24 window at
///   its top, in the same snapshot): an ordinary zoomed or tiled window under a showing menu bar is
///   within a point of those bounds, as the menu bar is only a point taller than the notch.
/// Window bounds need no Screen Recording permission. Observes only between `start()` and `stop()`;
/// no polling.
///
/// Limits, by design (the spec's fallback is to keep the island visible):
/// - A window zoomed to fill the space under a showing menu bar isn't matched (see above). With the
///   menu bar set to hide "Always", its window isn't listed at all, so there a window zoomed or tiled
///   to fill the screen below the notch is taken for a full-screen app and the compact island hides
///   over it (pop-ups and the open island still show).
/// - Background and accessory apps are ignored: some keep a clear overlay window covering every
///   screen at layer 0 (seen at gate G2: an automation agent), which would otherwise hide the island
///   everywhere.
/// - The Window Server's menu-bar window going missing is not a sign on its own: with "Automatically
///   hide and show the menu bar" set to Always it is missing on every screen, all the time. Its
///   presence only rules out the below-the-notch match.
@MainActor
final class FullScreenDetector {
    private(set) var fullScreenIDs: Set<String> = []
    var onChange: (Set<String>) -> Void = { _ in }

    private let screens: @MainActor () -> [IslandScreen]
    private let windowList: () -> [[String: Any]]
    private let isRegularApp: @MainActor (pid_t) -> Bool
    private var tokens: [NSObjectProtocol] = []

    init(screens: @escaping @MainActor () -> [IslandScreen],
         windowList: @escaping () -> [[String: Any]] = FullScreenDetector.onScreenWindows,
         isRegularApp: @escaping @MainActor (pid_t) -> Bool = FullScreenDetector.isRegularApp) {
        self.screens = screens
        self.windowList = windowList
        self.isRegularApp = isRegularApp
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens { center.removeObserver(token) }
    }

    var isRunning: Bool { !tokens.isEmpty }

    func start() {
        guard tokens.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
    }

    func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for token in tokens { center.removeObserver(token) }
        tokens = []
        fullScreenIDs = []
    }

    func refresh() {
        guard isRunning else { return }
        let next = Self.fullScreenIDs(windows: windowList(), screens: screens(), isRegularApp: isRegularApp)
        guard next != fullScreenIDs else { return }
        fullScreenIDs = next
        onChange(next)
    }

    nonisolated static func onScreenWindows() -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]) ?? []
    }

    /// A Dock app other than Tesseract. Background-only and accessory (menu-bar) apps never go full screen.
    static func isRegularApp(_ pid: pid_t) -> Bool {
        guard pid != ProcessInfo.processInfo.processIdentifier else { return false }
        return NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
    }

    /// `windows` are `CGWindowListCopyWindowInfo` entries (CG coordinates: origin at the primary
    /// screen's top-left, y down); `screens` are in AppKit coordinates.
    static func fullScreenIDs(windows: [[String: Any]], screens: [IslandScreen],
                              isRegularApp: (pid_t) -> Bool) -> Set<String> {
        guard let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first(where: \.isMain)
        else { return [] }
        let primaryHeight = primary.frame.maxY
        func cgFrame(_ s: IslandScreen) -> CGRect {
            CGRect(x: s.frame.minX, y: primaryHeight - s.frame.maxY, width: s.frame.width, height: s.frame.height)
        }
        let menuBars = windows.compactMap { w -> CGRect? in
            guard (w[kCGWindowLayer as String] as? Int) == Self.menuBarLayer,
                  (w[kCGWindowOwnerName as String] as? String) == "Window Server",
                  ((w[kCGWindowAlpha as String] as? Double) ?? 0) > 0,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  Self.menuBarHeights.contains(bounds.height) else { return nil }
            return bounds
        }
        // Per screen, the full-screen bounds in CG coordinates: the frame, and on a notched screen
        // showing no menu bar also the frame below the notch.
        let cgFrames: [(String, CGRect)] = screens.flatMap { s -> [(String, CGRect)] in
            let frame = cgFrame(s)
            let showsMenuBar = menuBars.contains { bar in
                abs(bar.minY - frame.minY) < 1 && bar.midX >= frame.minX && bar.midX < frame.maxX
            }
            guard s.safeTop > 0, !showsMenuBar else { return [(s.id, frame)] }
            let belowNotch = CGRect(x: frame.minX, y: frame.minY + s.safeTop,
                                    width: frame.width, height: frame.height - s.safeTop)
            return [(s.id, frame), (s.id, belowNotch)]
        }
        var result: Set<String> = []
        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  ((window[kCGWindowAlpha as String] as? Double) ?? 0) > 0,
                  let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary) else { continue }
            let matched = Set(cgFrames.filter { Self.same(bounds, $0.1) }.map(\.0))
            // Only now ask who owns it: one app lookup per screen-sized window, not per window.
            if !matched.isEmpty, isRegularApp(pid) { result.formUnion(matched) }
        }
        return result
    }

    /// `kCGMainMenuWindowLevel`: the Window Server's menu-bar window.
    nonisolated static let menuBarLayer = 24
    /// A menu bar's height (24 pt without a notch, about 33 with one); anything else at that layer
    /// isn't one.
    nonisolated static let menuBarHeights: ClosedRange<CGFloat> = 20...60

    private nonisolated static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1
            && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
    }
}
