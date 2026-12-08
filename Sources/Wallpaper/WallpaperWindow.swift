import AppKit
import AVFoundation
import CoreImage
import TesseractCore

/// One borderless window at desktop level (behind the icons) covering a single screen, showing
/// either a shared player through an `AVPlayerLayer` or a still image (the lid-effect snapshot of
/// the system wallpaper).
///
/// Layer tree: the content view's layer → `stageLayer` (owns the lid perspective) → `lidLayer`
/// (the "lid content" wrapper that `applyLid` transforms, anchored at its bottom edge) → the
/// player layer or the image layer. At rest (identity lid) the perspective, Core Image filter
/// support, filters and mask are all off, so the tree costs the same as a plain player window.
public final class WallpaperWindow: NSWindow {
    private let playerLayer: AVPlayerLayer?
    private let imageLayer: CALayer?
    private let stageLayer = CALayer()
    private let lidLayer = CALayer()
    private var lastLid = LidTransform.identity
    /// Created on the first non-zero blur, then updated in place through
    /// `filters.lidBlur.inputRadius`; released in `tearDown()`.
    private var blurFilter: CIFilter?
    private static let blurName = "lidBlur"
    private static let blurRadiusKeyPath = "filters.lidBlur.inputRadius"

    /// Perspective depth for the lid rotation (`sublayerTransform.m34 = -1/1200`).
    private static let perspectiveDistance: CGFloat = 1200
    /// The iris circle's centre, as fractions of the width and height. Layer coordinates here are
    /// not flipped, so y = 0.4 is 40 % of the height measured from the BOTTOM edge. The Metal fold
    /// shader expresses the same point as (0.5, 0.6) in top-left-origin UV.
    private static let irisCenter = CGPoint(x: 0.5, y: 0.4)

    /// The iris radius at fraction 1: the distance from the centre to the farthest corner of
    /// `bounds`, so no corner is clipped while the iris is nearly open. Same rule as the shader.
    static func irisFullRadius(in bounds: CGRect) -> CGFloat {
        let cx = bounds.width * irisCenter.x
        let cy = bounds.height * irisCenter.y
        return hypot(max(cx, bounds.width - cx), max(cy, bounds.height - cy))
    }

    /// A window playing `player`.
    public init(screen: NSScreen, player: AVPlayer, fit: FitMode) {
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = Self.gravity(for: fit)
        playerLayer = layer
        imageLayer = nil
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        configure(screen: screen, content: layer)
    }

    /// A window showing a still image (aspect-fill), used as the lid-effect snapshot when the
    /// built-in screen has no live wallpaper.
    public init(screen: NSScreen, image: CGImage) {
        let layer = CALayer()
        layer.contents = image
        layer.contentsGravity = .resizeAspectFill
        layer.contentsScale = screen.backingScaleFactor
        layer.masksToBounds = true
        playerLayer = nil
        imageLayer = layer
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        configure(screen: screen, content: layer)
    }

    private func configure(screen: NSScreen, content: CALayer) {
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

        // The perspective (`stageLayer.sublayerTransform`) and `layerUsesCoreImageFilters` are
        // switched on by `applyLid` only while the lid transform is not identity.
        let bounds = view.bounds
        stageLayer.frame = bounds
        stageLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]

