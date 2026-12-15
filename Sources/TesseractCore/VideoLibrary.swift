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
    /// Entries this build can't read (a newer version's, or damaged), kept as they were and
    /// written back after the items, so running an older build never drops them.
    private var unreadEntries: [JSONValue] = []
    /// Each item's entry as it was read, so keys (and a `kind`) this build doesn't know survive a
    /// save.
    private var readEntries: [UUID: [String: JSONValue]] = [:]
    /// The most `library.json.bad-…` copies kept (the oldest go first).
    static let badCopyLimit = 5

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
    /// The frame is generated and JPEG-encoded off the main actor. For a picture it is the stored
    /// picture itself.
    public func stillFrameURL(for item: VideoItem) async throws -> URL {
        if item.isPicture { return fileURL(for: item) }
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

    /// Imports a picture (`public.image`) with `importPicture`, anything else with `importVideo`.
    /// `progress` may be called on any thread.
    public func importItem(from url: URL, optimize: Bool, maxLongSide: Int,
                           progress: @escaping (Double) -> Void) async throws -> VideoItem {
        if Self.isPicture(url) {
            progress(0)
            let item = try await importPicture(from: url, optimize: optimize, maxLongSide: maxLongSide)
            progress(1)
            return item
        }
        return try await importVideo(from: url, optimize: optimize, maxLongSide: maxLongSide, progress: progress)
    }

    /// The file's type (from its resource values, else its extension) is a picture.
    public nonisolated static func isPicture(_ url: URL) -> Bool {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        return type?.conforms(to: .image) ?? false
    }

    /// Imports a static picture (JPEG, PNG, HEIC, TIFF, WebP, BMP…; the first frame of a GIF or
    /// APNG). With `optimize`, it is decoded with ImageIO at most `maxLongSide` pixels on its long
    /// side, its EXIF orientation applied, and stored as HEIC at quality 0.9 (JPEG where HEIC
    /// can't be encoded); without, the original file is copied. A 640-pixel thumbnail is made
    /// either way. All file work runs off the main actor.
    public func importPicture(from url: URL, optimize: Bool, maxLongSide: Int) async throws -> VideoItem {
        let displayName = url.lastPathComponent
        let fm = FileManager.default
        let id = UUID()
        let root = self.root
        let thumbnailName = "\(id.uuidString).jpg"
        let thumbURL = root.appendingPathComponent(thumbnailName)
        var written: [URL] = []
        do {
            let stored = try await Task.detached(priority: .userInitiated) { () throws -> PictureImport in
                try Self.storePicture(from: url, id: id, root: root, optimize: optimize, maxLongSide: maxLongSide,
                                      thumbnail: thumbURL)
            }.value
            written = [stored.file, thumbURL]
            let item = VideoItem(id: id, name: (displayName as NSString).deletingPathExtension,
                                 fileName: stored.file.lastPathComponent, thumbnailName: thumbnailName,
                                 pixelWidth: stored.width, pixelHeight: stored.height, duration: 0, addedAt: Date(),
                                 kind: .image)
            items.append(item)
            save()
            return item
        } catch {
            for file in written { try? fm.removeItem(at: file) }
            throw error
        }
    }

    private struct PictureImport: Sendable {
        var file: URL
        var width: Int
        var height: Int
    }

    /// Writes the picture (`<id>-picture.<ext>`, through a `.partial` file) and its thumbnail;
    /// leaves nothing behind on failure. Any thread.
    private nonisolated static func storePicture(from url: URL, id: UUID, root: URL, optimize: Bool,
                                                 maxLongSide: Int, thumbnail: URL) throws -> PictureImport {
        let name = url.lastPathComponent
        let fm = FileManager.default
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let typeID = CGImageSourceGetType(source) as String?,
              UTType(typeID)?.conforms(to: .image) == true,
              CGImageSourceGetCount(source) > 0,
              let shown = shownSize(source) else {
            throw LibraryError.notAnImage(name)
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var cleanup: [URL] = []
        do {
            let file: URL
            var size = shown
            if optimize {
                guard let image = decode(source, maxPixelSize: max(1, maxLongSide)) else {
                    throw LibraryError.notAnImage(name)
                }
                size = (image.width, image.height)
                file = try encodeOptimized(image, id: id, root: root, name: name, cleanup: &cleanup)
            } else {
                let ext = url.pathExtension.isEmpty ? "img" : url.pathExtension.lowercased()
                file = root.appendingPathComponent("\(id.uuidString)-picture.\(ext)")
                let partial = file.appendingPathExtension("partial")
                cleanup.append(partial)
                do { try fm.copyItem(at: url, to: partial) } catch { throw LibraryError.copyFailed(name) }
                try fm.moveItem(at: partial, to: file)
            }
            cleanup.append(file)
            cleanup.append(thumbnail)
            guard let thumb = decode(source, maxPixelSize: 640),
                  let dest = CGImageDestinationCreateWithURL(thumbnail as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw LibraryError.thumbnailFailed(name) }
            CGImageDestinationAddImage(dest, thumb, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw LibraryError.thumbnailFailed(name) }
            return PictureImport(file: file, width: size.0, height: size.1)
        } catch {
            for file in cleanup { try? fm.removeItem(at: file) }
            throw error
        }
    }

    /// HEIC at quality 0.9, or JPEG when this Mac can't encode HEIC.
    private nonisolated static func encodeOptimized(_ image: CGImage, id: UUID, root: URL, name: String,
                                                    cleanup: inout [URL]) throws -> URL {
        let options = [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        for (type, ext) in [(UTType.heic, "heic"), (UTType.jpeg, "jpg")] {
            let file = root.appendingPathComponent("\(id.uuidString)-picture.\(ext)")
            let partial = file.appendingPathExtension("partial")
            guard let dest = CGImageDestinationCreateWithURL(partial as CFURL, type.identifier as CFString, 1, nil)
            else { continue }
            cleanup.append(partial)
            CGImageDestinationAddImage(dest, image, options)
            guard CGImageDestinationFinalize(dest) else {
                try? FileManager.default.removeItem(at: partial)
                continue
            }
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: partial, to: file)
            return file
        }
        throw LibraryError.exportFailed(name)
    }

    /// The first frame, at most `maxPixelSize` on its long side, EXIF orientation applied.
    nonisolated static func decode(_ source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The first frame's size as shown (orientations 5-8 swap width and height).
    private nonisolated static func shownSize(_ source: CGImageSource) -> (Int, Int)? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation) ? (height, width) : (width, height)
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
        do {
            // Item by item: an entry that doesn't decode is kept as it was (not shown), not the
            // whole library dropped.
            let entries = try JSONDecoder().decode([LossyEntry].self, from: data)
            unreadEntries = entries.filter { $0.item == nil }.map(\.raw)
            for entry in entries {
                guard let item = entry.item, case .object(let object) = entry.raw,
                      readEntries[item.id] == nil else { continue }
                readEntries[item.id] = object
            }
            let decoded = entries.compactMap(\.item)
            items = decoded.filter { fm.fileExists(atPath: root.appendingPathComponent($0.fileName).path) }
            if items.count != decoded.count {
                // Rewritten without the items whose media is gone; a file with entries this build
                // doesn't understand is copied aside first, just in case.
                if !unreadEntries.isEmpty { keepBadCopy { try fm.copyItem(at: libraryFile, to: $0) } }
                save()
            }
        } catch {
            keepBadCopy { try fm.moveItem(at: libraryFile, to: $0) }
            items = []
        }
    }

    /// Puts a copy of library.json aside as `library.json.bad-<UTC time>` (never over an earlier
    /// one), keeping the newest `badCopyLimit` of them.
    private func keepBadCopy(_ write: (URL) throws -> Void) {
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss.SSS'Z'"
        let stamp = "library.json.bad-" + formatter.string(from: Date())
        var name = stamp
        var n = 1
        while fm.fileExists(atPath: root.appendingPathComponent(name).path) {
            n += 1
            name = "\(stamp)-\(n)"
        }
        try? write(root.appendingPathComponent(name))
        // Names sort by time (an old plain library.json.bad first).
        let copies = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
            .filter { $0.hasPrefix("library.json.bad") }.sorted()
        for old in copies.dropLast(Self.badCopyLimit) {
            try? fm.removeItem(at: root.appendingPathComponent(old))
        }
    }

    /// One library entry as read, and the item when this build can read it.
    private struct LossyEntry: Decodable {
        let raw: JSONValue
        let item: VideoItem?
        init(from decoder: Decoder) throws {
            raw = try JSONValue(from: decoder)
            item = try? VideoItem(from: decoder)
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data?
        if unreadEntries.isEmpty, readEntries.isEmpty {
            data = try? encoder.encode(items)
        } else {
            data = try? encoder.encode(items.compactMap(merged) + unreadEntries)
        }
        guard let data else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? data.write(to: libraryFile, options: .atomic)
    }

    /// `item` over its entry as read: keys this build doesn't know are kept, and so is a `kind` it
    /// read as a video only because it didn't know it.
    private func merged(_ item: VideoItem) -> JSONValue? {
        guard let data = try? JSONEncoder().encode(item),
              case .object(let encoded)? = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        guard var entry = readEntries[item.id] else { return .object(encoded) }
        let unknownKind: Bool
        if case .string(let kind)? = entry["kind"] { unknownKind = MediaKind(rawValue: kind) == nil } else { unknownKind = false }
        for (key, value) in encoded where !(key == "kind" && unknownKind && item.kind == .video) {
            entry[key] = value
        }
        return .object(entry)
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
