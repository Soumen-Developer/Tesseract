import AVFoundation
import CoreVideo
import Foundation
import LidRender
import Metal
import QuartzCore

/// What `VideoFrameSource` reads pixel buffers from: `AVPlayerItemVideoOutput` (tests inject a
/// fake). Called on the display clock's thread.
protocol VideoPixelOutput: AnyObject {
    func itemTime(forHostTime hostTimeInSeconds: CFTimeInterval) -> CMTime
    func hasNewPixelBuffer(forItemTime itemTime: CMTime) -> Bool
    func copyPixelBuffer(forItemTime itemTime: CMTime,
                         itemTimeForDisplay outItemTimeForDisplay: UnsafeMutablePointer<CMTime>?) -> CVPixelBuffer?
}

extension AVPlayerItemVideoOutput: VideoPixelOutput {}

/// A lid session's source on the wallpaper: started when the session begins, stopped once its
/// clear has ended (main thread).
protocol WallpaperLidSource: LidFrameSource {
    /// For the logs: "video" or "still".
    var kind: String { get }
    func start()
    func stop()
}

/// The playing wallpaper video as a lid frame source: the frames the player decodes anyway, read
/// through an `AVPlayerItemVideoOutput` (BGRA, IOSurface-backed, Metal-compatible), so the effect
/// shows the live video with no second decoder.
///
/// - The output is attached to the player's current item at `start()` and removed at `stop()`;
///   nothing is attached outside a lid session.
/// - It follows the player's `currentItem` (an `AVPlayerLooper` swaps in a fresh copy of the
///   item at each loop, and a new video replaces it): the output moves to the new item, and the
///   last frame is shown until the new item's first pixel buffer arrives.
/// - `frame(forHostTime:)` asks the output for the item time at the frame's presentation time
///   and copies a pixel buffer only when there is a new one, else keeps the last. Each new pixel
///   buffer gets the next identity (a counter), so the surface rebuilds its blur pyramid only for
///   new pictures. Large videos go to the renderer as they are: its pyramid starts from a copy
///   downscaled to at most `LidRenderer.maxPyramidDimension`, and the sharp parts read the
///   full-size frame.
/// - The picture is aspect-filled or aspect-fitted like the player layer (`gravity`).
///
/// `start`, `stop` and the player observation run on main; the frame methods run on the display
/// clock's thread, behind a lock.
public final class VideoFrameSource: WallpaperLidSource, @unchecked Sendable {
    static let pixelBufferAttributes: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
    ]

    let kind = "video"
    public let gravity: LidSourceGravity

    private let lock = NSLock()
    private var output: VideoPixelOutput?
    private var last: LidSourceFrame?
    private var counter: UInt64 = 0
    /// How far ahead of now the clock asks for frames (smoothed), so `hasNewFrame` looks at the
    /// same item time the next frame will.
    private var lead: CFTimeInterval = 1.0 / 60

    // Main thread:
    private weak var player: AVPlayer?
    private var observation: NSKeyValueObservation?
    private var attached: (item: AVPlayerItem, output: AVPlayerItemVideoOutput)?
    private var running = false

    /// Frames of `player`'s current item, whichever it is while the session runs.
    public init(player: AVPlayer, gravity: LidSourceGravity = .aspectFill) {
        self.player = player
        self.gravity = gravity
    }

    /// Tests: frames from `output` (no player).
    init(output: VideoPixelOutput, gravity: LidSourceGravity = .aspectFill) {
        self.output = output
        self.gravity = gravity
    }

    deinit {
        observation?.invalidate()
        if let attached { attached.item.remove(attached.output) }
    }

    // MARK: - Session (main thread)

    /// Attaches the output to the player's current item and follows item changes.
    func start() {
        guard !running, let player else { return }
        running = true
        observation = player.observe(\.currentItem, options: [.initial, .new]) { [weak self] player, _ in
            let item = player.currentItem
            if Thread.isMainThread {
                self?.follow(item)
            } else {
                DispatchQueue.main.async { self?.follow(item) }
            }
        }
    }

    /// Detaches the output and drops the last frame.
    func stop() {
        running = false
        observation?.invalidate()
        observation = nil
        if let attached { attached.item.remove(attached.output) }
        attached = nil
        lock.lock()
        output = nil
        last = nil
        lock.unlock()
    }

    private func follow(_ item: AVPlayerItem?) {
        guard running, item !== attached?.item else { return }
        if let attached { attached.item.remove(attached.output) }
        attached = nil
        guard let item else {
            replaceOutput(with: nil)
            return
        }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: Self.pixelBufferAttributes)
        item.add(output)
        attached = (item, output)
        replaceOutput(with: output)
    }

    /// The item behind the output changed: read `output` from now on, keeping the last frame
    /// until it has one.
    func replaceOutput(with output: VideoPixelOutput?) {
        lock.lock()
        self.output = output
        lock.unlock()
    }

    // MARK: - LidFrameSource (clock thread)

    public var hasNewFrame: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let output else { return false }
        return output.hasNewPixelBuffer(forItemTime: output.itemTime(forHostTime: CACurrentMediaTime() + lead))
    }

    public func frame(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> LidSourceFrame? {
        lock.lock()
        defer { lock.unlock() }
        let ahead = min(max(t - CACurrentMediaTime(), 0), 0.1)
        lead += 0.1 * (ahead - lead)
        guard let output else { return last }
        let itemTime = output.itemTime(forHostTime: t)
        // Before the first frame, ask even without a "new" one: a paused player has a current
        // picture but reports nothing new.
        guard output.hasNewPixelBuffer(forItemTime: itemTime) || last == nil,
              let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil),
              let made = Self.texture(from: buffer, cache: cache) else { return last }
        counter += 1
        last = LidSourceFrame(texture: made.texture, keepAlive: made.holder, identity: counter, gravity: gravity)
        return last
    }

    /// A Metal texture over `buffer`'s IOSurface (no copy), with what keeps it valid.
    static func texture(from buffer: CVPixelBuffer, cache: CVMetalTextureCache) -> (texture: MTLTexture, holder: AnyObject)? {
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        var made: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, buffer, nil,
                                                               .bgra8Unorm, width, height, 0, &made)
        guard status == kCVReturnSuccess, let made, let texture = CVMetalTextureGetTexture(made) else { return nil }
        return (texture, PixelBufferHolder(buffer: buffer, texture: made))
    }
}

/// Keeps a pixel buffer and its Metal texture alive while the GPU reads them.
private final class PixelBufferHolder {
    let buffer: CVPixelBuffer
    let texture: CVMetalTexture
    init(buffer: CVPixelBuffer, texture: CVMetalTexture) {
        self.buffer = buffer
        self.texture = texture
    }
}
