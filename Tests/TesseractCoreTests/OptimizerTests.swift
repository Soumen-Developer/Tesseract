import AVFoundation
import VideoToolbox
import XCTest
@testable import TesseractCore

final class OptimizerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tess-opt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testTargetSizeDownscales4KToScreen() {
        let s = VideoOptimizer.targetSize(source: CGSize(width: 3840, height: 2160), maxLongSide: 2560)
        XCTAssertEqual(s, CGSize(width: 2560, height: 1440))
    }

    func testTargetSizeNeverUpscales() {
        let s = VideoOptimizer.targetSize(source: CGSize(width: 1280, height: 720), maxLongSide: 2560)
        XCTAssertEqual(s, CGSize(width: 1280, height: 720))
    }

    func testTargetSizeEven() {
        let s = VideoOptimizer.targetSize(source: CGSize(width: 1001, height: 1001), maxLongSide: 501)
        XCTAssertEqual(Int(s.width) % 2, 0)
        XCTAssertEqual(Int(s.height) % 2, 0)
        XCTAssertLessThanOrEqual(s.width, 500)
        XCTAssertLessThanOrEqual(s.height, 500)
    }

    func testTargetSizeExactLongSideDespiteFloatingPoint() {
        let s = VideoOptimizer.targetSize(source: CGSize(width: 3000, height: 1688), maxLongSide: 1500)
        XCTAssertEqual(s.width, 1500)
        XCTAssertEqual(s.height, 844)
    }

    func testOptimizeProducesHEVCNoAudio30fps() async throws {
        guard Self.hasHEVCEncoder() else {
            throw XCTSkip("No HEVC encoder on this machine")
        }
        let input = dir.appendingPathComponent("in.mov")
        let output = dir.appendingPathComponent("out.mov")
        try TestVideo.make(at: input, width: 1920, height: 1080, fps: 60, seconds: 2, withAudio: true)
        guard await Self.canExportHEVC(AVURLAsset(url: input)) else {
            throw XCTSkip("HEVC export preset is not usable on this machine")
        }

        try await withDeadline(120, "The HEVC export") {
            try await VideoOptimizer.optimize(input: input, output: output, maxLongSide: 1280, progress: { _ in })
        }

        let asset = AVURLAsset(url: output)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(videoTracks.count, 1)
        XCTAssertTrue(audioTracks.isEmpty)
        let track = try XCTUnwrap(videoTracks.first)
        let descs = try await track.load(.formatDescriptions)
        let codec = try XCTUnwrap(descs.first).mediaSubType.rawValue
        XCTAssertEqual(codec, kCMVideoCodecType_HEVC)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 1280, height: 720))
        let fps = try await track.load(.nominalFrameRate)
        XCTAssertLessThanOrEqual(fps, 30.5)
    }

    /// VideoToolbox lists an HEVC encoder (CI virtual machines may have none).
    private static func hasHEVCEncoder() -> Bool {
        var list: CFArray?
        guard VTCopyVideoEncoderList(nil, &list) == noErr, let encoders = list as? [[String: Any]] else { return false }
        return encoders.contains { ($0[kVTVideoEncoderList_CodecType as String] as? UInt32) == kCMVideoCodecType_HEVC }
    }

    /// AVFoundation can export this asset with the HEVC preset the optimizer uses.
    private static func canExportHEVC(_ asset: AVAsset) async -> Bool {
        if #available(macOS 15, *) {
            return await AVAssetExportSession.compatibility(ofExportPreset: AVAssetExportPresetHEVCHighestQuality,
                                                            with: asset, outputFileType: .mov)
        } else {
            return await withCheckedContinuation { continuation in
                AVAssetExportSession.determineCompatibility(ofExportPreset: AVAssetExportPresetHEVCHighestQuality,
                                                            with: asset, outputFileType: .mov) { continuation.resume(returning: $0) }
            }
        }
    }
}
