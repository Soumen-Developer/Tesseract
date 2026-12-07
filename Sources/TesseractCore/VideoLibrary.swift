import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
public final class VideoLibrary: ObservableObject {
    @Published public private(set) var items: [VideoItem] = []

    private let root: URL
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
        items.removeAll { $0.id == id }
        save()
    }

    public func rename(_ id: UUID, to name: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].name = name
        save()
    }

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
                do { try fm.copyItem(at: url, to: partialURL) } catch { throw LibraryError.copyFailed(displayName) }
                progress(1)
            }
            try fm.moveItem(at: partialURL, to: finalURL)

            let stored = AVURLAsset(url: finalURL)
            let track = try await stored.loadTracks(withMediaType: .video).first
            let natural = try await track?.load(.naturalSize) ?? .zero
            let transform = try await track?.load(.preferredTransform) ?? .identity
            let size = CGRect(origin: .zero, size: natural).applying(transform).size
            let duration = try await stored.load(.duration).seconds
            try await Self.writeThumbnail(for: stored, duration: duration, to: thumbURL)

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

    private func load() {
        let fm = FileManager.default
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

    private static func writeThumbnail(for asset: AVURLAsset, duration: Double, to url: URL) async throws {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        let seconds = duration > 1 ? 1.0 : 0.0
        let (image, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LibraryError.copyFailed(url.lastPathComponent)
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw LibraryError.copyFailed(url.lastPathComponent) }
    }
}
