import CoreVideo
import Foundation
import Metal
import os
import QuartzCore
import TesseractCore

/// The uniforms as the shader sees them. Layout matches `LidUniforms` in `LidShaders.source`
/// (four floats, two float2, five floats: 52 bytes, padded to 56).
public struct LidUniforms: Equatable {
    public var progress: Float
    /// Blur softness, 0...1 (0: blur off). Mac Duo's ported effects also call it `soft`.
    public var blur: Float
    /// Seconds since the session began (drives animated effects).
    public var time: Float
    /// Blur strength 0...1 from Mac Duo's defocus curve (`LidVisualState`); negative means "not
    /// given", and the shader falls back to `pow(progress, 0.7)` (Duo; each Mac Duo port has its
    /// own fallback).
    public var defocus: Float
    /// Output size in pixels.
    public var resolution: SIMD2<Float>
    /// Source size in pixels.
    public var sourceSize: SIMD2<Float>
    /// The progress the fade-in starts from: the output's alpha is
    /// `smoothstep(fadeStart, fadeStart + 0.05, progress)`. 0 unless the session's first frame
    /// came late (`LidSurface`).
    public var fadeStart: Float
    /// The lid's rotation from its resting plane in radians (`LidVisualState.tilt`, Ghost);
    /// negative means "not given", and Ghost falls back to `progress · π/2`, as in Mac Duo.
    public var tilt: Float
    /// The resting lid angle in degrees (`LidVisualState.referenceAngle`, Ghost's viewer).
    public var referenceAngle: Float
    /// Mac Duo's Perspective, 0...1 (`LidRenderer.perspective`).
    public var perspective: Float
    /// Mac Duo's Shadow, 0...1 (`LidRenderer.shadow`).
    public var shadow: Float

    public init(progress: Float, blur: Float, time: Float, defocus: Float = -1, resolution: SIMD2<Float>,
                sourceSize: SIMD2<Float>, fadeStart: Float = 0, tilt: Float = -1,
                referenceAngle: Float = Float(LidVisualState.defaultReferenceAngle),
                perspective: Float = LidRenderer.perspective, shadow: Float = LidRenderer.shadow) {
        self.progress = progress
        self.blur = blur
        self.time = time
        self.defocus = defocus
        self.resolution = resolution
        self.sourceSize = sourceSize
        self.fadeStart = fadeStart
        self.tilt = tilt
        self.referenceAngle = referenceAngle
        self.perspective = perspective
        self.shadow = shadow
    }
}

public enum LidRenderError: Error, CustomStringConvertible {
    case noMetal
    case shader(String)
    case encode

    public var description: String {
        switch self {
        case .noMetal: return "Metal isn't available"
        case .shader(let message): return "the lid effect shader failed to build: \(message)"
        case .encode: return "the lid effect couldn't be drawn"
        }
    }
}

/// Owns the compiled effect library: one render pipeline per effect (specialised with the
/// function constant `effectIndex`) plus the pyramid downsample kernel, and encodes one frame.
///
/// - `warmUp()` compiles everything on a background task (Metal's asynchronous compile), so the
///   first session finds it ready; `prepare()` waits for it, `prepareNow()` builds synchronously.
/// - Effects not implemented yet use the fade pipeline (logged once each).
/// - **Blur** comes from a mip pyramid, as in Mac Duo: the source is downscaled to at most
///   `maxPyramidDimension` px on the long side (a blit copy when it is already small enough),
///   each level halves the previous with Mac Duo's binomial kernel (see `LidRenderScratch` for
///   why not `generateMipmaps`), and the shader samples a continuous LOD. The pyramid is rebuilt only when the source frame changed and only for
///   effects that read it (`usesPyramid`). It lives in a `LidRenderScratch` owned by the caller.
///
/// - Two effects do more than one full-screen triangle: Pixel Dissolve fills a per-block table
///   with a small compute pass first (`LidDissolve`), and Shatter draws its shards as triangles
///   with its own stages and a blend (`LidShatter`).
///
/// Thread-safe: the pipelines are behind a lock, and `encode` may run on any thread (each caller
/// brings its own scratch).
public final class LidRenderer: @unchecked Sendable {
    public static let pixelFormat: MTLPixelFormat = .bgra8Unorm
    /// The effects with their own shader; the rest fall back to fade.
    public static let implementedEffects: Set<LidEffect> = [
        .duo, .fade, .iris, .tilt, .warp, .hologram, .blinds, .eventHorizon, .tesseractFold, .glassPlane,
        .matrixRain, .pixelDissolve, .melt, .ripple, .shatter, .curtain,
        .ghost, .roll, .shutter, .flex,
    ]
    /// The pyramid's level 0 is at most this many pixels on its long side.
    public static let maxPyramidDimension = 1600
    /// Pyramid levels, as in Mac Duo (1600 px down to about 6 px).
    public static let pyramidLevels = 9
    /// The blur softness used when blur is on: Mac Duo's default Softness.
    public static let blurSoftness: Float = 0.65
    /// Mac Duo's Perspective for Roll, Shutter and Flex: 0.7 matches Mac Duo's own recordings of
    /// them (`--render-lid-frames` against its site videos; Duo keeps the owner's fixed 0.5,
    /// Ghost has `ghostPerspective`).
    public static let perspective: Float = 0.7
    /// Mac Duo's Perspective for Ghost: 1.0 matches Mac Duo's Ghost recording better than the
    /// shared 0.7 (the dock stretches as high as in the video at the 40–50 % peak).
    public static let ghostPerspective: Float = 1.0

