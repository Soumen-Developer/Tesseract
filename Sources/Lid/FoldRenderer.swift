import CoreVideo
import Metal
import MetalKit
import MetalPerformanceShaders
import os
import TesseractCore

/// Draws the newest captured frame through `FoldShader` into an `MTKView` (main thread). The view
/// is paused with `enableSetNeedsDisplay`, so it draws only when asked: on `update` or when a new
/// frame arrives. With blur on and progress above 0.01 the frame first goes through an
/// `MPSImageGaussianBlur` (sigma 8 p, rounded to 0.5 steps; one cached kernel per step) into a
/// reused intermediate texture.
///
/// The device, queue, library, pipeline and blur kernels live as long as the renderer (they are
/// small); `releaseTextures()` drops the frame, the texture cache contents and the intermediate.
@MainActor
final class FoldRenderer: NSObject, MTKViewDelegate {
    static let pixelFormat: MTLPixelFormat = .bgra8Unorm

    let device: MTLDevice
    let mailbox = FrameMailbox()
    var uniforms = DesktopFoldUniforms(effect: 0, progress: 0, blur: 0)

    private let queue: MTLCommandQueue
    private var library: MTLLibrary?
    private var pipeline: MTLRenderPipelineState?
    private var textureCache: CVMetalTextureCache?
    private var intermediate: MTLTexture?
    private var blurKernels: [Float: MPSImageGaussianBlur] = [:]
    private var warmUpTask: Task<Void, Never>?

    private static let log = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "lid")

    init(device: MTLDevice) throws {
        guard let queue = device.makeCommandQueue() else { throw DesktopFoldError.noMetal }
        self.device = device
        self.queue = queue
        super.init()
    }

    /// Compiles the shader and builds the pipeline in the background (Metal's asynchronous
    /// compile), so the first `prepare` finds them ready. Does nothing if already built or running.
    func warmUp() {
        guard pipeline == nil, warmUpTask == nil else { return }
        let device = self.device
        warmUpTask = Task { @MainActor [weak self] in
            do {
                let library = try await device.makeLibrary(source: FoldShader.source, options: nil)
                let pipeline = try await device.makeRenderPipelineState(descriptor: Self.pipelineDescriptor(library))
                if let self, self.pipeline == nil {
                    self.library = library
                    self.pipeline = pipeline
                }
            } catch {
                Self.log.error("lid fold shader warm-up failed: \(String(describing: error), privacy: .public)")
            }
            self?.warmUpTask = nil
        }
    }

    /// Waits for a running warm-up, then compiles synchronously if the pipeline still isn't built
    /// (no warm-up ran, or it failed); later calls do nothing.
    func prepare() async throws {
        if let warmUpTask { await warmUpTask.value }
        try prepareNow()
    }

    /// The synchronous compile (the fallback when no warm-up ran).
    func prepareNow() throws {
        guard pipeline == nil else { return }
        do {
            let library = try self.library ?? device.makeLibrary(source: FoldShader.source, options: nil)
            self.library = library
            pipeline = try device.makeRenderPipelineState(descriptor: Self.pipelineDescriptor(library))
        } catch {
            throw DesktopFoldError.shader(String(describing: error))
        }
    }

    var isPrepared: Bool { pipeline != nil }

    private static func pipelineDescriptor(_ library: MTLLibrary) -> MTLRenderPipelineDescriptor {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Tesseract fold"
        descriptor.vertexFunction = library.makeFunction(name: FoldShader.vertexFunction)
        descriptor.fragmentFunction = library.makeFunction(name: FoldShader.fragmentFunction)
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        return descriptor
    }

    /// Drops the current frame (and ignores the stream's later frames), the cached textures and
    /// the intermediate. The library, pipeline and blur kernels are kept.
    func releaseTextures() {
        mailbox.close()
        intermediate = nil
        if let textureCache { CVMetalTextureCacheFlush(textureCache, 0) }
        textureCache = nil
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        // Nothing captured yet: draw nothing, so the (transparent) window shows nothing either.
        guard let pipeline, let pixelBuffer = mailbox.latest,
              let made = makeTexture(from: pixelBuffer),
              let commandBuffer = queue.makeCommandBuffer() else { return }
        let (cvTexture, source) = made
        commandBuffer.label = "Tesseract fold"

        var input = source
        let p = uniforms.progress
        if uniforms.blur == 1, p > 0.01 {
            let sigma = (8 * p * 2).rounded() / 2
            if sigma > 0, let target = intermediateTexture(matching: source) {
                blurKernel(sigma: sigma).encode(commandBuffer: commandBuffer, sourceTexture: source,
                                                destinationTexture: target)
                input = target
            }
        }

        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let size = view.drawableSize
        var shaderUniforms = FoldShaderUniforms(uniforms, resolution: SIMD2(Float(size.width), Float(size.height)))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(input, index: 0)
        encoder.setFragmentBytes(&shaderUniforms, length: MemoryLayout<FoldShaderUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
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

    private func intermediateTexture(matching source: MTLTexture) -> MTLTexture? {
        if let intermediate, intermediate.width == source.width, intermediate.height == source.height {
            return intermediate
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.pixelFormat, width: source.width, height: source.height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        intermediate = device.makeTexture(descriptor: descriptor)
        return intermediate
    }

    private func blurKernel(sigma: Float) -> MPSImageGaussianBlur {
        if let kernel = blurKernels[sigma] { return kernel }
        let kernel = MPSImageGaussianBlur(device: device, sigma: sigma)
        kernel.edgeMode = .clamp
        blurKernels[sigma] = kernel
        return kernel
    }
}

/// Keeps a `CVMetalTexture` alive until a command buffer completes. It is only retained and
/// released across threads, never read, so the unchecked conformance is safe.
private final class TextureKeepAlive: @unchecked Sendable {
    let texture: CVMetalTexture
    init(_ texture: CVMetalTexture) { self.texture = texture }
}
