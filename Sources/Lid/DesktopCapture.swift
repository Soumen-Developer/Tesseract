import CoreMedia
import CoreVideo
import Foundation
import LidRender
import Metal
import os
import ScreenCaptureKit

/// Holds the newest captured frame for the display clock. Written on the capture queue, read on
/// the clock thread; everything is behind `lock`. One mailbox per stream: `close()` drops the
/// frame and ignores a stopped stream's late callbacks.
final class FrameMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    private var frameCount: UInt64 = 0
    private var isNew = false
    private var closed = false

    /// Capture queue: stores `newBuffer` as the newest frame and marks it new.
    func put(_ newBuffer: CVPixelBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        buffer = newBuffer
        frameCount += 1
        isNew = true
    }

    /// The newest frame and its number (its identity), clearing `hasNewFrame`; nil before the
    /// first frame or once closed.
    func take() -> (buffer: CVPixelBuffer, identity: UInt64)? {
        lock.lock()
        defer { lock.unlock() }
        isNew = false
        guard let buffer else { return nil }
        return (buffer, frameCount)
    }

    /// A frame arrived since the last `take()`.
    var hasNewFrame: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isNew
    }

    /// Drops the frame; every later `put` is ignored.
    func close() {
        lock.lock()
        closed = true
        buffer = nil
        isNew = false
        lock.unlock()
    }

    var framesReceived: Int {
        lock.lock()
        defer { lock.unlock() }
        return Int(frameCount)
    }
}

/// The last frame's texture, by frame identity and the texture cache that made it (one per surface
/// session). Clock thread, behind a lock.
final class LastFrameTexture: @unchecked Sendable {
    private let lock = NSLock()
    private var last: (frame: LidSourceFrame, cache: CVMetalTextureCache)?

    func frame(identity: UInt64, cache: CVMetalTextureCache) -> LidSourceFrame? {
        lock.lock()
        defer { lock.unlock() }
        guard let last, last.frame.identity == identity, last.cache === cache else { return nil }
        return last.frame
    }

    func store(_ frame: LidSourceFrame, cache: CVMetalTextureCache) {
        lock.lock()
        last = (frame, cache)
        lock.unlock()
    }

    func clear() {
        lock.lock()
        last = nil
        lock.unlock()
    }
}

enum DesktopFoldError: Error, CustomStringConvertible {
    case permissionDenied
    case noBuiltInScreen
    case displayNotShareable
    case nothingToExclude
    case noMetal
    case shader(String)
    /// ScreenCaptureKit didn't answer in time (`DesktopFoldOverlay.beginTimeout`).
    case timedOut

    var description: String {
        switch self {
        case .permissionDenied: return "Screen Recording permission is not granted"
        case .noBuiltInScreen: return "no built-in screen (lid closed or none on this Mac)"
        case .displayNotShareable: return "the built-in display is not in SCShareableContent"
        case .nothingToExclude: return "neither the overlay window nor Tesseract is in SCShareableContent"
        case .noMetal: return "no Metal device"
        case .shader(let message): return "fold shader: \(message)"
        case .timedOut: return "screen capture did not start in time"
        }
    }
}

/// One desktop stream for `DesktopFoldOverlay` (a fake replaces it in tests), and the frame
/// source its `LidSurface` draws from (on the display clock's thread). Use once: `start`, then
/// `stop`.
@MainActor
protocol DesktopCapturing: LidFrameSource {
    /// Frames received so far (any thread).
    nonisolated var framesReceived: Int { get }
    /// Called on the main thread if the stream stops by itself (permission revoked, display gone).
    var onUnexpectedStop: ((Error) -> Void)? { get set }
    /// Starts capturing display `displayID` with window `excludingWindowID` (the overlay) left out.
    func start(displayID: CGDirectDisplayID, excludingWindowID: CGWindowID) async throws
    /// Stops the stream (if any). Safe to call more than once and while `start` is running.
    func stop() async
}

