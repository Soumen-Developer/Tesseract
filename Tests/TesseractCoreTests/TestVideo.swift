import AVFoundation
import CoreVideo
import Foundation

struct TestTimeout: Error, CustomStringConvertible {
    let what: String
    let seconds: Double
    var description: String { "\(what) did not finish within \(Int(seconds)) s" }
}

enum TestVideo {
    /// How long the fixture writer may wait for the writer before it gives up and throws.
    static let deadline: TimeInterval = 30

    /// Writes a small H.264 `.mov` with solid-colour frames (and optionally a silent AAC track).
    ///
    /// Video and audio are appended interleaved by presentation time. AVAssetWriter interleaves its
    /// inputs, so writing all the video before any audio can leave the video input waiting for
    /// audio that never comes. Every wait has a deadline and throws `TestTimeout` instead of hanging.
    static func make(at url: URL, width: Int, height: Int, fps: Int, seconds: Double, withAudio: Bool) throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if withAudio {
            var channelLayout = AudioChannelLayout()
            channelLayout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64000,
                AVChannelLayoutKey: Data(bytes: &channelLayout, count: MemoryLayout<AudioChannelLayout>.size),
            ])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audioInput = input
        }

        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        let frameCount = Int((Double(fps) * seconds).rounded())
        var frame = 0
        let audio = audioInput.map { _ in SilentAudio(seconds: seconds) }

        let giveUp = Date().addingTimeInterval(deadline)
        while true {
            let videoLeft = frame < frameCount
            let audioLeft = audio?.hasMore ?? false
            if !videoLeft && !audioLeft { break }
            let videoTime = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
            let audioTime = audio?.nextTime ?? .positiveInfinity
            let videoReady = videoLeft && videoInput.isReadyForMoreMediaData
            let audioReady = audioLeft && (audioInput?.isReadyForMoreMediaData ?? false)

            // Earliest presentation time first; if that input isn't ready but the other is, the
            // writer is asking for the other one, so feed it (as requestMediaDataWhenReady would).
            let videoFirst = videoLeft && (!audioLeft || CMTimeCompare(videoTime, audioTime) <= 0)
            if videoReady && (videoFirst || !audioReady) {
                try appendFrame(frame, at: videoTime, width: width, height: height, to: adaptor, writer: writer)
                frame += 1
                if frame == frameCount { videoInput.markAsFinished() }
            } else if audioReady, let audio, let audioInput {
                try audio.appendNext(to: audioInput, writer: writer)
                if !audio.hasMore { audioInput.markAsFinished() }
            } else {
                if Date() > giveUp {
                    writer.cancelWriting()
                    throw TestTimeout(what: "Writing the test video", seconds: deadline)
                }
                Thread.sleep(forTimeInterval: 0.005)
            }
        }

        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        if done.wait(timeout: .now() + deadline) == .timedOut {
            writer.cancelWriting()
            throw TestTimeout(what: "Finishing the test video", seconds: deadline)
        }
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private static func appendFrame(_ i: Int, at time: CMTime, width: Int, height: Int,
                                    to adaptor: AVAssetWriterInputPixelBufferAdaptor, writer: AVAssetWriter) throws {
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
        guard let buffer = pixelBuffer else { throw CocoaError(.fileWriteUnknown) }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let shade = UInt8(40 + (i * 3) % 180)
            memset(base, Int32(shade), CVPixelBufferGetBytesPerRow(buffer) * height)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
    }

    /// Silent mono 16-bit PCM, handed out in 0.1 s chunks.
    private final class SilentAudio {
        let sampleRate = 44100
        let chunk = 4410
        let total: Int
        private(set) var written = 0
        private var format: CMAudioFormatDescription?

        init(seconds: Double) {
            total = Int(Double(sampleRate) * seconds)
            var asbd = AudioStreamBasicDescription(
                mSampleRate: Float64(sampleRate), mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
                mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
            CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
                                           magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                           formatDescriptionOut: &format)
        }

        var hasMore: Bool { written < total }
        var nextTime: CMTime { CMTime(value: CMTimeValue(written), timescale: CMTimeScale(sampleRate)) }

        func appendNext(to input: AVAssetWriterInput, writer: AVAssetWriter) throws {
            guard let format else { throw CocoaError(.fileWriteUnknown) }
            let n = min(chunk, total - written)
            let bytes = n * 2
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes,
                                               blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                               dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
                                               blockBufferOut: &block)
            guard let block else { throw CocoaError(.fileWriteUnknown) }
            CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
            var sample: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: n,
                presentationTimeStamp: nextTime, packetDescriptions: nil, sampleBufferOut: &sample)
            guard let sample, input.append(sample) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            written += n
        }
    }
}

/// Runs `operation`, throwing `TestTimeout` if it hasn't finished after `seconds`. Returns without
/// waiting for an operation that ignores cancellation, so a stuck export can't hang the test run.
func withDeadline<T>(_ seconds: Double, _ what: String,
                     _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    let gate = ResumeOnce<T>()
    return try await withCheckedThrowingContinuation { continuation in
        gate.set(continuation)
        let work = Task {
            do { gate.resume(with: .success(try await operation())) } catch { gate.resume(with: .failure(error)) }
        }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if gate.resume(with: .failure(TestTimeout(what: what, seconds: seconds))) { work.cancel() }
        }
    }
}

/// Resumes a continuation once; later results are dropped.
private final class ResumeOnce<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    func set(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock(); defer { lock.unlock() }
        self.continuation = continuation
    }

    @discardableResult
    func resume(with result: Result<T, Error>) -> Bool {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        guard let continuation else { return false }
        continuation.resume(with: result)
        return true
    }
}
