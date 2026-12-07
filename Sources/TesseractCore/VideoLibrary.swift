import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
public final class VideoLibrary: ObservableObject {
    @Published public private(set) var items: [VideoItem] = []

    public let root: URL
    /// Test hook: replaces thumbnail generation.
    var thumbnailMaker: (AVURLAsset, Double, URL) async throws -> Void = VideoLibrary.writeThumbnail
    private var libraryFile: URL { root.appendingPathComponent("library.json") }

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tesseract/Library", isDirectory: true)
    }

    public init(root: URL) {
        self.root = root
        load()
    }

    // MARK: Lookup

    public func fileURL(for item: VideoItem) -> URL { root.appendingPathComponent(item.fileName) }
    public func thumbnailURL(for item: VideoItem) -> URL { root.appendingPathComponent(item.thumbnailName) }

    private func stillURL(for item: VideoItem) -> URL {
        root.appendingPathComponent("\(item.id.uuidString)-still.jpg")
    }

    /// Full-resolution still frame (used as the system wallpaper). Written once, then reused.
    /// The frame is generated and JPEG-encoded off the main actor.
    public func stillFrameURL(for item: VideoItem) async throws -> URL {
        let url = stillURL(for: item)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let source = fileURL(for: item)
        do {
            try await Task.detached(priority: .utility) { try await Self.writeStill(from: source, to: url) }.value
            return url
        } catch {
            throw LibraryError.thumbnailFailed(item.name)
        }
    }

    /// Writes `<url>.partial`, then moves it into place, so a half-written still is never used.
    private nonisolated static func writeStill(from source: URL, to url: URL) async throws {
        let partial = url.appendingPathExtension("partial")
        do {
            let asset = AVURLAsset(url: source)
            let duration = try await asset.load(.duration).seconds
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = .zero
            let seconds = duration > 1 ? 1.0 : 0.0
            let (image, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
            guard let dest = CGImageDestinationCreateWithURL(partial as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw LibraryError.thumbnailFailed(url.lastPathComponent)
            }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw LibraryError.thumbnailFailed(url.lastPathComponent) }
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: partial, to: url)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    /// Call before `remove()` to get the neighbour of the item being removed.
    /// The id after `id`, wrapping around; the first item if `id` is nil or no longer present; nil when empty.
    public func next(after id: UUID?) -> UUID? {
        guard !items.isEmpty else { return nil }
        guard let id, let index = items.firstIndex(where: { $0.id == id }) else { return items[0].id }
        return items[(index + 1) % items.count].id
    }

    // MARK: Mutation

    public func remove(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        try? FileManager.default.removeItem(at: fileURL(for: item))
        try? FileManager.default.removeItem(at: thumbnailURL(for: item))
        try? FileManager.default.removeItem(at: stillURL(for: item))
        items.removeAll { $0.id == id }
        save()
    }

    public func rename(_ id: UUID, to name: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].name = name
        save()
    }

    /// `progress` may be called on any thread; callers must hop to the main actor before touching UI.
    public func importVideo(from url: URL, optimize: Bool, maxLongSide: Int,
                            progress: @escaping (Double) -> Void) async throws -> VideoItem {
        let displayName = url.lastPathComponent
        let source = AVURLAsset(url: url)
        let playable = (try? await source.load(.isPlayable)) ?? false
        let hasVideo = ((try? await source.loadTracks(withMediaType: .video))?.isEmpty == false)
        guard playable, hasVideo else { throw LibraryError.notPlayable(displayName) }

        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let id = UUID()
        let fileName = "\(id.uuidString).mov"
        let thumbnailName = "\(id.uuidString).jpg"
        let finalURL = root.appendingPathComponent(fileName)
        let partialURL = root.appendingPathComponent(fileName + ".partial")
        let thumbURL = root.appendingPathComponent(thumbnailName)

        do {
            if optimize {
                try await VideoOptimizer.optimize(input: url, output: partialURL,
                                                  maxLongSide: maxLongSide, progress: progress)
            } else {
                progress(0)
                do {
                    try await Task.detached { try Self.copyFile(from: url, to: partialURL) }.value
                } catch { throw LibraryError.copyFailed(displayName) }
                progress(1)
            }
            try fm.moveItem(at: partialURL, to: finalURL)

            let stored = AVURLAsset(url: finalURL)
            let track = try await stored.loadTracks(withMediaType: .video).first
            let natural = try await track?.load(.naturalSize) ?? .zero
            let transform = try await track?.load(.preferredTransform) ?? .identity
            let size = CGRect(origin: .zero, size: natural).applying(transform).size
            let duration = try await stored.load(.duration).seconds
            do { try await thumbnailMaker(stored, duration, thumbURL) } catch {
                throw LibraryError.thumbnailFailed(displayName)
            }

            let item = VideoItem(
                id: id,
                name: (displayName as NSString).deletingPathExtension,
                fileName: fileName, thumbnailName: thumbnailName,
                pixelWidth: Int(abs(size.width).rounded()), pixelHeight: Int(abs(size.height).rounded()),
                duration: duration.isFinite ? duration : 0, addedAt: Date())
            items.append(item)
            save()
            return item
        } catch {
            try? fm.removeItem(at: partialURL)
            try? fm.removeItem(at: finalURL)
            try? fm.removeItem(at: thumbURL)
            throw error
        }
    }

    // MARK: Persistence

    private nonisolated static func copyFile(from: URL, to: URL) throws {
        try FileManager.default.copyItem(at: from, to: to)
    }

    private func load() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasSuffix(".partial") {
            try? fm.removeItem(at: root.appendingPathComponent(name))
        }
        guard let data = try? Data(contentsOf: libraryFile) else { return }
        let decoder = JSONDecoder()
        do {
            let decoded = try decoder.decode([VideoItem].self, from: data)
            items = decoded.filter { fm.fileExists(atPath: root.appendingPathComponent($0.fileName).path) }
            if items.count != decoded.count { save() }
        } catch {
            let bad = root.appendingPathComponent("library.json.bad")
            try? fm.removeItem(at: bad)
            try? fm.moveItem(at: libraryFile, to: bad)
            items = []
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items) else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? data.write(to: libraryFile, options: .atomic)
    }

    private static func writeThumbnail(_ asset: AVURLAsset, _ duration: Double, _ url: URL) async throws {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        let seconds = duration > 1 ? 1.0 : 0.0
        let (image, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LibraryError.thumbnailFailed(url.lastPathComponent)
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw LibraryError.thumbnailFailed(url.lastPathComponent) }
    }
}
