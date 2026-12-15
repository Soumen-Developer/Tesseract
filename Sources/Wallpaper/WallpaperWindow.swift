import AppKit
import AVFoundation
import LidRender
import TesseractCore

/// One borderless window at desktop level (behind the icons) covering a single screen, showing a
/// shared player through an `AVPlayerLayer`, a static picture (a `CALayer` holding one image
/// baked at the screen's pixel size, optionally with a slow Core Animation zoom and pan), or
/// nothing (a transparent host for a lid session drawn from the system wallpaper).
///
/// View tree: the content view → `videoView` (whose layer holds the player layer) → during a lid
/// session, the lid surface's view on top. The player layer is never hidden or transformed: the
/// lid surface is transparent at rest and fades in over it (premultiplied alpha
/// `smoothstep(0, 0.05, p)`), and is opaque from p ≈ 0.05, so outside a session the window costs
/// what a plain player window costs.
public final class WallpaperWindow: NSWindow {
    private let playerLayer: AVPlayerLayer?
    private let videoView: NSView
    /// The picture's layer (a picture window only); its `transform` carries the gentle motion.
    private(set) var motionLayer: CALayer?
    private let pictureMotion: PictureMotion
    /// The image shown (a picture window only, once set): the picture with its options baked in.
    public private(set) var pictureImage: CGImage?
    private var motionPaused = false

    /// The key of the gentle-motion animation on `motionLayer`.
    static let motionKey = "tesseract.motion"
    /// The lid surface's view while a lid session shows on this window.
    public private(set) var lidSurfaceView: NSView?

    /// A window playing `player`.
    public init(screen: NSScreen, player: AVPlayer, fit: FitMode) {
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = Self.gravity(for: fit)
        playerLayer = layer
        pictureMotion = .off
        videoView = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        configure(screen: screen, opaque: true)
    }

    /// A window for a static picture, shown once `setPicture(_:)` hands it the baked image. With
    /// `pictureMotion` other than `.off`, the image layer gets one repeating, autoreversing
    /// zoom-and-pan animation (run by the render server; no timers in the app).
    public init(screen: NSScreen, pictureMotion: PictureMotion) {
        playerLayer = nil
        self.pictureMotion = pictureMotion
        videoView = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        configure(screen: screen, opaque: true)
        let layer = CALayer()
        layer.contentsGravity = .resize
        layer.contentsScale = screen.backingScaleFactor
        layer.backgroundColor = NSColor.black.cgColor
        layer.isOpaque = true
        // No implicit animations when the contents or bounds change.
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        if let host = videoView.layer {
            layer.frame = host.bounds
            layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            host.masksToBounds = true
            host.addSublayer(layer)
        }
        motionLayer = layer
    }