        lidLayer.frame = bounds
        lidLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        setHingeAnchor()
        content.backgroundColor = NSColor.black.cgColor
        content.frame = lidLayer.bounds
        content.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]

        lidLayer.addSublayer(content)
        stageLayer.addSublayer(lidLayer)
        view.layer?.addSublayer(stageLayer)
        contentView = view
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    /// Changes fill/fit without rebuilding the window (no effect on an image window).
    public func setFit(_ fit: FitMode) {
        guard let playerLayer else { return }
        let gravity = Self.gravity(for: fit)
        if playerLayer.videoGravity != gravity { playerLayer.videoGravity = gravity }
    }

    /// Detaches the player (or drops the image) and removes the window from screen.
    public func tearDown() {
        playerLayer?.player = nil
        imageLayer?.contents = nil
        lidLayer.filters = nil
        lidLayer.mask = nil
        blurFilter = nil
        orderOut(nil)
        close()
    }

    // MARK: - Lid effect

    /// Applies a lid transform to the content: rotation about the bottom edge (the hinge) with
    /// perspective, uniform scale, opacity, Gaussian blur and an iris mask. `.identity` removes the
    /// filter and the mask, resets the transform and opacity, and switches off the perspective and
    /// Core Image filter support, so nothing extra is composited at rest. All changes are made
    /// without implicit animations.
    public func applyLid(_ t: LidTransform) {
        guard t != lastLid else { return }
        lastLid = t

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        setHingeAnchor()

        if t == .identity {
            lidLayer.transform = CATransform3DIdentity
            lidLayer.opacity = 1
            lidLayer.filters = nil
            lidLayer.mask = nil
            if !CATransform3DIsIdentity(stageLayer.sublayerTransform) {
                stageLayer.sublayerTransform = CATransform3DIdentity
            }
            if contentView?.layerUsesCoreImageFilters == true { contentView?.layerUsesCoreImageFilters = false }
            return
        }

        if CATransform3DIsIdentity(stageLayer.sublayerTransform) {
            var perspective = CATransform3DIdentity
            perspective.m34 = -1 / Self.perspectiveDistance
            stageLayer.sublayerTransform = perspective
        }

        let radians = CGFloat(t.rotationXDegrees) * .pi / 180
        let rotate = CATransform3DMakeRotation(radians, 1, 0, 0)
        let scale = CATransform3DMakeScale(CGFloat(t.scale), CGFloat(t.scale), 1)
        // CATransform3DConcat(a, b) applies a first, then b.
        lidLayer.transform = CATransform3DConcat(rotate, scale)
        lidLayer.opacity = Float(min(max(t.opacity, 0), 1))

        setBlur(radius: t.blurRadius)

        if t.irisFraction < 1 {
            let mask = (lidLayer.mask as? CAShapeLayer) ?? CAShapeLayer()
            let bounds = lidLayer.bounds
            mask.frame = bounds
            let radius = CGFloat(max(t.irisFraction, 0)) * Self.irisFullRadius(in: bounds)
            let center = CGPoint(x: bounds.width * Self.irisCenter.x, y: bounds.height * Self.irisCenter.y)
            mask.path = CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                 width: radius * 2, height: radius * 2), transform: nil)
            mask.fillColor = NSColor.black.cgColor
            if lidLayer.mask !== mask { lidLayer.mask = mask }
        } else {
            lidLayer.mask = nil
        }
    }

    /// Attaches the cached Gaussian blur on the first non-zero radius and updates it in place after
    /// that; detaches it (keeping the cached filter) at zero.
    private func setBlur(radius: Double) {
        guard radius > 0 else {
            if lidLayer.filters != nil { lidLayer.filters = nil }
            return
        }
        if lidLayer.filters?.isEmpty == false {
            lidLayer.setValue(radius, forKeyPath: Self.blurRadiusKeyPath)
            return
        }
        if blurFilter == nil, let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setDefaults()
            blur.name = Self.blurName
            blurFilter = blur
        }
        guard let blur = blurFilter else { return }
        contentView?.layerUsesCoreImageFilters = true   // required before a layer filter attaches
        blur.setValue(radius, forKey: kCIInputRadiusKey)
        lidLayer.filters = [blur]
    }

    /// Moves the lid layer's anchor to the middle of its bottom edge, adjusting the position so its
    /// frame stays where it is (the content doesn't move). A no-op once set.
    private func setHingeAnchor() {
        let hinge = CGPoint(x: 0.5, y: 0)
        guard lidLayer.anchorPoint != hinge else { return }
        let frame = lidLayer.frame
        lidLayer.anchorPoint = hinge
        lidLayer.frame = frame
    }

    /// What is actually on the lid layer right now, decoded back from its properties.
    public func lidReadback() -> LidLayerReadback {
        let m = lidLayer.transform
        // transform = rotateX(θ) · scale(s, s, 1): m11 = s, m23 = sin θ, m33 = cos θ.
        let scale = Double(sqrt(m.m11 * m.m11 + m.m12 * m.m12 + m.m13 * m.m13))
        let rotation = Double(atan2(m.m23, m.m33)) * 180 / .pi
        let filters = lidLayer.filters ?? []
        let blur = filters.isEmpty ? 0 : (lidLayer.value(forKeyPath: Self.blurRadiusKeyPath) as? NSNumber)?.doubleValue ?? 0
        var iris = 1.0
        if let mask = lidLayer.mask as? CAShapeLayer, let path = mask.path {
            let full = Self.irisFullRadius(in: lidLayer.bounds)
            if full > 0 { iris = Double(path.boundingBoxOfPath.width / 2 / full) }
        }
        return LidLayerReadback(rotationXDegrees: rotation, scale: scale, opacity: Double(lidLayer.opacity),
                                blurRadius: blur, irisFraction: iris, filterCount: filters.count,
                                hasMask: lidLayer.mask != nil, anchorPoint: lidLayer.anchorPoint,
                                frame: lidLayer.frame,
                                hasPerspective: !CATransform3DIsIdentity(stageLayer.sublayerTransform),
                                usesCoreImageFilters: contentView?.layerUsesCoreImageFilters ?? false)
    }

    private static func gravity(for fit: FitMode) -> AVLayerVideoGravity {
        switch fit {
        case .fill: return .resizeAspectFill
        case .fit: return .resizeAspect
        }
    }
}

/// The lid layer's state as read back from Core Animation (used by `--lid-demo` logging).
public struct LidLayerReadback: Equatable {
    public var rotationXDegrees: Double
    public var scale: Double
    public var opacity: Double
    public var blurRadius: Double
    public var irisFraction: Double
    public var filterCount: Int
    public var hasMask: Bool
    /// The lid layer's anchor point and frame (the frame is the untransformed layout box only
    /// while the transform is identity).
    public var anchorPoint: CGPoint
    public var frame: CGRect
    /// Whether the parent's perspective `sublayerTransform` and the hosting view's
    /// `layerUsesCoreImageFilters` are on (both off at rest).
    public var hasPerspective: Bool
    public var usesCoreImageFilters: Bool
}
