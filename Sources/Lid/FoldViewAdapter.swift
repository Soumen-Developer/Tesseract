import CoreVideo
import LidRender
import Metal
import MetalKit
import TesseractCore

/// A thin bridge that keeps the current Whole-desktop overlay (a paused `MTKView`, drawn on main
/// when asked) working on `LidRenderer`'s effects until the overlay moves to a display-linked
/// `LidSurface` (stage 2.1, Task 3). It draws the newest captured frame from `mailbox` with the
/// effect and blur in `uniforms`.
///
/// The device, renderer and pipelines live as long as the adapter; `releaseTextures()` drops the
/// frame, the texture cache and the blur pyramid.
@MainActor
final class FoldViewAdapter: NSObject, MTKViewDelegate {
    static let pixelFormat = LidRenderer.pixelFormat

    let device: MTLDevice
    let renderer: LidRenderer
    let mailbox = FrameMailbox()
    var uniforms = DesktopFoldUniforms(effect: 0, progress: 0, blur: 0)

    private var textureCache: CVMetalTextureCache?
    private let scratch = LidRenderScratch()
    private var lastBuffer: CVPixelBuffer?
    private var start: CFTimeInterval?

    init(device: MTLDevice) throws {
        self.device = device
        do {
            renderer = try LidRenderer(device: device)
        } catch {
            throw DesktopFoldError.noMetal
        }
        super.init()
    }

    /// The effect `uniforms` selects (the indices are `LidEffect`'s).
    static func effect(_ uniforms: DesktopFoldUniforms) -> LidEffect {
        LidEffect(rawValue: Int(uniforms.effect)) ?? .duo
    }

    /// The blur softness `uniforms` selects.
    static func softness(_ uniforms: DesktopFoldUniforms) -> Float {
        uniforms.blur >= 0.5 ? LidRenderer.blurSoftness : 0
    }

    /// Builds the pipelines in the background, so the first `prepare` finds them ready.
    func warmUp() { renderer.warmUp() }

    /// Waits for a running warm-up, then builds whatever is missing.
    func prepare() async throws {
        do { try await renderer.prepare() } catch { throw DesktopFoldError.shader(String(describing: error)) }
    }

    /// The synchronous build (the fallback when no warm-up ran).
    func prepareNow() throws {
        do { try renderer.prepareNow() } catch { throw DesktopFoldError.shader(String(describing: error)) }
    }

    var isPrepared: Bool { renderer.isPrepared }

    /// Drops the current frame (and ignores the stream's later frames), the cached textures and
    /// the pyramid. The pipelines are kept.
    func releaseTextures() {
        mailbox.close()
        scratch.release()
        lastBuffer = nil
        start = nil
        if let textureCache { CVMetalTextureCacheFlush(textureCache, 0) }
        textureCache = nil
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        // Nothing captured yet: draw nothing, so the (transparent) window shows nothing either.
        guard let pixelBuffer = mailbox.latest, let (cvTexture, source) = makeTexture(from: pixelBuffer),
              let commandBuffer = renderer.queue.makeCommandBuffer(),
              let drawable = view.currentDrawable else { return }
        commandBuffer.label = "Tesseract fold"
        let now = CACurrentMediaTime()
        let start = self.start ?? now
        self.start = start
        let sourceChanged = pixelBuffer !== lastBuffer
        lastBuffer = pixelBuffer
        let target = drawable.texture
        let shaderUniforms = LidUniforms(
            progress: uniforms.progress, blur: Self.softness(uniforms), time: Float(now - start),
            resolution: SIMD2(Float(target.width), Float(target.height)),
            sourceSize: SIMD2(Float(source.width), Float(source.height)))
        guard renderer.encode(into: commandBuffer, source: source, sourceChanged: sourceChanged, target: target,
                              effect: Self.effect(uniforms), uniforms: shaderUniforms, scratch: scratch) else { return }
        commandBuffer.present(drawable)
        // The CVMetalTexture must outlive the GPU work that reads its texture.
        let keepAlive = TextureKeepAlive(cvTexture)
        commandBuffer.addCompletedHandler { _ in withExtendedLifetime(keepAlive) {} }
        commandBuffer.commit()
    }

    // MARK: - Textures

    private func makeTexture(from pixelBuffer: CVPixelBuffer) -> (CVMetalTexture, MTLTexture)? {
        // Once per draw: lets the cache let go of surfaces it no longer needs, so the
        // ScreenCaptureKit surface pool (queue depth 3) can't stall.
        if let textureCache { CVMetalTextureCacheFlush(textureCache, 0) }
        if textureCache == nil {
            var cache: CVMetalTextureCache?
            CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
            textureCache = cache
        }
        guard let textureCache else { return nil }
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, pixelBuffer, nil, Self.pixelFormat,
            CVPixelBufferGetWidth(pixelBuffer), CVPixelBufferGetHeight(pixelBuffer), 0, &cvTexture)
        guard status == kCVReturnSuccess, let cvTexture, let texture = CVMetalTextureGetTexture(cvTexture) else {
            return nil
        }
        return (cvTexture, texture)
    }
}

/// Keeps a `CVMetalTexture` alive until a command buffer completes. It is only retained and
/// released across threads, never read, so the unchecked conformance is safe.
private final class TextureKeepAlive: @unchecked Sendable {
    let texture: CVMetalTexture
    init(_ texture: CVMetalTexture) { self.texture = texture }
}
