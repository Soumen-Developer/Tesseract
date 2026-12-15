import AppKit
import CoreGraphics
import LidRender
import TesseractCore

/// One wallpaper-only lid session on the built-in screen's window: a `LidSurface` in a
/// `LidSurfaceView` on top of the window's video (or alone, in a transparent host window, for a
/// still of the system wallpaper), drawing `source` at the source's own resolution as shown, at
/// most the panel's backing resolution (`resolutionScale(source:viewSize:backingScale:)`).
///
/// - `begin` starts the source (the video output is attached), shows the surface's view and
///   starts (or continues) the surface. A `begin` during the clear cancels it.
/// - `end` lets the surface clear (its progress ramps to 0, never above the controller's, which
///   is usually 0 already), then removes the view, stops the source (the video output is
///   detached) and, if the session owns its host window, closes it; `onRemoved` reports it.
/// - `tearDownNow` does the same at once (the window is going away, or another target takes
///   over); the surface still stops its clock after its own short clear.
///
/// The player layer underneath is never hidden: the surface is transparent at rest and fades in
/// over the first 5 % of progress (premultiplied alpha `smoothstep(0, 0.05, p)`), then covers
/// it, so the video shows through exactly while the effect is too faint to see. Main thread.
@MainActor
final class WallpaperLidSession {
    let window: WallpaperWindow
    let screenKey: String
    let surface: LidSurface
    let view: LidSurfaceView
    let source: WallpaperLidSource
    /// The session made `window` (a transparent host for a still) and closes it at the end.
    let ownsWindow: Bool
    /// Called once, when the session has been taken down (after its clear, or at once).
    var onRemoved: ((WallpaperLidSession) -> Void)?
    /// The effect of the last `begin` (for the logs).
    private(set) var effect: LidEffect?
    private(set) var isClearing = false
    private(set) var isRemoved = false

    private let displayID: CGDirectDisplayID
    private var sourceStarted = false

    init(window: WallpaperWindow, screenKey: String, displayID: CGDirectDisplayID, surface: LidSurface,
         source: WallpaperLidSource, ownsWindow: Bool) {
        self.window = window
        self.screenKey = screenKey
        self.displayID = displayID
        self.surface = surface
        self.source = source
        self.ownsWindow = ownsWindow
        let bounds = window.contentView?.bounds ?? NSRect(origin: .zero, size: window.frame.size)
        view = LidSurfaceView(surface: surface, frame: bounds,
                              resolutionScale: Self.resolutionScale(source: source, viewSize: bounds.size,
                                                                    backingScale: window.backingScaleFactor))
    }

    /// The drawable's scale: the source's own resolution as shown on this screen, at most the
    /// panel's (`LidSurfaceView.resolutionScale`). A 1440p video cropped to the 2940 × 1912 panel
    /// shows 1440 rows, so drawing 1912 would shade about 76 % more pixels for no extra detail.
    /// Pictures and stills are baked or decoded at the screen's size, so they stay at 1.
    static func resolutionScale(source: WallpaperLidSource, viewSize: CGSize, backingScale: CGFloat) -> CGFloat {
        guard let shown = source.shownPixelSize else { return 1 }
        return LidSurfaceView.resolutionScale(shownWidth: Double(shown.width), shownHeight: Double(shown.height),
                                              gravity: source.shownGravity,
                                              viewWidth: Double(viewSize.width * backingScale),
                                              viewHeight: Double(viewSize.height * backingScale))
    }

    func begin(motion: @escaping @Sendable () -> LidMotionSnapshot) {
        guard !isRemoved else { return }
        isClearing = false
        if !sourceStarted {
            sourceStarted = true
            source.start()
        }
        window.showLidSurface(view)
        effect = motion().effect
        surface.begin(source: source, display: displayID, motion: motion)
    }

    func end() {
        guard !isRemoved, !isClearing else { return }
        guard surface.isRunning else {
            remove()
            return
        }
        isClearing = true
        surface.end { [weak self] finished in
            MainActor.assumeIsolated {
                guard finished, let self, self.isClearing else { return }
                self.remove()
            }
        }
    }

    func tearDownNow() {
        guard !isRemoved else { return }
        if surface.isRunning {
            // Keep the surface until its clock has stopped (its end always completes).
            let surface = self.surface
            surface.end { _ in withExtendedLifetime(surface) {} }
        }
        remove()
    }

    private func remove() {
        guard !isRemoved else { return }
        isRemoved = true
        isClearing = false
        window.removeLidSurface(view)
        if sourceStarted { source.stop() }
        if ownsWindow { window.tearDown() }
        onRemoved?(self)
        onRemoved = nil
    }
}
