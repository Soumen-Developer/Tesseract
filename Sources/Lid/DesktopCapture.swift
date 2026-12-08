import CoreMedia
import CoreVideo
import Foundation
import os
import ScreenCaptureKit

/// Holds the newest captured frame for the renderer. Written on the capture queue, read on the
/// main thread; everything is behind `lock`. Each stream gets a generation from `open`; frames
/// carrying any other generation (a stopped stream's late callbacks) are dropped.
final class FrameMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    private var generation = 0
    private var signalQueued = false
    private var frameCount = 0
    private var onFrame: (@Sendable () -> Void)?

    /// Starts a new generation (dropping the old frame); `onFrame` is called on the capture queue,
    /// at most once until `signalHandled()`, when a frame arrives.
    func open(onFrame: @escaping @Sendable () -> Void) -> Int {
        lock.lock()
        defer { lock.unlock() }
        generation += 1
        buffer = nil
        frameCount = 0
        signalQueued = false
        self.onFrame = onFrame
        return generation
    }

    /// Ends the current generation: drops the frame and ignores every later `put`.
    func close() {
        lock.lock()
        generation += 1
        buffer = nil
        signalQueued = false
        onFrame = nil
        lock.unlock()
    }

    /// Capture queue: stores `buffer` if `generation` is current, and signals once.
    func put(_ newBuffer: CVPixelBuffer, generation frameGeneration: Int) {
        lock.lock()
        guard frameGeneration == generation else {
            lock.unlock()
            return
        }
        buffer = newBuffer
        frameCount += 1
        let signal = signalQueued ? nil : onFrame
        signalQueued = true
        lock.unlock()
        signal?()
    }

    /// Main thread: the queued signal has been delivered; the next frame may signal again.
    func signalHandled() {
        lock.lock()
        signalQueued = false
        lock.unlock()
    }

    var latest: CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }

    var framesReceived: Int {
        lock.lock()
        defer { lock.unlock() }
        return frameCount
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

/// One desktop stream for `DesktopFoldOverlay` (a fake replaces it in tests). Use once: `start`,
/// then `stop`.
@MainActor
protocol DesktopCapturing: AnyObject {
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
/// no audio. Frames go into a `FrameMailbox` under the generation given at init.
@MainActor
final class DesktopCapture: NSObject, DesktopCapturing, SCStreamOutput, SCStreamDelegate {
    private static let log = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "lid")
    private static var loggedAppFallback = false

    var onUnexpectedStop: ((Error) -> Void)?

    private nonisolated let mailbox: FrameMailbox
    private nonisolated let generation: Int
    private let queue = DispatchQueue(label: "io.github.soumen-developer.tesseract.lid-capture", qos: .userInteractive)
    private var stream: SCStream?
    private var stopping = false

    init(mailbox: FrameMailbox, generation: Int) {
        self.mailbox = mailbox
        self.generation = generation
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
        config.width = max(pixelWidth / 2, 1)
        config.height = max(pixelHeight / 2, 1)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 3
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
        mailbox.put(pixelBuffer, generation: generation)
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
