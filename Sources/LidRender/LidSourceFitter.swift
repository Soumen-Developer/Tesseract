import Metal

/// Gives a surface's frame the picture the screen shows under it, with the surface's aspect
/// ratio, before it is drawn:
///
/// - The picture is first taken as shown: turned by the frame's display transform (a portrait
///   phone video's buffers are stored landscape) and scaled for non-square pixels
///   (`LidSourceGeometry`), as `AVPlayerLayer` shows it.
/// - Then, per `LidSourceGravity`, the overflow of an aspect-fill picture is cropped off equally
///   on both sides, and an aspect-fit picture gets black bars.
///
/// A plain picture (no turn, square pixels) is one blit copy into a canvas (cleared to opaque
/// black once, when it is made); a turned or non-square-pixel one is one small render pass
/// (`LidShaders.fitFunction`, a blit can't turn). Either is done only when the frame's identity,
/// geometry or the sizes change. A plain source that already has the surface's aspect (within a
/// pixel), or `.stretch`, is used as it is, with no copy.
///
/// The effects then see a picture that matches what lies under the surface at rest (the player
/// layer's gravity), so the fade-in blends like with like. Clock thread only (one per surface
/// session).
final class LidSourceFitter {
    /// What to copy where: the canvas size, the region of the (shown) picture and where it lands
    /// in the canvas.
    struct Plan {
        var canvasWidth: Int
        var canvasHeight: Int
        var sourceOrigin: MTLOrigin
        var copySize: MTLSize
        var destinationOrigin: MTLOrigin
    }

    private struct Key: Equatable {
        var identity: UInt64
        var source: ObjectIdentifier
        var width: Int
        var height: Int
        var gravity: LidSourceGravity
        var geometry: LidSourceGeometry
    }

    private var canvas: MTLTexture?
    private var fitted: Key?
    /// The canvas's area outside the picture is opaque black (false once a render pass drew it all).
    private var barsBlack = false

    /// The picture's size as shown: non-square pixels scaled up to square ones (never down, so no
    /// detail is lost), then turned by the display transform (the bounding box of the result).
    static func displaySize(width: Int, height: Int, geometry: LidSourceGeometry) -> (width: Int, height: Int) {
        let (w, h) = scaledSize(width: width, height: height, geometry: geometry)
        let shownWidth = abs(geometry.a) * w + abs(geometry.c) * h
        let shownHeight = abs(geometry.b) * w + abs(geometry.d) * h
        return (max(1, Int(shownWidth.rounded())), max(1, Int(shownHeight.rounded())))
    }

    /// The stored size with the pixel aspect applied (in display pixels, before the turn).
    private static func scaledSize(width: Int, height: Int, geometry: LidSourceGeometry) -> (Double, Double) {
        let aspect = geometry.pixelAspect
        return (Double(width) * max(aspect, 1), Double(height) * max(1 / aspect, 1))
    }

    /// `plan(sourceWidth:sourceHeight:targetWidth:targetHeight:gravity:)` for the picture as
    /// shown (`displaySize`).
    static func plan(sourceWidth: Int, sourceHeight: Int, geometry: LidSourceGeometry, targetWidth: Int,
                     targetHeight: Int, gravity: LidSourceGravity) -> Plan? {
        let shown = displaySize(width: sourceWidth, height: sourceHeight, geometry: geometry)
        return plan(sourceWidth: shown.width, sourceHeight: shown.height, targetWidth: targetWidth,
                    targetHeight: targetHeight, gravity: gravity)
    }