    /// The Perspective the uniforms carry for `effect`: `ghostPerspective` for Ghost, otherwise
    /// `perspective` (only the Mac Duo ports read it).
    public static func perspective(for effect: LidEffect) -> Float {
        shaderEffect(for: effect) == .ghost ? ghostPerspective : perspective
    }
    /// Mac Duo's Shadow for Ghost, Roll, Shutter and Flex: 0.6 matches the same recordings
    /// (Duo keeps the owner's fixed 1).
    public static let shadow: Float = 0.6

    public let device: MTLDevice
    public let queue: MTLCommandQueue

    private struct PipelineKey: Hashable {
        var effect: LidEffect
        var format: UInt
    }

    private let lock = NSLock()
    private var library: MTLLibrary?
    private var pipelines: [PipelineKey: MTLRenderPipelineState] = [:]
    private var downsample: MTLComputePipelineState?
    /// Pixel Dissolve's per-frame block table (`LidDissolve`).
    private var dissolveTable: MTLComputePipelineState?
    private var fitPipelines: [UInt: MTLRenderPipelineState] = [:]
    /// When a fit pipeline last failed to build, by pixel format (so a failure isn't retried
    /// every frame).
    private var fitFailures: [UInt: CFTimeInterval] = [:]
    /// Tests: behave as if the fit pipeline couldn't be built.
    var fitPipelineUnavailableForTesting = false
    private var warmUpTask: Task<Void, Never>?
    private var loggedFallbacks: Set<LidEffect> = []

