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
    /// The picture's size in pixels as shown (turned, pixel aspect applied), nil when not known
    /// yet; with `shownGravity`, sets the session's drawable size (`LidSurfaceView.resolutionScale`).
    /// Main thread.
    var shownPixelSize: CGSize? { get }
    /// How the picture covers the screen.
    var shownGravity: LidSourceGravity { get }
    func start()
    func stop()
}

extension WallpaperLidSource {
    var shownPixelSize: CGSize? { nil }
    var shownGravity: LidSourceGravity { .aspectFill }
}

/// The playing wallpaper video as a lid frame source: the frames the player decodes anyway, read
/// through an `AVPlayerItemVideoOutput` (BGRA, IOSurface-backed, Metal-compatible), so the effect
/// shows the live video with no second decoder.
///
/// - Outputs are attached at `start()` and all removed at `stop()`; nothing is attached outside a
///   lid session. The session starts when the controller first engages (its 2° activation emits
///   the active output, which begins the session in the same main-thread turn).
/// - It follows the player's current item (an `AVPlayerLooper` swaps in a fresh copy at each
///   loop, and a new video replaces it), and also attaches outputs to an `AVQueuePlayer`'s queued
///   items ahead of time, so a loop boundary doesn't wait about 95 ms for a fresh output's first
///   buffer. Until the new current item has a buffer, the last frame is shown.
/// - `frame(forHostTime:)` asks the output for the item time at the frame's presentation time
///   and copies a pixel buffer only when there is a new one, else keeps the last. Each new pixel
///   buffer gets the next identity (a counter), so the surface rebuilds its blur pyramid only for
///   new pictures. Large videos go to the renderer as they are: its pyramid starts from a copy
///   downscaled to at most `LidRenderer.maxPyramidDimension`, and the sharp parts read the
///   full-size frame.
/// - Each frame carries how the player layer shows it: the video track's preferred transform
///   (read with the async `load` API; a portrait phone video's buffers are stored landscape), the
///   buffer's pixel aspect ratio, and the layer's gravity (fill or fit).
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
    /// The current item's display transform (rotation and flips only).
    private var transform = LidSourceGeometry.identity
    /// How far ahead of now the clock asks for frames (smoothed), so `hasNewFrame` looks at the
    /// same item time the next frame will.
    private var lead: CFTimeInterval = 1.0 / 60

    // Main thread:
    private weak var player: AVPlayer?
    private var observation: NSKeyValueObservation?
    /// The outputs attached, by item: the current one and the queued ones.
    private var attached: [ObjectIdentifier: (item: AVPlayerItem, output: AVPlayerItemVideoOutput)] = [:]
    /// Each item's display transform, once loaded.
    private var transforms: [ObjectIdentifier: LidSourceGeometry] = [:]
    private var running = false

    /// The video's size as shown (its display transform and pixel aspect applied): the current
    /// item's presentation size, or, before the item knows it (a player that hasn't played yet,
    /// say), the size the library measured at import (`knownSize`). Nil if neither is known.
    var shownPixelSize: CGSize? {
        if let size = player?.currentItem?.presentationSize, size.width > 0, size.height > 0 { return size }
        return knownSize
    }

    /// The video's display size from the library, if known.
    let knownSize: CGSize?

    var shownGravity: LidSourceGravity { gravity }

    /// Frames of `player`'s current item, whichever it is while the session runs.
    public init(player: AVPlayer, gravity: LidSourceGravity = .aspectFill, knownSize: CGSize? = nil) {
        self.player = player
        self.gravity = gravity
        self.knownSize = knownSize.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
    }

    /// Tests: frames from `output` (no player).
    init(output: VideoPixelOutput, gravity: LidSourceGravity = .aspectFill) {
        self.output = output
        self.gravity = gravity
        knownSize = nil
    }

    deinit {
        observation?.invalidate()
        for entry in attached.values { entry.item.remove(entry.output) }
    }

    // MARK: - Session (main thread)

    /// Attaches outputs to the player's current and queued items and follows item changes.
    func start() {
        guard !running, player != nil else { return }
        running = true
        observation = player?.observe(\.currentItem, options: [.initial, .new]) { [weak self] _, _ in
            if Thread.isMainThread {
                self?.follow()
            } else {
                DispatchQueue.main.async { self?.follow() }
            }
        }
    }

    /// Detaches every output and drops the last frame.
    func stop() {
        running = false
        observation?.invalidate()
        observation = nil
        for entry in attached.values { entry.item.remove(entry.output) }
        attached = [:]
        transforms = [:]
        lock.lock()
        output = nil
        last = nil
        transform = .identity
        lock.unlock()
    }

    /// Brings the outputs in line with the player now (the item read again here, not the one the
    /// notification carried, which may be stale by the time it is handled).
    private func follow() {
        guard running, let current = sync() else { return }
        // A looper queues the next copy around the swap: look once more shortly after (once).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.running, self.player?.currentItem === current else { return }
            _ = self.sync()
        }
    }

    /// Attaches outputs to the current and queued items and detaches the rest; returns the
    /// current item.
    @discardableResult
    private func sync() -> AVPlayerItem? {
        guard running, let player else { return nil }
        let current = player.currentItem
        var wanted = (player as? AVQueuePlayer)?.items() ?? []
        if let current, !wanted.contains(where: { $0 === current }) { wanted.insert(current, at: 0) }
        for (id, entry) in attached where !wanted.contains(where: { $0 === entry.item }) {
            entry.item.remove(entry.output)
            attached[id] = nil
            transforms[id] = nil
        }
        for item in wanted where attached[ObjectIdentifier(item)] == nil {
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: Self.pixelBufferAttributes)
            item.add(output)
            attached[ObjectIdentifier(item)] = (item, output)
            loadTransform(of: item)
        }
        let currentOutput = current.flatMap { attached[ObjectIdentifier($0)]?.output }
        replaceOutput(with: currentOutput)
        if let current, let loaded = transforms[ObjectIdentifier(current)] { setDisplayTransform(loaded) }
        return current
    }

    /// Reads the item's video track's preferred transform (async), for the frames of that item.
    private func loadTransform(of item: AVPlayerItem) {
        let id = ObjectIdentifier(item)
        let asset = item.asset
        Task { @MainActor [weak self] in
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let t = try? await track.load(.preferredTransform) else { return }
            guard let self, self.running, self.attached[id] != nil else { return }
            let geometry = LidSourceGeometry(a: t.a, b: t.b, c: t.c, d: t.d)
            self.transforms[id] = geometry
            if let current = self.player?.currentItem, ObjectIdentifier(current) == id {
                self.setDisplayTransform(geometry)
            }
        }
    }

    /// The current item's display transform (its rotation and flips; the translation is ignored).
    func setDisplayTransform(_ t: CGAffineTransform) {
        setDisplayTransform(LidSourceGeometry(a: t.a, b: t.b, c: t.c, d: t.d))
    }

    private func setDisplayTransform(_ geometry: LidSourceGeometry) {
        lock.lock()
        transform = geometry
        lock.unlock()
    }

    /// The display transform frames carry now (tests).
    var displayTransform: LidSourceGeometry {
        lock.lock()
        defer { lock.unlock() }
        return transform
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
        guard let output else { return currentLast() }
        let itemTime = output.itemTime(forHostTime: t)
        // Before the first frame, ask even without a "new" one: a paused player has a current
        // picture but reports nothing new.
        guard output.hasNewPixelBuffer(forItemTime: itemTime) || last == nil,
              let buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil),
              let made = Self.texture(from: buffer, cache: cache) else { return currentLast() }
        counter += 1
        var geometry = transform
        geometry.pixelAspect = Self.pixelAspect(of: buffer)
        last = LidSourceFrame(texture: made.texture, keepAlive: made.holder, identity: counter, gravity: gravity,
                              geometry: geometry)
        return last
    }

    /// The last frame with the display transform as it is now (its own buffer's pixel aspect kept).
    /// A paused video gets no new buffers, so a transform loaded after its first frame would
    /// otherwise never reach the picture. A changed geometry is a new identity, so the surface
    /// fits the picture again and rebuilds its pyramid. Call with the lock held.
    private func currentLast() -> LidSourceFrame? {
        guard var frame = last else { return nil }
        var geometry = transform
        geometry.pixelAspect = frame.geometry.pixelAspect
        guard geometry != frame.geometry else { return frame }
        counter += 1
        frame.geometry = geometry
        frame.identity = counter
        last = frame
        return frame
    }

    /// The buffer's pixel aspect ratio (width / height of one pixel), 1 without the attachment.
    static func pixelAspect(of buffer: CVPixelBuffer) -> Double {
        guard let value = CVBufferCopyAttachment(buffer, kCVImageBufferPixelAspectRatioKey, nil),
              let ratio = value as? [CFString: Any],
              let horizontal = (ratio[kCVImageBufferPixelAspectRatioHorizontalSpacingKey] as? NSNumber)?.doubleValue,
              let vertical = (ratio[kCVImageBufferPixelAspectRatioVerticalSpacingKey] as? NSNumber)?.doubleValue,
              horizontal > 0, vertical > 0 else { return 1 }
        return horizontal / vertical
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