    /// Nil when the picture is drawn as it is (stretch, or the aspect ratios agree within a pixel).
    static func plan(sourceWidth: Int, sourceHeight: Int, targetWidth: Int, targetHeight: Int,
                     gravity: LidSourceGravity) -> Plan? {
        guard gravity != .stretch, sourceWidth > 0, sourceHeight > 0, targetWidth > 0, targetHeight > 0 else {
            return nil
        }
        let aspect = Double(targetWidth) / Double(targetHeight)
        let wider = Double(sourceWidth) / Double(sourceHeight) > aspect
        switch gravity {
        case .stretch:
            return nil
        case .aspectFill:
            if wider {
                let width = min(sourceWidth, max(1, Int((Double(sourceHeight) * aspect).rounded())))
                guard sourceWidth - width > 1 else { return nil }
                return Plan(canvasWidth: width, canvasHeight: sourceHeight,
                            sourceOrigin: MTLOrigin(x: (sourceWidth - width) / 2, y: 0, z: 0),
                            copySize: MTLSize(width: width, height: sourceHeight, depth: 1),
                            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            }
            let height = min(sourceHeight, max(1, Int((Double(sourceWidth) / aspect).rounded())))
            guard sourceHeight - height > 1 else { return nil }
            return Plan(canvasWidth: sourceWidth, canvasHeight: height,
                        sourceOrigin: MTLOrigin(x: 0, y: (sourceHeight - height) / 2, z: 0),
                        copySize: MTLSize(width: sourceWidth, height: height, depth: 1),
                        destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        case .aspectFit:
            if wider {
                let height = max(sourceHeight, Int((Double(sourceWidth) / aspect).rounded()))
                guard height - sourceHeight > 1 else { return nil }
                return Plan(canvasWidth: sourceWidth, canvasHeight: height,
                            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                            copySize: MTLSize(width: sourceWidth, height: sourceHeight, depth: 1),
                            destinationOrigin: MTLOrigin(x: 0, y: (height - sourceHeight) / 2, z: 0))
            }
            let width = max(sourceWidth, Int((Double(sourceHeight) * aspect).rounded()))
            guard width - sourceWidth > 1 else { return nil }
            return Plan(canvasWidth: width, canvasHeight: sourceHeight,
                        sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                        copySize: MTLSize(width: sourceWidth, height: sourceHeight, depth: 1),
                        destinationOrigin: MTLOrigin(x: (width - sourceWidth) / 2, y: 0, z: 0))
        }
    }

    /// The texture to draw for `frame` on a `targetWidth` × `targetHeight` surface: the frame's
    /// own texture, or the canvas (its copy or render pass encoded into `commandBuffer` when the
    /// picture is new). Nil if the canvas couldn't be made or the work couldn't be encoded.
    /// A turned picture whose fit pipeline can't be built (`LidRenderer.fitPipelineState`) is
    /// drawn as stored, unturned, rather than not at all.
    func texture(for frame: LidSourceFrame, targetWidth: Int, targetHeight: Int,
                 commandBuffer: MTLCommandBuffer, renderer: LidRenderer) -> MTLTexture? {
        let source = frame.texture
        var geometry = frame.geometry
        var fitPipeline: MTLRenderPipelineState?
        if !geometry.isIdentity {
            fitPipeline = renderer.fitPipelineState(pixelFormat: source.pixelFormat)
            if fitPipeline == nil { geometry = .identity }
        }
        let turned = !geometry.isIdentity
        let shown = Self.displaySize(width: source.width, height: source.height, geometry: geometry)
        let plan = Self.plan(sourceWidth: shown.width, sourceHeight: shown.height, targetWidth: targetWidth,
                             targetHeight: targetHeight, gravity: frame.gravity)
        guard plan != nil || turned else { return source }
        let canvasWidth = plan?.canvasWidth ?? shown.width
        let canvasHeight = plan?.canvasHeight ?? shown.height
        let key = Key(identity: frame.identity, source: ObjectIdentifier(source), width: targetWidth,
                      height: targetHeight, gravity: frame.gravity, geometry: geometry)
        if let canvas, fitted == key, canvas.width == canvasWidth, canvas.height == canvasHeight {
            return canvas
        }
        fitted = nil
        guard let target = canvasTexture(width: canvasWidth, height: canvasHeight, format: source.pixelFormat,
                                         clear: !turned, commandBuffer: commandBuffer) else { return nil }
        if turned, let pipeline = fitPipeline {
            let (storedWidth, storedHeight) = Self.scaledSize(width: source.width, height: source.height,
                                                              geometry: geometry)
            let det = geometry.a * geometry.d - geometry.b * geometry.c
            guard abs(det) > 1e-9 else { return nil }
            let offsetX = (plan?.sourceOrigin.x ?? 0) - (plan?.destinationOrigin.x ?? 0)
            let offsetY = (plan?.sourceOrigin.y ?? 0) - (plan?.destinationOrigin.y ?? 0)
            var uniforms = LidFitUniforms(
                displaySize: SIMD2(Float(shown.width), Float(shown.height)),
                offset: SIMD2(Float(offsetX), Float(offsetY)),
                inverse0: SIMD2(Float(geometry.d / det), Float(-geometry.b / det)),
                inverse1: SIMD2(Float(-geometry.c / det), Float(geometry.a / det)),
                storedSize: SIMD2(Float(storedWidth), Float(storedHeight)))
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
            encoder.label = "Tesseract lid fit"
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(source, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<LidFitUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        } else if let plan {
            guard let blit = commandBuffer.makeBlitCommandEncoder() else { return nil }
            blit.copy(from: source, sourceSlice: 0, sourceLevel: 0, sourceOrigin: plan.sourceOrigin,
                      sourceSize: plan.copySize, to: target, destinationSlice: 0, destinationLevel: 0,
                      destinationOrigin: plan.destinationOrigin)
            blit.endEncoding()
        }
        fitted = key
        return target
    }

    /// The canvas, made (and, for blit copies, cleared to opaque black: the bars stay black
    /// because the copies only ever write the picture's region) when the size or format changed.
    private func canvasTexture(width: Int, height: Int, format: MTLPixelFormat, clear: Bool,
                               commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        if let canvas, canvas.width == width, canvas.height == height, canvas.pixelFormat == format,
           barsBlack || !clear {
            barsBlack = barsBlack && clear
            return canvas
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .private
        guard let made = commandBuffer.device.makeTexture(descriptor: descriptor) else { return nil }
        made.label = "Tesseract lid fitted source"
        if clear {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = made
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
            encoder.endEncoding()
        }
        barsBlack = clear
        canvas = made
        return made
    }

    func release() {
        canvas = nil
        fitted = nil
        barsBlack = false
    }
}

/// `LidFitUniforms` in `LidShaders.source`: five float2 (40 bytes).
struct LidFitUniforms {
    var displaySize: SIMD2<Float>
    var offset: SIMD2<Float>
    var inverse0: SIMD2<Float>
    var inverse1: SIMD2<Float>
    var storedSize: SIMD2<Float>
}