/// One ScreenCaptureKit stream of the built-in display with only the overlay window excluded, so
/// Tesseract's live-wallpaper windows are captured. If the overlay isn't in SCShareableContent,
/// the whole app is excluded instead (logged once); the stream never starts with nothing
/// excluded. Half the display's pixel size, BGRA, sRGB, at most 60 fps, queue depth 3, no cursor,
/// no audio. Frames only go into the capture's own `FrameMailbox` (nothing hops to main); the
/// surface's display clock takes the newest one when it draws (`LidFrameSource`).
@MainActor
final class DesktopCapture: NSObject, DesktopCapturing, SCStreamOutput, SCStreamDelegate {
    private static let log = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "lid")
    private static var loggedAppFallback = false
    /// The capture's size as a fraction of the display's pixels (the overlay draws at it too).
    nonisolated static let scale: CGFloat = 0.5

    var onUnexpectedStop: ((Error) -> Void)?

    private nonisolated let mailbox = FrameMailbox()
    private nonisolated let textureCache = LastFrameTexture()
    private let queue = DispatchQueue(label: "io.github.soumen-developer.tesseract.lid-capture", qos: .userInteractive)
    private var stream: SCStream?
    private var stopping = false

    override init() {
        super.init()
    }

    nonisolated var framesReceived: Int { mailbox.framesReceived }

    // MARK: - LidFrameSource (display clock thread)

    nonisolated var hasNewFrame: Bool { mailbox.hasNewFrame }

    nonisolated func frame(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> LidSourceFrame? {
        guard let (buffer, identity) = mailbox.take() else { return nil }
        // A redraw of the same picture (the progress moved, no new capture) reuses its texture.
        if let cached = textureCache.frame(identity: identity, cache: cache) { return cached }
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, buffer, nil, LidRenderer.pixelFormat,
            CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &cvTexture)
        guard status == kCVReturnSuccess, let cvTexture, let texture = CVMetalTextureGetTexture(cvTexture) else {
            return nil
        }
        // The CVMetalTexture keeps the IOSurface's texture valid until the GPU is done with it.
        let frame = LidSourceFrame(texture: texture, keepAlive: cvTexture, identity: identity)
        textureCache.store(frame, cache: cache)
        return frame
    }

    func start(displayID: CGDirectDisplayID, excludingWindowID: CGWindowID) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw DesktopFoldError.displayNotShareable
        }
        let filter: SCContentFilter
        if let overlay = content.windows.first(where: { $0.windowID == excludingWindowID }) {
            filter = SCContentFilter(display: display, excludingWindows: [overlay])
        } else {
            let pid = ProcessInfo.processInfo.processIdentifier
            let own = content.applications.filter { $0.processID == pid }
            guard !own.isEmpty else { throw DesktopFoldError.nothingToExclude }
            if !Self.loggedAppFallback {
                Self.loggedAppFallback = true
                Self.log.error("lid capture: overlay window \(excludingWindowID, privacy: .public) not in SCShareableContent; excluding all of Tesseract (live wallpaper not captured)")
            }
            filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        }

        let config = SCStreamConfiguration()
        let (pixelWidth, pixelHeight) = Self.pixelSize(of: displayID, fallback: display)
        config.width = max(Int((CGFloat(pixelWidth) * Self.scale).rounded()), 1)
        config.height = max(Int((CGFloat(pixelHeight) * Self.scale).rounded()), 1)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        // The app can hold the mailbox's newest frame, the last-frame texture's previous one and
        // up to two frames the GPU is still reading; 5 leaves the stream a free surface even then
        // (about 5.6 MB per extra half-resolution frame, during a session only).
        config.queueDepth = 5
        config.showsCursor = false
        config.capturesAudio = false
        config.colorSpaceName = CGColorSpace.sRGB

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        self.stream = stream
        do {
            try await stream.startCapture()
        } catch {
            self.stream = nil
            try? stream.removeStreamOutput(self, type: .screen)
            throw error
        }
        if stopping {
            // stop() ran while the stream was starting; it saw no stream, so stop it here.
            self.stream = nil
            try? await stream.stopCapture()
            try? stream.removeStreamOutput(self, type: .screen)
            return
        }
        Self.log.log("lid capture started \(config.width, privacy: .public)x\(config.height, privacy: .public)")
    }

    func stop() async {
        stopping = true
        mailbox.close()
        textureCache.clear()
        guard let stream else { return }
        self.stream = nil
        do {
            try await stream.stopCapture()
        } catch {
            Self.log.error("lid capture stop: \(String(describing: error), privacy: .public)")
        }
        try? stream.removeStreamOutput(self, type: .screen)
        Self.log.log("lid capture stopped")
    }

    private static func pixelSize(of displayID: CGDirectDisplayID, fallback display: SCDisplay) -> (Int, Int) {
        if let mode = CGDisplayCopyDisplayMode(displayID), mode.pixelWidth > 0, mode.pixelHeight > 0 {
            return (mode.pixelWidth, mode.pixelHeight)
        }
        return (display.width * 2, display.height * 2)
    }

    // MARK: - SCStreamOutput / SCStreamDelegate (capture queue; no main-actor state here)

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                            of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]],
           let raw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: raw),
           status != .complete {
            return
        }
        mailbox.put(pixelBuffer)
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.stopping else { return }
                self.stream = nil
                Self.log.error("lid capture stopped by the system: \(String(describing: error), privacy: .public)")
                self.onUnexpectedStop?(error)
            }
        }
    }
}
