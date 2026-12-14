import Foundation

public enum LidMode: String, Codable, CaseIterable {
    case wallpaperOnly, fullDesktop

    public var title: String {
        switch self {
        case .wallpaperOnly: return "Wallpaper only"
        case .fullDesktop: return "Whole desktop"
        }
    }

    public var symbol: String {
        switch self {
        case .wallpaperOnly: return "photo"
        case .fullDesktop: return "display"
        }
    }
}

/// Legacy (stage 2): decode-only, so settings saved before the single effect migrate into
/// `LidEffect` (see `LidSettings.init(from:)`). Nothing stores or shows it.
public enum WallpaperLidPreset: String, Codable, CaseIterable {
    case duo, fade, tilt, iris
}

/// Legacy (stage 2): decode-only, as `WallpaperLidPreset`.
public enum DesktopLidPreset: String, Codable, CaseIterable {
    case duo, fade, iris
}