    static let log = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "lid")

    /// The app's one renderer on the system default device, made on first use (nil without
    /// Metal). The wallpaper sessions and the Whole-desktop overlay share it, so the library and
    /// the 20 pipelines are compiled and kept once.
    public static func shared() -> LidRenderer? {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        if let sharedRenderer { return sharedRenderer }
        guard let device = MTLCreateSystemDefaultDevice(), let renderer = try? LidRenderer(device: device) else {
            return nil
        }
        sharedRenderer = renderer
        return renderer
    }

    private static let sharedLock = NSLock()
    private nonisolated(unsafe) static var sharedRenderer: LidRenderer?

    public init(device: MTLDevice) throws {
        guard let queue = device.makeCommandQueue() else { throw LidRenderError.noMetal }
        queue.label = "Tesseract lid"
        self.device = device
        self.queue = queue
    }

    /// The effect whose shader draws `effect`: itself, or fade until it is implemented.
    public static func shaderEffect(for effect: LidEffect) -> LidEffect {
        implementedEffects.contains(effect) ? effect : .fade
    }

    /// Whether `effect` samples the blur pyramid (with this softness).
    public static func usesPyramid(_ effect: LidEffect, blur: Float) -> Bool {
        switch shaderEffect(for: effect) {
        case .duo, .shutter: return blur > 0
        case .tilt, .warp, .eventHorizon, .tesseractFold, .glassPlane, .pixelDissolve, .ripple, .curtain,
             .ghost, .roll, .flex:
            return true
        default: return false
        }
    }

    /// Below this blur (sigma in source pixels) the pyramid isn't built: the shader reads the
    /// sharp source (a LOD of at most 0.1).
    static let minimumPyramidSigma: Float = 0.25

    /// How many pyramid levels this frame can sample (0: none, draw from the source alone).
    /// Duo samples up to the LOD of its largest sigma (at the top of the picture), so only the
    /// levels up to that LOD (plus one, for trilinear filtering) are built; with no defocus it
    /// needs none. Warp, Glass Plane, Ghost, Shutter, Flex, Pixel Dissolve (the cell average),
    /// Ripple and Curtain (their largest minification) work out their largest sigma the same way.
    /// Tilt's, Event Horizon's and Tesseract Fold's sigma depends on the per-pixel minification,
    /// and Roll's edge-on rim reads up to sigma 0.03 at any progress, so they get every level.
    /// Matrix Rain, Melt and Shatter read no pyramid.
    public static func pyramidLevelsNeeded(_ effect: LidEffect, uniforms: LidUniforms, sourceWidth: Int,
                                           sourceHeight: Int) -> Int {
        let p = uniforms.progress
        guard p > 0, p < 1, usesPyramid(effect, blur: uniforms.blur) else { return 0 }
        // As `lid_sample`: the LOD over the source; the pyramid's level 0 may sit `base` levels
        // below it. Levels up to that LOD, plus one for trilinear filtering.
        func levels(sigmaUV: Float) -> Int {
            let sigma = sigmaUV * Float(sourceHeight)
            guard sigma >= minimumPyramidSigma else { return 0 }
            let lod = 0.5 * log2(1 + sigma * sigma * 2.4)
            let longSide = Float(max(sourceWidth, sourceHeight, 1))
            let base = max(0, log2(longSide / min(longSide, Float(maxPyramidDimension))))
            return min(pyramidLevels, max(1, Int((lod - base).rounded(.up)) + 1))
        }
        switch shaderEffect(for: effect) {
        case .duo:
            // As `lid_duo`: sigmaUV = softness · 0.052 · focus · spread, spread ≤ 1.
            let focus = uniforms.defocus >= 0 ? min(uniforms.defocus, 1) : pow(p, 0.7)
            return levels(sigmaUV: min(max(uniforms.blur, 0), 1) * 0.052 * focus)
        case .warp:
            // As `lid_warp`: 0.35 of the spacing of 8 reads, 3/44 p² of the way to the hinge
            // each, longest from a top corner.
            let aspect = uniforms.resolution.x / max(uniforms.resolution.y, 1)
            let farthest = (0.25 * aspect * aspect + 1).squareRoot()
            return levels(sigmaUV: 0.35 * farthest * p * p * 3 / 44)
        case .glassPlane:
            // As `lid_glass_plane`: sigma 16 p reference pixels.
            return levels(sigmaUV: 16 * p / 1912)
        case .pixelDissolve:
            // As `lid_pixel_dissolve`: 0.35 (cell − 1) px, the cell 1 + 47 p reference px.
            return levels(sigmaUV: 0.35 * 47 * p / 1912)
        case .ripple:
            // As `lid_ripple`'s minification blur, which reads `fwidth` (|∂x| + |∂y| per axis):
            // a pixel spans at most 1 + 1.9 p of its own width in the source (times the source's
            // scale over the output). The wave's own slope, 28 p · 0.045 = 1.26 p, isn't the
            // whole bound: the amplitude's ramp near the hinge adds to it and a diagonal pixel
            // footprint sums both axes (a numerical scan peaks near 1 + 1.46 p); 1.9 keeps margin.
            let scale = Float(max(sourceHeight, 1)) / max(uniforms.resolution.y, 1)
            return levels(sigmaUV: 0.5 * max(0, (1 + 1.9 * p) * scale - 1) / Float(max(sourceHeight, 1)))
        case .curtain:
            // As `lid_curtain`: four taps across a pixel squeezed by 1 − p (and up to 1 + 0.6 p
            // more in the pleats), each blurred by 0.5 (minify / 4 − 1) source px.
            let minify = Float(max(sourceWidth, 1)) / max((1 - p) * uniforms.resolution.x, 1e-3) * (1 + 0.6 * p)
            return levels(sigmaUV: 0.5 * max(0, 0.25 * minify - 1) / Float(max(sourceHeight, 1)))
        case .ghost:
            // As `lid_ghost`: softness · 0.045 · focus at the top row (separation 1), or the
            // minification blur 0.5 (rayScale − 1) of the top row, whichever is larger. The
            // viewer distance follows Ghost's own Perspective (`ghostPerspective`, which the
            // uniforms carry for Ghost: `perspective(for:)`).
            let focus = uniforms.defocus >= 0 ? pow(min(uniforms.defocus, 1), 1.25) : p * p
            let perspective = min(max(uniforms.perspective, 0), 1)
            let viewerDistance = 2.6 + (1.6 - 2.6) * perspective
            let reference = min(max(uniforms.referenceAngle, 90), 140) * .pi / 180
            let eyeZ = viewerDistance * sin(reference) - 1.6 * cos(reference)
            let angle = min(max(uniforms.tilt >= 0 ? uniforms.tilt : p * .pi / 2, 0), 85 * .pi / 180)
            let rayScale = eyeZ / (eyeZ - sin(angle))
            let minify = 0.5 * max(0, rayScale - 1) / Float(max(sourceHeight, 1))
            return levels(sigmaUV: max(min(max(uniforms.blur, 0), 1) * 0.045 * focus, minify))
        case .shutter:
            // As `lid_shutter`: softness · 0.014 · j · focus, j up to 3 (the back panel).
            let focus = uniforms.defocus >= 0 ? uniforms.defocus : p
            return levels(sigmaUV: min(max(uniforms.blur, 0), 1) * 0.042 * focus)
        case .flex:
            // As `lid_flex`: min(0.45 / (lean · height), 0.02) with lean ≥ 0.02, plus softness ·
            // focus · (0.012 + 0.030 + 0.014) at most.
            let focus = uniforms.defocus >= 0 ? uniforms.defocus : p
            let base = min(0.45 / (0.02 * Float(max(sourceHeight, 1))), 0.02)
            return levels(sigmaUV: base + min(max(uniforms.blur, 0), 1) * 0.056 * focus)
        default:
            return pyramidLevels
        }
    }

    // MARK: - Compiling

    /// Every implemented effect's pipeline (for `pixelFormat`) and the downsample kernel.
    public var isPrepared: Bool {
        lock.lock()
        defer { lock.unlock() }
        return downsample != nil && dissolveTable != nil && Self.implementedEffects.allSatisfy {
            pipelines[PipelineKey(effect: $0, format: Self.pixelFormat.rawValue)] != nil
        }
    }

    /// Compiles the library and builds every pipeline on a background task. Does nothing if
    /// everything is built or a warm-up is running.
    public func warmUp() {
        lock.lock()
        defer { lock.unlock() }
        guard warmUpTask == nil, downsample == nil else { return }
        let device = self.device
        warmUpTask = Task.detached(priority: .utility) { [weak self] in
            do {
                let library = try await device.makeLibrary(source: LidShaders.source, options: nil)
                var built: [PipelineKey: MTLRenderPipelineState] = [:]
                for effect in Self.implementedEffects {
                    let descriptor = try await Self.pipelineDescriptor(library, effect: effect, format: Self.pixelFormat)
                    built[PipelineKey(effect: effect, format: Self.pixelFormat.rawValue)] =
                        try await device.makeRenderPipelineState(descriptor: descriptor)
                }
                let (downsampleFunction, dissolveFunction) = try Self.kernelFunctions(library)
                let kernel = try await device.makeComputePipelineState(function: downsampleFunction)
                let dissolve = try await device.makeComputePipelineState(function: dissolveFunction)
                self?.install(library: library, pipelines: built, downsample: kernel, dissolve: dissolve)
                // The source fitter's pipeline, so a turned video's first frame doesn't compile it
                // on the clock thread. Not fatal: `fitPipelineState` retries lazily, and the
                // fitter falls back to the unturned picture.
                if let fit = library.makeFunction(name: LidShaders.fitFunction) {
                    do {
                        let pipeline = try await device.makeRenderPipelineState(
                            descriptor: Self.pipelineDescriptor(library, fragment: fit, format: Self.pixelFormat))
                        self?.installFit(pipeline, format: Self.pixelFormat)
                    } catch {
                        Self.log.error("lid fit pipeline warm-up failed: \(String(describing: error), privacy: .public)")
                    }
                }
            } catch {
                Self.log.error("lid shader warm-up failed: \(String(describing: error), privacy: .public)")
            }
            self?.finishWarmUp()
        }
    }

    /// Waits for a running warm-up, then builds whatever is still missing synchronously.
    public func prepare() async throws {
        if let task = runningWarmUp() { await task.value }
        try prepareNow()
    }

    private func runningWarmUp() -> Task<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        return warmUpTask
    }

    /// Builds the library, the implemented effects' pipelines and the kernel synchronously, if
    /// not built yet. The compile runs outside the lock.
    public func prepareNow() throws {
        if isPrepared { return }
        do {
            lock.lock()
            let existing = library
            lock.unlock()
            let library = try existing ?? device.makeLibrary(source: LidShaders.source, options: nil)
            var built: [PipelineKey: MTLRenderPipelineState] = [:]
            for effect in Self.implementedEffects {
                let descriptor = try Self.pipelineDescriptor(library, effect: effect, format: Self.pixelFormat)
                built[PipelineKey(effect: effect, format: Self.pixelFormat.rawValue)] =
                    try device.makeRenderPipelineState(descriptor: descriptor)
            }
            let (downsampleFunction, dissolveFunction) = try Self.kernelFunctions(library)
            let kernel = try device.makeComputePipelineState(function: downsampleFunction)
            let dissolve = try device.makeComputePipelineState(function: dissolveFunction)
            install(library: library, pipelines: built, downsample: kernel, dissolve: dissolve)
        } catch let error as LidRenderError {
            throw error
        } catch {
            throw LidRenderError.shader(String(describing: error))
        }
    }

    /// The pipeline that draws `effect` into `pixelFormat` targets (fade's for unimplemented
    /// effects). Pipelines for other formats than `pixelFormat` (offscreen tests) are built on
    /// first use. Nil until the library is compiled.
    public func pipelineState(for effect: LidEffect, pixelFormat: MTLPixelFormat) -> MTLRenderPipelineState? {
        let shaderEffect = Self.shaderEffect(for: effect)
        let key = PipelineKey(effect: shaderEffect, format: pixelFormat.rawValue)
        lock.lock()
        if shaderEffect != effect, !loggedFallbacks.contains(effect) {
            loggedFallbacks.insert(effect)
            Self.log.log("lid effect \(effect.name, privacy: .public) isn't implemented yet; drawing fade")
        }
        if let pipeline = pipelines[key] {
            lock.unlock()
            return pipeline
        }
        let library = self.library
        lock.unlock()
        guard let library,
              let descriptor = try? Self.pipelineDescriptor(library, effect: shaderEffect, format: pixelFormat),
              let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            return nil
        }
        lock.lock()
        pipelines[key] = pipeline
        lock.unlock()
        return pipeline
    }

    private func install(library: MTLLibrary, pipelines built: [PipelineKey: MTLRenderPipelineState],
                         downsample kernel: MTLComputePipelineState, dissolve: MTLComputePipelineState) {
        lock.lock()
        if self.library == nil { self.library = library }
        for (key, pipeline) in built where pipelines[key] == nil { pipelines[key] = pipeline }
        if downsample == nil { downsample = kernel }
        if dissolveTable == nil { dissolveTable = dissolve }
        lock.unlock()
    }

    /// The pyramid downsample and Pixel Dissolve table kernels.
    private static func kernelFunctions(_ library: MTLLibrary) throws -> (MTLFunction, MTLFunction) {
        guard let downsample = library.makeFunction(name: LidShaders.downsampleFunction) else {
            throw LidRenderError.shader("no \(LidShaders.downsampleFunction)")
        }
        guard let dissolve = library.makeFunction(name: LidShaders.dissolveTableFunction) else {
            throw LidRenderError.shader("no \(LidShaders.dissolveTableFunction)")
        }
        return (downsample, dissolve)
    }

    private func installFit(_ pipeline: MTLRenderPipelineState, format: MTLPixelFormat) {
        lock.lock()
        if fitPipelines[format.rawValue] == nil { fitPipelines[format.rawValue] = pipeline }
        lock.unlock()
    }

    /// Whether the source fitter's pipeline for `pixelFormat` is built (tests).
    func hasFitPipeline(pixelFormat: MTLPixelFormat) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return fitPipelines[pixelFormat.rawValue] != nil
    }

    private func finishWarmUp() {
        lock.lock()
        warmUpTask = nil
        lock.unlock()
    }

    private static func constants(_ effect: LidEffect) -> MTLFunctionConstantValues {
        let values = MTLFunctionConstantValues()
        var index = UInt32(effect.rawValue)
        values.setConstantValue(&index, type: .uint, index: LidShaders.effectIndexConstant)
        return values
    }

    private static func pipelineDescriptor(_ library: MTLLibrary, effect: LidEffect,
                                           format: MTLPixelFormat) async throws -> MTLRenderPipelineDescriptor {
        if effect == .shatter { return try shatterDescriptor(library, format: format) }
        let function = try await library.makeFunction(name: LidShaders.fragmentFunction, constantValues: constants(effect))
        return pipelineDescriptor(library, fragment: function, format: format)
    }

    /// `effect`'s pipeline: `lid_fragment` specialised for it, or Shatter's own stages.
    private static func pipelineDescriptor(_ library: MTLLibrary, effect: LidEffect,
                                           format: MTLPixelFormat) throws -> MTLRenderPipelineDescriptor {
        if effect == .shatter { return try shatterDescriptor(library, format: format) }
        let function = try library.makeFunction(name: LidShaders.fragmentFunction, constantValues: constants(effect))
        return pipelineDescriptor(library, fragment: function, format: format)
    }

    /// Shatter's shards: drawn back to front, each premultiplied with its coverage as alpha over
    /// what is behind it; the target's alpha (the fade-in's, from the clear) is kept.
    private static func shatterDescriptor(_ library: MTLLibrary, format: MTLPixelFormat) throws
        -> MTLRenderPipelineDescriptor {
        guard let vertex = library.makeFunction(name: LidShaders.shatterVertexFunction),
              let fragment = library.makeFunction(name: LidShaders.shatterFragmentFunction) else {
            throw LidRenderError.shader("no \(LidShaders.shatterVertexFunction)")
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Tesseract lid shatter"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = format
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .zero
        attachment.destinationAlphaBlendFactor = .one
        return descriptor
    }

    private static func pipelineDescriptor(_ library: MTLLibrary, fragment: MTLFunction,
                                           format: MTLPixelFormat) -> MTLRenderPipelineDescriptor {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Tesseract lid"
        descriptor.vertexFunction = library.makeFunction(name: LidShaders.vertexFunction)
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = format
        return descriptor
    }

    /// The pipeline that turns and scales a source picture into a canvas of `pixelFormat`
    /// (`LidShaders.fitFunction`): built by the warm-up for `pixelFormat`, otherwise on first use
    /// (only turned or non-square-pixel sources need it). Nil until the library is compiled, or
    /// when the build failed (then it is retried at most once a second, and the fitter draws the
    /// picture unturned meanwhile).
    func fitPipelineState(pixelFormat: MTLPixelFormat) -> MTLRenderPipelineState? {
        lock.lock()
        if fitPipelineUnavailableForTesting {
            lock.unlock()
            return nil
        }
        if let pipeline = fitPipelines[pixelFormat.rawValue] {
            lock.unlock()
            return pipeline
        }
        if let failed = fitFailures[pixelFormat.rawValue], CACurrentMediaTime() - failed < 1 {
            lock.unlock()
            return nil
        }
        let library = self.library
        lock.unlock()
        guard let library else { return nil }
        guard let function = library.makeFunction(name: LidShaders.fitFunction),
              let pipeline = try? device.makeRenderPipelineState(
                descriptor: Self.pipelineDescriptor(library, fragment: function, format: pixelFormat)) else {
            lock.lock()
            if fitFailures[pixelFormat.rawValue] == nil {
                Self.log.error("lid fit pipeline failed to build; drawing turned sources unturned")
            }
            fitFailures[pixelFormat.rawValue] = CACurrentMediaTime()
            lock.unlock()
            return nil
        }
        lock.lock()
        fitPipelines[pixelFormat.rawValue] = pipeline
        lock.unlock()
        return pipeline
    }

    // MARK: - Drawing

    /// Encodes one frame of `effect` from `source` into `target` (a full overwrite). Builds the
    /// blur pyramid first when the effect reads it and the source changed (or it has none yet).
    /// Returns false, encoding nothing, when the pipeline isn't built.
    @discardableResult
    public func encode(into commandBuffer: MTLCommandBuffer, source: MTLTexture, sourceChanged: Bool,
                       target: MTLTexture, effect: LidEffect, uniforms: LidUniforms,
                       scratch: LidRenderScratch) -> Bool {
        guard let pipeline = pipelineState(for: effect, pixelFormat: target.pixelFormat) else { return false }
        if sourceChanged { scratch.markStale() }
        var pyramid = source
        let levels = max(Self.pyramidLevelsNeeded(effect, uniforms: uniforms, sourceWidth: source.width,
                                                  sourceHeight: source.height), scratch.minimumLevels)
        if levels > 0 {
            lock.lock()
            let kernel = downsample
            lock.unlock()
            if let kernel, let built = scratch.pyramid(for: source, levels: levels, commandBuffer: commandBuffer,
                                                       device: device, downsample: kernel) {
                pyramid = built
            }
        }
        let shaderEffect = Self.shaderEffect(for: effect)
        if shaderEffect == .shatter {
            return encodeShatter(into: commandBuffer, source: source, target: target, pipeline: pipeline,
                                 uniforms: uniforms, scratch: scratch)
        }
        // Pixel Dissolve's block table for this frame, before the pass that reads it.
        var table: MTLBuffer?
        if shaderEffect == .pixelDissolve {
            lock.lock()
            let kernel = dissolveTable
            lock.unlock()
            let grid = LidDissolve.grid(resolution: uniforms.resolution, progress: uniforms.progress)
            guard let kernel, let buffer = scratch.dissolveTable(length: grid.tableLength, device: device),
                  LidDissolve.encodeTable(grid, into: buffer, commandBuffer: commandBuffer, kernel: kernel) else {
                return false
            }
            LidDissolve.write(grid, into: scratch.foldWords)
            table = buffer
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var shaderUniforms = uniforms
        encoder.label = "Tesseract lid \(effect.name)"
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        encoder.setFragmentTexture(pyramid, index: 1)
        encoder.setFragmentBytes(&shaderUniforms, length: MemoryLayout<LidUniforms>.stride, index: 0)
        // Tesseract Fold's wireframe, projected here once per frame into the scratch's fixed
        // buffer (no allocation), or Pixel Dissolve's grid in the same buffer; other
        // effects never read it, but it is bound for every pipeline since they share a
        // signature, with a fold count of 0. `setFragmentBytes` copies it.
        switch shaderEffect {
        case .pixelDissolve:
            break   // the grid, written with the table
        case .tesseractFold:
            LidTesseract.write(progress: uniforms.progress, time: uniforms.time, resolution: uniforms.resolution,
                               into: scratch.foldWords)
        default:
            scratch.foldWords[1] = .zero
        }
        encoder.setFragmentBytes(scratch.foldWords, length: LidTesseract.bufferLength, index: 1)
        // Pixel Dissolve's table; the other effects never read `buffer(2)`, but a buffer is bound
        // for every pipeline since they share a signature.
        if let placeholder = table ?? scratch.placeholderBuffer(device: device) {
            encoder.setFragmentBuffer(placeholder, offset: 0, index: 2)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }

    /// Shatter: clears to black with the fade-in's alpha (transparent at p = 0), then draws the
    /// shards (`LidShatter.geometry`, cached per size in the scratch) back to front.
    private func encodeShatter(into commandBuffer: MTLCommandBuffer, source: MTLTexture, target: MTLTexture,
                               pipeline: MTLRenderPipelineState, uniforms: LidUniforms,
                               scratch: LidRenderScratch) -> Bool {
        let p = uniforms.progress
        let drawing = p > 0
        let alpha = drawing ? Self.smoothstep(uniforms.fadeStart, uniforms.fadeStart + 0.05, min(p, 1)) : 0
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: Double(alpha))
        pass.colorAttachments[0].storeAction = .store
        let corners = drawing ? scratch.shatterCorners(resolution: uniforms.resolution, device: device) : nil
        if drawing, corners == nil { return false }
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.label = "Tesseract lid shatter"
        if let corners {
            var shaderUniforms = uniforms
            LidShatter.write(progress: p, resolution: uniforms.resolution, into: scratch.foldWords)
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(corners.buffer, offset: 0, index: 0)
            encoder.setVertexBytes(&shaderUniforms, length: MemoryLayout<LidUniforms>.stride, index: 1)
            encoder.setVertexBytes(scratch.foldWords, length: LidShatter.bufferLength, index: 2)
            encoder.setFragmentBytes(&shaderUniforms, length: MemoryLayout<LidUniforms>.stride, index: 0)
            encoder.setFragmentTexture(source, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: corners.count)
        }
        encoder.endEncoding()
        return true
    }

    /// As the shader's `smoothstep`.
    static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Renders one frame offscreen and waits for it (tests, `--render-lid-frames`). The result is
    /// CPU-readable. `blur` uses `blurSoftness`; `defocus` nil means the shader's `pow(p, 0.7)`
    /// (each Mac Duo port has its own fallback), `tilt` nil Ghost's `p · π/2`.
    public func renderOffscreen(source: MTLTexture, effect: LidEffect, progress: Double, blur: Bool,
                                defocus: Double? = nil, tilt: Double? = nil,
                                referenceAngle: Double = LidVisualState.defaultReferenceAngle,
                                time: Float = 0, fadeStart: Float = 0, width: Int,
                                height: Int, pixelFormat: MTLPixelFormat = LidRenderer.pixelFormat,
                                scratch: LidRenderScratch? = nil) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let target = device.makeTexture(descriptor: descriptor),
              let commandBuffer = queue.makeCommandBuffer() else { throw LidRenderError.encode }
        let uniforms = LidUniforms(progress: Float(min(max(progress, 0), 1)), blur: blur ? Self.blurSoftness : 0,
                                   time: time, defocus: defocus.map { Float(min(max($0, 0), 1)) } ?? -1,
                                   resolution: SIMD2(Float(width), Float(height)),
                                   sourceSize: SIMD2(Float(source.width), Float(source.height)),
                                   fadeStart: fadeStart, tilt: tilt.map { Float(max($0, 0)) } ?? -1,
                                   referenceAngle: Float(referenceAngle), perspective: Self.perspective(for: effect))
        guard encode(into: commandBuffer, source: source, sourceChanged: true, target: target, effect: effect,
                     uniforms: uniforms, scratch: scratch ?? LidRenderScratch()) else { throw LidRenderError.encode }
        if target.storageMode == .managed, let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.synchronize(resource: target)
            blit.endEncoding()
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error { throw LidRenderError.shader(String(describing: error)) }
        return target
    }

    // MARK: - Reflection (tests)

    /// The fragment stage's `LidUniforms` members and their offsets, as the compiler laid them out.
    func reflectedUniformMembers() throws -> [String: Int] {
        guard let type = try reflectedUniformType() else { return [:] }
        return Dictionary(uniqueKeysWithValues: type.members.map { ($0.name, $0.offset) })
    }

    func reflectedUniformSize() throws -> Int {
        try reflectedUniformBinding()?.bufferDataSize ?? 0
    }

    /// The size of the fragment stage's `LidFold` (buffer 1), as the compiler laid it out.
    func reflectedFoldSize() throws -> Int {
        try reflectedUniformBinding(index: 1, effect: .tesseractFold)?.bufferDataSize ?? 0
    }

    private func reflectedUniformType() throws -> MTLStructType? {
        try reflectedUniformBinding()?.bufferStructType
    }

    private func reflectedUniformBinding(index: Int = 0, effect: LidEffect = .duo) throws -> MTLBufferBinding? {
        try prepareNow()
        lock.lock()
        let library = self.library
        lock.unlock()
        guard let library else { return nil }
        let function = try library.makeFunction(name: LidShaders.fragmentFunction, constantValues: Self.constants(effect))
        var reflection: MTLRenderPipelineReflection?
        _ = try device.makeRenderPipelineState(
            descriptor: Self.pipelineDescriptor(library, fragment: function, format: Self.pixelFormat),
            options: [.bindingInfo, .bufferTypeInfo], reflection: &reflection)
        return reflection?.fragmentBindings.compactMap { $0 as? MTLBufferBinding }.first { $0.index == index }
    }
}

