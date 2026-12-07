import AppKit
import AVFoundation
import TesseractCore

/// One borderless window at desktop level (behind the icons) covering a single screen,
/// showing a shared player through an `AVPlayerLayer`.
public final class WallpaperWindow: NSWindow {
    private let playerLayer: AVPlayerLayer

    public init(screen: NSScreen, player: AVPlayer, fit: FitMode) {
        playerLayer = AVPlayerLayer(player: player)
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        backgroundColor = .black
        hasShadow = false
        isOpaque = true
        animationBehavior = .none

        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = Self.gravity(for: fit)
        playerLayer.backgroundColor = NSColor.black.cgColor
        playerLayer.frame = view.bounds
        playerLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(playerLayer)
        contentView = view
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    /// Changes fill/fit without rebuilding the window.
    public func setFit(_ fit: FitMode) {
        let gravity = Self.gravity(for: fit)
        if playerLayer.videoGravity != gravity { playerLayer.videoGravity = gravity }
    }

    /// Detaches the player and removes the window from screen.
    public func tearDown() {
        playerLayer.player = nil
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
