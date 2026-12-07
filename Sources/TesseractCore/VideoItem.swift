import Foundation

public struct VideoItem: Codable, Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public let fileName: String
    public let thumbnailName: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let duration: Double
    public let addedAt: Date

    public init(id: UUID, name: String, fileName: String, thumbnailName: String,
                pixelWidth: Int, pixelHeight: Int, duration: Double, addedAt: Date) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.thumbnailName = thumbnailName
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.duration = duration
        self.addedAt = addedAt
    }
}

public enum LibraryError: LocalizedError {
    case notPlayable(String)
    case copyFailed(String)
    case exportFailed(String)
    case thumbnailFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notPlayable(let name): return "\u{201C}\(name)\u{201D} isn't a video Tesseract can play."
        case .copyFailed(let name): return "Couldn't copy \u{201C}\(name)\u{201D} into the Tesseract library."
        case .exportFailed(let name): return "Couldn't optimise \u{201C}\(name)\u{201D}."
        case .thumbnailFailed(let name): return "Couldn't make a preview for \u{201C}\(name)\u{201D}."
        }
    }
}