/// Per-caller GPU scratch: the blur pyramid, Tesseract Fold's wireframe buffer (shared with
/// Shatter's shards and Pixel Dissolve's grid), Pixel Dissolve's table and Shatter's triangles.
/// Not thread-safe; one per surface (or per offscreen render). `release()` drops it.
///
/// The pyramid follows Mac Duo's `prepareBlur`: level 0 is the source (here downscaled to at most
/// `LidRenderer.maxPyramidDimension` px), and each further level halves the one above with
/// `lid_downsample`'s binomial filter. Measured against a blit `generateMipmaps` (a 2×2 box), the
/// box levels show blocky, doubled edges once bilinear sampling magnifies them; the binomial
/// levels blur smoothly, as in Mac Duo's recording, for a few extra tiny dispatches.
public final class LidRenderScratch {
    private var pyramid: MTLTexture?
    private var levels: [MTLTexture] = []
    /// Views of the first n levels, by n (a sampler can't read past what was built).
    private var prefixes: [Int: MTLTexture] = [:]
    /// Halvings of a large source on the way to level 0 (see `pyramid(for:)`).
    private var reductions: [MTLTexture] = []
    private var stale = true
    /// Levels built from the current source (0 when stale).
    private(set) var builtLevels = 0
    /// Tests: build at least this many levels whatever the frame needs (the tie test between
    /// `LidRenderer.pyramidLevelsNeeded` and the shaders renders with every level as reference).
    var minimumLevels = 0
    /// Levels encoded so far (tests and diagnostics).
    public private(set) var levelsEncoded = 0
    /// Level-0 builds (a copy or downscale of the source) so far, out of `levelsEncoded`.
    public private(set) var levelZeroEncodes = 0
    /// Tesseract Fold's `LidFold` for the frame being encoded (`LidTesseract.wordCount` words),
    /// allocated once with the scratch and rewritten in place each frame.
    /// Shatter's `LidShards` (`LidShatter.wordCount` words) shares it.
    let foldWords: UnsafeMutablePointer<SIMD4<Float>>
    static let foldWordCount = max(LidTesseract.wordCount, LidShatter.wordCount)

