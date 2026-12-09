import Metal

/// Gives a surface's frame the surface's aspect ratio before it is drawn, the way the source's
/// `LidSourceGravity` says: the overflow of an aspect-fill picture is cropped off equally on
/// both sides, an aspect-fit picture gets black bars. Both are one blit copy into a canvas the
/// fitter keeps (cleared to opaque black once, when it is made), done only when the frame's
/// identity or the sizes change. Sources that already have the surface's aspect (within a pixel),
/// or `.stretch`, are used as they are, with no copy.
///
/// The effects then see a picture that matches what lies under the surface at rest (the player
/// layer's gravity), so the fade-in over the first 5 % of progress blends like with like.
/// Clock thread only (one per surface session).
final class LidSourceFitter {
    /// What to copy where: the canvas size, the source region and where it lands in the canvas.
    struct Plan {
        var canvasWidth: Int
        var canvasHeight: Int
        var sourceOrigin: MTLOrigin
        var copySize: MTLSize
        var destinationOrigin: MTLOrigin
    }

    private var canvas: MTLTexture?
    private var fitted: (identity: UInt64, source: ObjectIdentifier, width: Int, height: Int, gravity: LidSourceGravity)?

    /// Nil when the source is drawn as it is (stretch, or the aspect ratios agree within a pixel).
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
    /// own texture, or the canvas (the copy encoded into `commandBuffer` when the picture is new).
    /// Nil if the canvas couldn't be made or the copy couldn't be encoded.
    func texture(for frame: LidSourceFrame, targetWidth: Int, targetHeight: Int,
                 commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        let source = frame.texture
        guard let plan = Self.plan(sourceWidth: source.width, sourceHeight: source.height,
                                   targetWidth: targetWidth, targetHeight: targetHeight, gravity: frame.gravity) else {
            return source
        }
        let key = (frame.identity, ObjectIdentifier(source), targetWidth, targetHeight, frame.gravity)
        if let canvas, let fitted, fitted.identity == key.0, fitted.source == key.1, fitted.width == key.2,
           fitted.height == key.3, fitted.gravity == key.4,
           canvas.width == plan.canvasWidth, canvas.height == plan.canvasHeight {
            return canvas
        }
        fitted = nil
        var target = canvas
        if target == nil || target!.width != plan.canvasWidth || target!.height != plan.canvasHeight
            || target!.pixelFormat != source.pixelFormat {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: source.pixelFormat,
                                                                      width: plan.canvasWidth,
                                                                      height: plan.canvasHeight, mipmapped: false)
            descriptor.usage = [.shaderRead, .renderTarget]
            descriptor.storageMode = .private
            guard let made = source.device.makeTexture(descriptor: descriptor) else { return nil }
            made.label = "Tesseract lid fitted source"
            // Black bars stay black: the copies only ever write the picture's region.
            let clear = MTLRenderPassDescriptor()
            clear.colorAttachments[0].texture = made
            clear.colorAttachments[0].loadAction = .clear
            clear.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            clear.colorAttachments[0].storeAction = .store
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: clear) else { return nil }
            encoder.endEncoding()
            target = made
            canvas = made
        }
        guard let target, let blit = commandBuffer.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: source, sourceSlice: 0, sourceLevel: 0, sourceOrigin: plan.sourceOrigin,
                  sourceSize: plan.copySize, to: target, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: plan.destinationOrigin)
        blit.endEncoding()
        fitted = key
        return target
    }

    func release() {
        canvas = nil
        fitted = nil
    }
}
