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

/// Legacy (stage 2): kept so older settings decode into `LidEffect`, and for the CA transform
/// path until it moves to LidRender. `LidSettings` no longer stores it.
public enum WallpaperLidPreset: String, Codable, CaseIterable {
    case duo, fade, tilt, iris

    public var title: String {
        switch self {
        case .duo: return "Duo"
        case .fade: return "Fade"
        case .tilt: return "Tilt"
        case .iris: return "Iris"
        }
    }

    public var symbol: String {
        switch self {
        case .duo: return "macbook"
        case .fade: return "circle.lefthalf.filled"
        case .tilt: return "rotate.3d"
        case .iris: return "camera.aperture"
        }
    }
}

/// Legacy (stage 2): kept so older settings decode into `LidEffect`, and for the Whole-desktop
/// shader until it moves to LidRender. `LidSettings` no longer stores it.
public enum DesktopLidPreset: String, Codable, CaseIterable {
    case duo, fade, iris

    public var title: String {
        switch self {
        case .duo: return "Duo"
        case .fade: return "Fade"
        case .iris: return "Iris"
        }
    }

    public var symbol: String {
        switch self {
        case .duo: return "macbook"
        case .fade: return "circle.lefthalf.filled"
        case .iris: return "camera.aperture"
        }
    }
}

public struct DesktopFoldUniforms: Equatable {
    /// Shader effect index. This numbering is a contract with the Metal shader:
    /// duo = 0, fade = 1, iris = 2. Never renumber.
    public var effect: UInt32
    public var progress: Float
    public var blur: Float

    public init(effect: UInt32, progress: Float, blur: Float) {
        self.effect = effect
        self.progress = progress
        self.blur = blur
    }

    public static func make(_ preset: DesktopLidPreset, progress: Double, blur: Bool) -> DesktopFoldUniforms {
        let index: UInt32
        switch preset {
        case .duo: index = 0
        case .fade: index = 1
        case .iris: index = 2
        }
        return DesktopFoldUniforms(effect: index, progress: Float(min(max(progress, 0), 1)), blur: blur ? 1 : 0)
    }
}
