import AVFoundation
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
        guard AVAssetExportSession.allExportPresets().contains(AVAssetExportPresetHEVCHighestQuality) else {
            throw XCTSkip("HEVC export preset unavailable on this machine")
        }
        let input = dir.appendingPathComponent("in.mov")
        let output = dir.appendingPathComponent("out.mov")
        try TestVideo.make(at: input, width: 1920, height: 1080, fps: 60, seconds: 2, withAudio: true)

        try await VideoOptimizer.optimize(input: input, output: output, maxLongSide: 1280, progress: { _ in })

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
}
