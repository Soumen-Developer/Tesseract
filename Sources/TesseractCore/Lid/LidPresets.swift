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

public struct LidTransform: Equatable {
    public var rotationXDegrees: Double
    public var scale: Double
    public var opacity: Double
    public var blurRadius: Double
    /// 1 = fully open.
    public var irisFraction: Double

    public init(rotationXDegrees: Double, scale: Double, opacity: Double, blurRadius: Double, irisFraction: Double) {
        self.rotationXDegrees = rotationXDegrees
        self.scale = scale
        self.opacity = opacity
        self.blurRadius = blurRadius
        self.irisFraction = irisFraction
    }

    public static let identity = LidTransform(rotationXDegrees: 0, scale: 1, opacity: 1, blurRadius: 0, irisFraction: 1)

    public static func make(_ preset: WallpaperLidPreset, progress: Double, blur: Bool) -> LidTransform {
        let p = min(max(progress, 0), 1)
        var t = LidTransform.identity
        switch preset {
        case .duo:
            t = LidTransform(rotationXDegrees: -60 * p, scale: 1 + 0.15 * p, opacity: 1 - 0.6 * p, blurRadius: 12 * p, irisFraction: 1)
        case .fade:
            t.opacity = 1 - p
        case .tilt:
            t = LidTransform(rotationXDegrees: -75 * p, scale: 1, opacity: 1 - 0.3 * p, blurRadius: 6 * p, irisFraction: 1)
        case .iris:
            t.irisFraction = 1 - p
        }
        if !blur { t.blurRadius = 0 }
        return t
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
