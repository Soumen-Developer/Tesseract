import CoreVideo
import Foundation
import Metal
import QuartzCore

/// How a source's picture covers the surface when their aspect ratios differ, as
/// `AVLayerVideoGravity` does for the wallpaper's player layer.
public enum LidSourceGravity: Sendable, Equatable {
    /// Stretched over the whole surface (a source with the surface's aspect: the desktop capture).
    case stretch
    /// Scaled to cover the surface, cropping the overflow equally on both sides.
    case aspectFill
    /// Scaled to fit inside the surface, with black bars equally on both sides.
    case aspectFit
}

/// How a frame's pixels are shown: the linear part of a display transform (as
/// `AVAssetTrack.preferredTransform`'s a, b, c, d, in pixel coordinates with y down, so a portrait
/// phone video is `a: 0, b: 1, c: -1, d: 0`: turned 90° clockwise) and the pixel aspect ratio
/// (width / height of one stored pixel). The surface turns and scales the picture before drawing.
public struct LidSourceGeometry: Equatable, Sendable {
    public var a: Double
    public var b: Double
    public var c: Double
    public var d: Double
    public var pixelAspect: Double

    public init(a: Double = 1, b: Double = 0, c: Double = 0, d: Double = 1, pixelAspect: Double = 1) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.pixelAspect = pixelAspect.isFinite && pixelAspect > 0 ? pixelAspect : 1
    }

    public static let identity = LidSourceGeometry()

    /// Shown as stored: no turn, no flip, square pixels.
    public var isIdentity: Bool {
        a == 1 && b == 0 && c == 0 && d == 1 && abs(pixelAspect - 1) < 1e-3
    }
}

/// One frame from a `LidFrameSource`.
public struct LidSourceFrame {
    public var texture: MTLTexture
    /// Kept alive until the GPU has finished reading `texture` (the `CVMetalTexture`, say).
    public var keepAlive: AnyObject
    /// Changes whenever the picture changes (a counter, an IOSurface ID, …), so a renderer can
    /// tell a new frame from the one it already prepared, whenever it arrived.
    public var identity: UInt64
    /// How the picture covers the surface (the surface crops or letterboxes it before drawing).
    public var gravity: LidSourceGravity
    /// How the stored pixels are turned and scaled for display.
    public var geometry: LidSourceGeometry

    public init(texture: MTLTexture, keepAlive: AnyObject, identity: UInt64, gravity: LidSourceGravity = .stretch,
                geometry: LidSourceGeometry = .identity) {
        self.texture = texture
        self.keepAlive = keepAlive
        self.identity = identity
        self.gravity = gravity
        self.geometry = geometry
    }
}

/// Where a lid session's pictures come from: the desktop capture (Whole desktop), the playing
/// video or a still (Wallpaper only). Called on the display clock's thread, so implementations
/// must be thread-safe.
public protocol LidFrameSource: AnyObject {
    /// The frame to show at host time `t` (seconds, `CACurrentMediaTime` base), made with `cache`
    /// when it comes from a pixel buffer. Nil while there is no frame yet. Taking a frame clears
    /// `hasNewFrame`; the frame's `identity` says whether it is new, atomically with the texture.
    func frame(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> LidSourceFrame?
    /// A frame arrived since the last `frame(forHostTime:cache:)` (a hint to draw this refresh).
    var hasNewFrame: Bool { get }
}

/// A source that always shows one texture (tests, offscreen renders, stills already on the GPU).
public final class LidTextureFrameSource: LidFrameSource, @unchecked Sendable {
    private let lock = NSLock()
    private var current: MTLTexture
    private var isNew = true
    private var identity = LidTextureFrameSource.nextIdentity()

    /// Identities unique across every texture source in the process, so a renderer that is
    /// handed a different source never mistakes its first frame for one it already prepared.
    private static let identityLock = NSLock()
    private static var lastIdentity: UInt64 = 0
    static func nextIdentity() -> UInt64 {
        identityLock.lock()
        defer { identityLock.unlock() }
        lastIdentity += 1
        return lastIdentity
    }

    public init(texture: MTLTexture) {
        current = texture
    }

    /// Replaces the texture; the next tick sees a new frame.
    public func replace(with texture: MTLTexture) {
        lock.lock()
        current = texture
        isNew = true
        identity = Self.nextIdentity()
        lock.unlock()
    }

    public var hasNewFrame: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isNew
    }

    public func frame(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> LidSourceFrame? {
        lock.lock()
        defer { lock.unlock() }
        isNew = false
        return LidSourceFrame(texture: current, keepAlive: current, identity: identity)
    }

    /// A mid-grey texture of the given size (tests).
    public static func solid(device: MTLDevice, width: Int, height: Int) -> LidTextureFrameSource? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let bytes = [UInt8](repeating: 128, count: width * height * 4)
        bytes.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: width * 4)
        }
        return LidTextureFrameSource(texture: texture)
    }
}
