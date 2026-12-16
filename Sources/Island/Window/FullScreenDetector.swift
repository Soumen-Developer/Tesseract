import AppKit
import CoreGraphics
import TesseractCore

/// Which screens show a full-screen app. There's no notification for that, so on a space change, an
/// app activation and a screen change (`refresh()`, called by the controller) it makes one
/// `CGWindowListCopyWindowInfo` call and looks for a layer-0 window covering a whole screen. Window
/// bounds need no Screen Recording permission. Observes only between `start()` and `stop()`; no polling.
@MainActor
final class FullScreenDetector {
    private(set) var fullScreenIDs: Set<String> = []
    var onChange: (Set<String>) -> Void = { _ in }

    private let screens: @MainActor () -> [IslandScreen]
    private let windowList: () -> [[String: Any]]
    private var tokens: [NSObjectProtocol] = []

    init(screens: @escaping @MainActor () -> [IslandScreen],
         windowList: @escaping () -> [[String: Any]] = FullScreenDetector.onScreenWindows) {
        self.screens = screens
        self.windowList = windowList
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
        let next = Self.fullScreenIDs(windows: windowList(), screens: screens())
        guard next != fullScreenIDs else { return }
        fullScreenIDs = next
        onChange(next)
    }

    nonisolated static func onScreenWindows() -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]) ?? []
    }

    /// `windows` are `CGWindowListCopyWindowInfo` entries (CG coordinates: origin at the primary
    /// screen's top-left, y down); `screens` are in AppKit coordinates.
    nonisolated static func fullScreenIDs(windows: [[String: Any]], screens: [IslandScreen]) -> Set<String> {
        guard let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first(where: \.isMain)
        else { return [] }
        let primaryHeight = primary.frame.maxY
        let cgFrames = screens.map { s in
            (s.id, CGRect(x: s.frame.minX, y: primaryHeight - s.frame.maxY,
                          width: s.frame.width, height: s.frame.height))
        }
        var result: Set<String> = []
        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary) else { continue }
            for (id, frame) in cgFrames where Self.same(bounds, frame) {
                result.insert(id)
            }
        }
        return result
    }

    private nonisolated static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1
            && abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
    }
}