    public init() {
        foldWords = .allocate(capacity: Self.foldWordCount)
        foldWords.initialize(repeating: .zero, count: Self.foldWordCount)
    }

    deinit {
        foldWords.deinitialize(count: Self.foldWordCount)
        foldWords.deallocate()
    }

    /// Pixel Dissolve's block table (`LidDissolve`), grown as needed, and a tiny buffer bound in
    /// its place for the other effects.
    private var dissolveBuffer: MTLBuffer?
    private var placeholder: MTLBuffer?

    func dissolveTable(length: Int, device: MTLDevice) -> MTLBuffer? {
        if let dissolveBuffer, dissolveBuffer.length >= length { return dissolveBuffer }
        dissolveBuffer = device.makeBuffer(length: max(length, 16), options: .storageModePrivate)
        dissolveBuffer?.label = "Tesseract lid dissolve table"
        return dissolveBuffer
    }

    /// Shatter's shard triangles for one size (`LidShatter.geometry`), made once per size.
    private var shatter: (resolution: SIMD2<Float>, buffer: MTLBuffer, count: Int)?

    func shatterCorners(resolution: SIMD2<Float>, device: MTLDevice) -> (buffer: MTLBuffer, count: Int)? {
        if let shatter, shatter.resolution == resolution { return (shatter.buffer, shatter.count) }
        let corners = LidShatter.geometry(resolution: resolution)
        guard !corners.isEmpty, let buffer = corners.withUnsafeBytes({
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }) else { return nil }
        buffer.label = "Tesseract lid shatter shards"
        shatter = (resolution, buffer, corners.count)
        return (buffer, corners.count)
    }

