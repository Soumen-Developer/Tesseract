import Foundation

/// What a library item is: a looping video or a static picture.
public enum MediaKind: String, Codable, Equatable, Sendable {
    case video, image
}

/// One library item: a video or (with `kind == .image`) a static picture. The type keeps its
/// name from when the library only held videos; a `library.json` from before pictures decodes
/// every item as `.video`.
public struct VideoItem: Codable, Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public let fileName: String
    public let thumbnailName: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// Seconds; 0 for a picture.
    public let duration: Double
    public let addedAt: Date
    public var kind: MediaKind

    public var isPicture: Bool { kind == .image }

    public init(id: UUID, name: String, fileName: String, thumbnailName: String,
                pixelWidth: Int, pixelHeight: Int, duration: Double, addedAt: Date, kind: MediaKind = .video) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.thumbnailName = thumbnailName
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.duration = duration
        self.addedAt = addedAt
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, fileName, thumbnailName, pixelWidth, pixelHeight, duration, addedAt, kind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        fileName = try c.decode(String.self, forKey: .fileName)
        thumbnailName = try c.decode(String.self, forKey: .thumbnailName)
        pixelWidth = try c.decode(Int.self, forKey: .pixelWidth)
        pixelHeight = try c.decode(Int.self, forKey: .pixelHeight)
        duration = try c.decode(Double.self, forKey: .duration)
        addedAt = try c.decode(Date.self, forKey: .addedAt)
        // Missing (an older library) or unknown (a newer version's kind): a video.
        kind = (try? c.decodeIfPresent(MediaKind.self, forKey: .kind)) ?? .video
    }
}

public enum LibraryError: LocalizedError {
    case notPlayable(String)
    case notAnImage(String)
    case copyFailed(String)
    case exportFailed(String)
    case thumbnailFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notPlayable(let name): return "\u{201C}\(name)\u{201D} isn't a video Tesseract can play."
        case .notAnImage(let name): return "\u{201C}\(name)\u{201D} isn't a picture Tesseract can open."
        case .copyFailed(let name): return "Couldn't copy \u{201C}\(name)\u{201D} into the Tesseract library."
        case .exportFailed(let name): return "Couldn't optimise \u{201C}\(name)\u{201D}."
        case .thumbnailFailed(let name): return "Couldn't make a preview for \u{201C}\(name)\u{201D}."
        }
    }
}
