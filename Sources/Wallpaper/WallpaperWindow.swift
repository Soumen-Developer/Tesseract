import AppKit
import AVFoundation
import LidRender
import TesseractCore

/// One borderless window at desktop level (behind the icons) covering a single screen, showing a
/// shared player through an `AVPlayerLayer`, or nothing (a transparent host for a lid session
/// drawn from the system wallpaper).
///
/// View tree: the content view → `videoView` (whose layer holds the player layer) → during a lid
/// session, the lid surface's view on top. The player layer is never hidden or transformed: the
/// lid surface is transparent at rest and fades in over it (premultiplied alpha
/// `smoothstep(0, 0.05, p)`), and is opaque from p ≈ 0.05, so outside a session the window costs
/// what a plain player window costs.
public final class WallpaperWindow: NSWindow {
    private let playerLayer: AVPlayerLayer?
    private let videoView: NSView
    /// The lid surface's view while a lid session shows on this window.
    public private(set) var lidSurfaceView: NSView?

    /// A window playing `player`.
    public init(screen: NSScreen, player: AVPlayer, fit: FitMode) {
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = Self.gravity(for: fit)
        playerLayer = layer
        videoView = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        configure(screen: screen, opaque: true)
    }

    /// A transparent window with no content of its own, to host a lid session on a screen
    /// without a video window (the real system wallpaper shows through at rest).
    public init(lidHostOn screen: NSScreen) {
        playerLayer = nil
        videoView = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        configure(screen: screen, opaque: false)
    }

    private func configure(screen: NSScreen, opaque: Bool) {
        setFrame(screen.frame, display: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        // No `.fullScreenNone`: with it, a screen-sized window's Metal layer never gets its
        // frames presented by `CAMetalDisplayLink` (measured: 3 drawn, 0 presented, the clock
        // stalls), so the lid surface could never draw. The window can't become key or go full
        // screen anyway (borderless).
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        backgroundColor = opaque ? .black : .clear
        hasShadow = false
        isOpaque = opaque
        animationBehavior = .none

        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = opaque ? NSColor.black.cgColor : NSColor.clear.cgColor
        videoView.frame = view.bounds
        videoView.autoresizingMask = [.width, .height]
        videoView.wantsLayer = true
        if let playerLayer, let host = videoView.layer {
            playerLayer.backgroundColor = NSColor.black.cgColor
            playerLayer.frame = host.bounds
            playerLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            host.addSublayer(playerLayer)
        }
        view.addSubview(videoView)
        contentView = view
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    /// The window plays a video (false for a still's host window).
    public var hasPlayer: Bool { playerLayer != nil }

    /// The window has a player layer and it is shown (always, while the window is up).
    public var isPlayerLayerVisible: Bool {
        guard let playerLayer else { return false }
        return !playerLayer.isHidden && playerLayer.superlayer != nil
    }

    /// The player layer's gravity, for a lid source drawn over it (aspect fill without a player).
    public var lidGravity: LidSourceGravity {
        playerLayer?.videoGravity == .resizeAspect ? .aspectFit : .aspectFill
    }

    /// Changes fill/fit without rebuilding the window (no effect without a player).
    public func setFit(_ fit: FitMode) {
        guard let playerLayer else { return }
        let gravity = Self.gravity(for: fit)
        if playerLayer.videoGravity != gravity { playerLayer.videoGravity = gravity }
    }

    /// Puts a lid surface's view on top of the video, filling the window.
    func showLidSurface(_ view: NSView) {
        guard let content = contentView, lidSurfaceView !== view else { return }
        lidSurfaceView?.removeFromSuperview()
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view, positioned: .above, relativeTo: videoView)
        lidSurfaceView = view
    }

    /// Removes `view` if it is the lid surface shown.
    func removeLidSurface(_ view: NSView) {
        guard lidSurfaceView === view else { return }
        view.removeFromSuperview()
        lidSurfaceView = nil
    }

    /// Detaches the player and removes the window from screen.
    public func tearDown() {
        playerLayer?.player = nil
        lidSurfaceView?.removeFromSuperview()
        lidSurfaceView = nil
        orderOut(nil)
        close()
    }

    private static func gravity(for fit: FitMode) -> AVLayerVideoGravity {
        switch fit {
        case .fill: return .resizeAspectFill
        case .fit: return .resizeAspect
        }
    }
}