    func placeholderBuffer(device: MTLDevice) -> MTLBuffer? {
        if placeholder == nil { placeholder = device.makeBuffer(length: 16, options: .storageModePrivate) }
        return placeholder
    }

    func markStale() { stale = true }

    /// The sizes of the halvings before level 0, from the last build (tests).
    var reductionSizes: [MTLSize] { reductions.map { MTLSize(width: $0.width, height: $0.height, depth: 1) } }
    var pyramidSize: MTLSize? { pyramid.map { MTLSize(width: $0.width, height: $0.height, depth: 1) } }

    public func release() {
        dissolveBuffer = nil
        placeholder = nil
        shatter = nil
        pyramid = nil
        levels = []
        prefixes = [:]
        reductions = []
        stale = true
        builtLevels = 0
    }

    /// The first `wanted` levels of the pyramid for `source`, as a texture whose mip count is
    /// that many. Levels are (re)built (encoded into `commandBuffer`) only when stale, resized, or
    /// not built yet; levels past `wanted` are left alone until a frame needs them.
    func pyramid(for source: MTLTexture, levels wanted: Int, commandBuffer: MTLCommandBuffer, device: MTLDevice,
                 downsample: MTLComputePipelineState) -> MTLTexture? {
        let longSide = max(source.width, source.height)
        let scale = min(1, Double(LidRenderer.maxPyramidDimension) / Double(max(longSide, 1)))
        let width = max(1, Int((Double(source.width) * scale).rounded()))
        let height = max(1, Int((Double(source.height) * scale).rounded()))
        let format = source.pixelFormat
        if let pyramid, pyramid.width == width, pyramid.height == height, pyramid.pixelFormat == format {
            if stale { builtLevels = 0 }
        } else {
            builtLevels = 0
            prefixes = [:]
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width,
                                                                      height: height, mipmapped: true)
            descriptor.mipmapLevelCount = min(LidRenderer.pyramidLevels, descriptor.mipmapLevelCount)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
            texture.label = "Tesseract lid pyramid"
            var views: [MTLTexture] = []
            for level in 0..<texture.mipmapLevelCount {
                guard let view = texture.makeTextureView(pixelFormat: format, textureType: .type2D,
                                                         levels: level..<(level + 1), slices: 0..<1) else { return nil }
                views.append(view)
            }
            pyramid = texture
            levels = views
        }
        guard let pyramid, let first = levels.first else { return nil }
        let count = min(max(wanted, 1), levels.count)
        stale = false
        guard builtLevels < count else { return prefix(count, of: pyramid) }
        // Every halving goes into one serial compute encoder, a texture barrier between them:
        // each pass reads what the one before wrote, without an encoder per level (the small
        // levels cost more in encoder overhead than in work).
        let passes = DownsamplePasses(commandBuffer: commandBuffer, kernel: downsample)
        defer { passes.end() }
        if builtLevels == 0 {
            guard encodeLevelZero(from: source, into: pyramid, first: first, width: width, height: height,
                                  passes: passes, device: device) else {
                stale = true
                return nil
            }
            builtLevels = 1
            levelsEncoded += 1
            levelZeroEncodes += 1
        }
        for level in builtLevels..<count {
            guard passes.downsample(from: levels[level - 1], to: levels[level]) else {
                stale = true
                return nil
            }
            levelsEncoded += 1
        }
        builtLevels = count
        return prefix(count, of: pyramid)
    }

    /// The pyramid's first `count` levels (the whole texture when that is all of them).
    private func prefix(_ count: Int, of pyramid: MTLTexture) -> MTLTexture? {
        if count >= pyramid.mipmapLevelCount { return pyramid }
        if let view = prefixes[count] { return view }
        let view = pyramid.makeTextureView(pixelFormat: pyramid.pixelFormat, textureType: .type2D,
                                           levels: 0..<count, slices: 0..<1)
        prefixes[count] = view
        return view
    }

    private func encodeLevelZero(from source: MTLTexture, into pyramid: MTLTexture, first: MTLTexture,
                                 width: Int, height: Int, passes: DownsamplePasses, device: MTLDevice) -> Bool {
        if width == source.width, height == source.height {
            // First in the command buffer's pyramid work: no compute encoder is open yet.
            guard let blit = passes.commandBuffer.makeBlitCommandEncoder() else { return false }
            blit.copy(from: source, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                      sourceSize: MTLSize(width: width, height: height, depth: 1),
                      to: pyramid, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
            blit.endEncoding()
            return true
        }
        // The binomial kernel is made for halving: from a source more than twice level 0's
        // size, halve first so every pass reads at most 2 texels per output texel.
        var current = source
        for reduction in reductions(from: source, toward: first, device: device) {
            guard passes.downsample(from: current, to: reduction) else { return false }
            current = reduction
        }
        return passes.downsample(from: current, to: first)
    }

    /// Successive halvings of `source`, stopping once the step to `target` is at most 2× (cached
    /// while the sizes stay the same). Empty when `source` is at most twice `target`.
    private func reductions(from source: MTLTexture, toward target: MTLTexture, device: MTLDevice) -> [MTLTexture] {
        var sizes: [(Int, Int)] = []
        var width = source.width, height = source.height
        while width > 2 * target.width || height > 2 * target.height {
            width = max(1, (width + 1) / 2)
            height = max(1, (height + 1) / 2)
            sizes.append((width, height))
        }
        let matches = reductions.count == sizes.count
            && zip(reductions, sizes).allSatisfy { $0.width == $1.0 && $0.height == $1.1 && $0.pixelFormat == source.pixelFormat }
        if !matches {
            reductions = sizes.compactMap { size in
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: source.pixelFormat,
                                                                          width: size.0, height: size.1, mipmapped: false)
                descriptor.usage = [.shaderRead, .shaderWrite]
                descriptor.storageMode = .private
                return device.makeTexture(descriptor: descriptor)
            }
            if reductions.count != sizes.count { reductions = [] }
        }
        return reductions
    }

}

/// The pyramid's halvings for one frame, in one serial compute encoder (made on the first pass).
private final class DownsamplePasses {
    let commandBuffer: MTLCommandBuffer
    private let kernel: MTLComputePipelineState
    private var encoder: MTLComputeCommandEncoder?

    init(commandBuffer: MTLCommandBuffer, kernel: MTLComputePipelineState) {
        self.commandBuffer = commandBuffer
        self.kernel = kernel
    }

    /// Halves `source` into `target` (`lid_downsample`), after everything encoded before it.
    func downsample(from source: MTLTexture, to target: MTLTexture) -> Bool {
        if let encoder {
            encoder.memoryBarrier(scope: .textures)
        } else {
            guard let made = commandBuffer.makeComputeCommandEncoder() else { return false }
            made.label = "Tesseract lid pyramid"
            made.setComputePipelineState(kernel)
            encoder = made
        }
        guard let encoder else { return false }
        encoder.setTexture(source, index: 0)
        encoder.setTexture(target, index: 1)
        encoder.dispatchThreads(MTLSize(width: target.width, height: target.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        return true
    }

    func end() {
        encoder?.endEncoding()
        encoder = nil
    }
}
