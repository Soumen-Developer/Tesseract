import CoreVideo
import Foundation
import Metal
import QuartzCore

/// Where a lid session's pictures come from: the desktop capture (Whole desktop), the playing
/// video or a still (Wallpaper only). Called on the display clock's thread, so implementations
/// must be thread-safe.
public protocol LidFrameSource: AnyObject {
    /// The frame to show at host time `t` (seconds, `CACurrentMediaTime` base), made with `cache`
    /// when it comes from a pixel buffer, and an object to keep alive until the GPU has finished
    /// reading the texture (the `CVMetalTexture`, say). Nil while there is no frame yet. Taking a
    /// texture clears `hasNewFrame`.
    func texture(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> (MTLTexture, keepAlive: AnyObject)?
    /// A frame arrived since the last `texture(forHostTime:cache:)`.
    var hasNewFrame: Bool { get }
}

/// A source that always shows one texture (tests, offscreen renders, stills already on the GPU).
public final class LidTextureFrameSource: LidFrameSource, @unchecked Sendable {
    private let lock = NSLock()
    private var current: MTLTexture
    private var isNew = true

    public init(texture: MTLTexture) {
        current = texture
    }

    /// Replaces the texture; the next tick sees a new frame.
    public func replace(with texture: MTLTexture) {
        lock.lock()
        current = texture
        isNew = true
        lock.unlock()
    }

    public var hasNewFrame: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isNew
    }

    public func texture(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> (MTLTexture, keepAlive: AnyObject)? {
        lock.lock()
        defer { lock.unlock() }
        isNew = false
        return (current, current)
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