    /// A transparent window with no content of its own, to host a lid session on a screen
    /// without a video window (the real system wallpaper shows through at rest).
    public init(lidHostOn screen: NSScreen) {
        playerLayer = nil
        pictureMotion = .off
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

    /// The window plays a video (false for a picture or a still's host window).
    public var hasPlayer: Bool { playerLayer != nil }

    /// The window shows a static picture.
    public var isPicture: Bool { motionLayer != nil }
    /// A picture with gentle motion: what shows (`visiblePictureRect`) changes over time.
    public var hasPictureMotion: Bool { motionLayer != nil && pictureMotion != .off }

    // MARK: Picture

    /// Shows `image` (already baked at the screen's pixel size) and, the first time, starts the
    /// gentle motion if the window has one. A picture window only.
    public func setPicture(_ image: CGImage) {
        guard let layer = motionLayer else { return }
        pictureImage = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = image
        CATransaction.commit()
        guard pictureMotion != .off, layer.animation(forKey: Self.motionKey) == nil else { return }
        layer.add(Self.motionAnimation(pictureMotion, size: layer.bounds.size), forKey: Self.motionKey)
        if motionPaused { pause(layer) }
    }

    /// Pauses (`speed = 0`, holding the current frame) or resumes the gentle motion from where it
    /// stopped. Nothing to do without motion.
    public func setMotionPaused(_ paused: Bool) {
        guard paused != motionPaused else { return }
        motionPaused = paused
        guard let layer = motionLayer, layer.animation(forKey: Self.motionKey) != nil else { return }
        if paused { pause(layer) } else { resume(layer) }
    }

    public var isMotionPaused: Bool { motionPaused }

    /// The part of `pictureImage` on screen right now, in its pixels (origin top left): the whole
    /// image without motion, else the region the zoom and pan show (read from the presentation
    /// layer, so it is exact while the motion is paused). Nil before the picture is set.
    public func visiblePictureRect() -> CGRect? {
        guard let image = pictureImage, let layer = motionLayer else { return nil }
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard layer.animation(forKey: Self.motionKey) != nil else { return full }
        let t = (layer.presentation() ?? layer).transform
        let w = layer.bounds.width, h = layer.bounds.height
        guard t.m11 > 0, t.m22 > 0, w > 0, h > 0 else { return full }
        // Around the layer's centre a content point p shows at (m11·px + m41, m22·py + m42). The
        // screen spans ±w/2, ±h/2, so the content shown is ((±w/2 − m41) / m11, (±h/2 − m42) / m22).
        let left = (-w / 2 - t.m41) / t.m11 + w / 2
        let width = w / t.m11
        // Layer y grows up unless the geometry is flipped; the image's rows run top down.
        let lowY = (-h / 2 - t.m42) / t.m22 + h / 2
        let height = h / t.m22
        let top = layer.contentsAreFlipped() ? lowY : h - (lowY + height)
        let kx = CGFloat(image.width) / w, ky = CGFloat(image.height) / h
        let rect = CGRect(x: left * kx, y: top * ky, width: width * kx, height: height * ky).integral
        return rect.intersection(full)
    }

    /// `pictureImage` cropped to what is on screen (`visiblePictureRect`): the lid source, so an
    /// effect starts from exactly the frame shown even mid-zoom.
    public func visiblePicture() -> CGImage? {
        guard let image = pictureImage, let rect = visiblePictureRect() else { return nil }
        if rect.size == CGSize(width: image.width, height: image.height) { return image }
        return image.cropping(to: rect) ?? image
    }

    private func pause(_ layer: CALayer) {
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        layer.speed = 0
        layer.timeOffset = now
    }

    private func resume(_ layer: CALayer) {
        let pausedAt = layer.timeOffset
        layer.speed = 1
        layer.timeOffset = 0
        layer.beginTime = 0
        layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - pausedAt
    }

    /// Scale 1 → `motion.scale` with a pan of `motion.pan` of the width (half that vertically)
    /// over `motion.duration`, autoreversing, forever. The pan never exceeds the zoom's margin
    /// (`(scale − 1) / 2` per side), so no edge shows. Capped at 30 fps: the zoom is slow.
    static func motionAnimation(_ motion: PictureMotion, size: CGSize) -> CABasicAnimation {
        let scale = CGFloat(motion.scale)
        var end = CATransform3DMakeScale(scale, scale, 1)
        end = CATransform3DTranslate(end, CGFloat(motion.pan) * size.width / scale,
                                     CGFloat(motion.pan) * 0.5 * size.height / scale, 0)
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = CATransform3DIdentity
        animation.toValue = end
        animation.duration = motion.duration
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.isRemovedOnCompletion = false
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)
        return animation
    }

    // MARK: Ready for display

    private var readyObservation: NSKeyValueObservation?

    /// Calls `ready` once (on the main thread) when the player layer has a frame to show, at once if
    /// it has one already (or the window has no player), or after `timeout` at the latest, so a
    /// video swapped in never fades in from black.
    func whenReadyForDisplay(timeout: TimeInterval, _ ready: @escaping () -> Void) {
        guard let playerLayer, !playerLayer.isReadyForDisplay else { ready(); return }
        var fired = false
        let fire: () -> Void = { [weak self] in
            guard !fired else { return }
            fired = true
            self?.readyObservation = nil
            ready()
        }
        readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.new]) { layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { fire() } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { MainActor.assumeIsolated { fire() } }
    }

    // MARK: Fade in

    /// Fades the window in over `seconds` on top of whatever is below it (a crossfade from the
    /// previous wallpaper), then calls `completion`. The window is see-through only while it fades.
    func fadeIn(seconds: Double, completion: @escaping () -> Void) {
        guard let root = contentView?.layer else { completion(); return }
        let wasOpaque = isOpaque
        let background = backgroundColor
        isOpaque = false
        backgroundColor = .clear
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                if let self {
                    self.isOpaque = wasOpaque
                    self.backgroundColor = background
                }
                completion()
            }
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = seconds
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        root.add(fade, forKey: "tesseract.fade")
        CATransaction.commit()
    }

    /// The window has a player layer and it is shown (always, while the window is up).
    public var isPlayerLayerVisible: Bool {
        guard let playerLayer else { return false }
        return !playerLayer.isHidden && playerLayer.superlayer != nil
    }

    /// The player layer's gravity, for a lid source drawn over it (aspect fill without a player).
    /// A picture's image is already the screen's size, so aspect fill is exact for it too.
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
        readyObservation = nil
        playerLayer?.player = nil
        motionLayer?.removeAllAnimations()
        motionLayer?.contents = nil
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
