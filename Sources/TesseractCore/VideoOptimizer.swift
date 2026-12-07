import AVFoundation
import Foundation

public enum VideoOptimizer {
    /// Aspect-preserving size whose longest side is at most `maxLongSide` pixels, both sides even, never upscaled.
    public static func targetSize(source: CGSize, maxLongSide: Int) -> CGSize {
        let w = abs(source.width), h = abs(source.height)
        guard w > 0, h > 0 else { return CGSize(width: 2, height: 2) }
        let longSide = max(w, h)
        let limit = CGFloat(maxLongSide)
        func even(_ v: CGFloat) -> CGFloat { max(2, CGFloat(Int(v.rounded(.down)) / 2 * 2)) }
        if longSide <= limit { return CGSize(width: even(w), height: even(h)) }
        // Multiply before dividing so the long side lands exactly on the limit.
        return CGSize(width: even(w * limit / longSide), height: even(h * limit / longSide))
    }

    /// `progress` may be called on any thread; callers must hop to the main actor before touching UI.
    /// Re-encodes `input` as HEVC `.mov`: first video track only, no audio, <= maxFPS, longest side <= maxLongSide.
    public static func optimize(input: URL, output: URL, maxLongSide: Int, maxFPS: Int = 30,
                                progress: @escaping (Double) -> Void) async throws {
        let name = input.lastPathComponent
        let asset = AVURLAsset(url: input)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LibraryError.notPlayable(name)
        }
        let (naturalSize, transform, nominalRate, trackRange) = try await (
            track.load(.naturalSize), track.load(.preferredTransform),
            track.load(.nominalFrameRate), track.load(.timeRange))
        let duration = trackRange.duration

        let composition = AVMutableComposition()
        guard let compTrack = composition.addMutableTrack(withMediaType: .video,
                                                          preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw LibraryError.exportFailed(name)
        }
        try compTrack.insertTimeRange(trackRange, of: track, at: .zero)

        // Display size after applying the track's rotation.
        let displayRect = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let displaySize = CGSize(width: abs(displayRect.width), height: abs(displayRect.height))
        let target = targetSize(source: displaySize, maxLongSide: maxLongSide)

        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: compTrack)
        let fit = transform
            .concatenating(CGAffineTransform(translationX: -displayRect.minX, y: -displayRect.minY))
            .concatenating(CGAffineTransform(scaleX: target.width / displaySize.width,
                                             y: target.height / displaySize.height))
        layer.setTransform(fit, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        instruction.layerInstructions = [layer]

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = target
        let fps = (nominalRate > 0 && Int(nominalRate.rounded()) <= maxFPS) ? Int(nominalRate.rounded()) : maxFPS
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        videoComposition.instructions = [instruction]

        guard let session = AVAssetExportSession(asset: composition,
                                                 presetName: AVAssetExportPresetHEVCHighestQuality) else {
            throw LibraryError.exportFailed(name)
        }
        session.videoComposition = videoComposition
        session.shouldOptimizeForNetworkUse = false
        try? FileManager.default.removeItem(at: output)

        if #available(macOS 15, *) {
            let watcher = Task {
                for await state in session.states(updateInterval: 0.25) {
                    if case .exporting(let p) = state { progress(p.fractionCompleted) }
                }
            }
            defer { watcher.cancel() }
            do {
                try await session.export(to: output, as: .mov)
            } catch {
                throw LibraryError.exportFailed(name)
            }
        } else {
            session.outputURL = output
            session.outputFileType = .mov
            let poller = Task {
                while !Task.isCancelled {
                    progress(Double(session.progress))
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
            defer { poller.cancel() }
            await session.export()
            guard session.status == .completed else { throw LibraryError.exportFailed(name) }
        }
        progress(1)
    }
}
