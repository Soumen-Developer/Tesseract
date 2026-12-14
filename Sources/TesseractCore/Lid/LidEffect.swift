import Foundation

/// How the effects are grouped on the Lid Effects page.
public enum LidEffectGroup: String, CaseIterable {
    case classic, sciFi, playful

    public var title: String {
        switch self {
        case .classic: return "Classic"
        case .sciFi: return "Sci-fi"
        case .playful: return "Playful"
        }
    }

    /// The group's effects, in display order (10, 6 and 4: shown four to a row).
    public var effects: [LidEffect] {
        switch self {
        case .classic: return [.duo, .ghost, .roll, .shutter, .flex, .fade, .iris, .tilt, .curtain, .blinds]
        case .sciFi: return [.warp, .hologram, .eventHorizon, .tesseractFold, .glassPlane, .matrixRain]
        case .playful: return [.pixelDissolve, .melt, .ripple, .shatter]
        }
    }
}

/// One lid effect, shared by Wallpaper-only and Whole-desktop modes.
///
/// The raw value is the shader's effect index: a contract with the Metal code. Never renumber;
/// new effects are appended. The Codable form is the stable `name` string, not the index.
public enum LidEffect: Int, CaseIterable, Codable, Sendable {
    case duo = 0
    case fade = 1
    case iris = 2
    case tilt = 3
    case warp = 4
    case hologram = 5
    case blinds = 6
    case eventHorizon = 7
    case tesseractFold = 8
    case glassPlane = 9
    case matrixRain = 10
    case pixelDissolve = 11
    case melt = 12
    case ripple = 13
    case shatter = 14
    case curtain = 15
    case ghost = 16
    case roll = 17
    case shutter = 18
    case flex = 19

    /// The stored name. Written out per case so renaming a case can't change saved settings.
    public var name: String {
        switch self {
        case .duo: return "duo"
        case .fade: return "fade"
        case .iris: return "iris"
        case .tilt: return "tilt"
        case .warp: return "warp"
        case .hologram: return "hologram"
        case .blinds: return "blinds"
        case .eventHorizon: return "eventHorizon"
        case .tesseractFold: return "tesseractFold"
        case .glassPlane: return "glassPlane"
        case .matrixRain: return "matrixRain"
        case .pixelDissolve: return "pixelDissolve"
        case .melt: return "melt"
        case .ripple: return "ripple"
        case .shatter: return "shatter"
        case .curtain: return "curtain"
        case .ghost: return "ghost"
        case .roll: return "roll"
        case .shutter: return "shutter"
        case .flex: return "flex"
        }
    }

    public init?(name: String) {
        guard let match = Self.allCases.first(where: { $0.name == name }) else { return nil }
        self = match
    }

    public init(_ legacy: WallpaperLidPreset) {
        self = LidEffect(name: legacy.rawValue) ?? .duo
    }

    public init(_ legacy: DesktopLidPreset) {
        self = LidEffect(name: legacy.rawValue) ?? .duo
    }

    /// Throws for an unknown name or a non-string value. `LidSettings` decodes it with `try?`, so
    /// an unknown name there falls back to the legacy preset fields and then to `.duo`.
    public init(from decoder: Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        guard let effect = LidEffect(name: name) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Unknown lid effect \(name)"))
        }
        self = effect
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(name)
    }

    public var title: String {
        switch self {
        case .duo: return "Duo"
        case .fade: return "Fade"
        case .iris: return "Iris"
        case .tilt: return "Tilt"
        case .warp: return "Warp"
        case .hologram: return "Hologram"
        case .blinds: return "Blinds"
        case .eventHorizon: return "Event Horizon"
        case .tesseractFold: return "Tesseract Fold"
        case .glassPlane: return "Glass Plane"
        case .matrixRain: return "Matrix Rain"
        case .pixelDissolve: return "Pixel Dissolve"
        case .melt: return "Melt"
        case .ripple: return "Ripple"
        case .shatter: return "Shatter"
        case .curtain: return "Curtain"
        case .ghost: return "Ghost"
        case .roll: return "Roll"
        case .shutter: return "Shutter"
        case .flex: return "Flex"
        }
    }

    /// An SF Symbol name, available on macOS 13 except `macbook` (macOS 14), which the app's
    /// `SymbolCompat` swaps for `laptopcomputer` there. Resolve through it before showing one.
    public var symbol: String {
        switch self {
        case .duo: return "macbook"
        case .fade: return "circle.lefthalf.filled"
        case .iris: return "camera.aperture"
        case .tilt: return "rotate.3d"
        case .warp: return "wind"
        case .hologram: return "cube.transparent"
        case .blinds: return "blinds.horizontal.closed"
        case .eventHorizon: return "hurricane"
        case .tesseractFold: return "cube"
        case .glassPlane: return "rectangle.on.rectangle.angled"
        case .matrixRain: return "terminal"
        case .pixelDissolve: return "checkerboard.rectangle"
        case .melt: return "drop"
        case .ripple: return "water.waves"
        case .shatter: return "burst"
        case .curtain: return "curtains.closed"
        case .ghost: return "trapezoid.and.line.horizontal"
        case .roll: return "scroll"
        case .shutter: return "roller.shade.closed"
        case .flex: return "rectangle.compress.vertical"
        }
    }

    /// One plain sentence for the effect picker, short enough for three lines of a grid tile.
    public var summary: String {
        switch self {
        case .duo: return "Your desktop shrinks into the hinge as the lid closes."
        case .fade: return "Your desktop gently fades to black."
        case .iris: return "A circle closes in on your desktop, like a camera lens."
        case .tilt: return "Your desktop tips backwards and dims as the lid closes."
        case .warp: return "Your desktop streaks away like a jump to light speed."
        case .hologram: return "Your desktop flickers into a cyan hologram and fades out."
        case .blinds: return "Slats close one by one, like window blinds."
        case .eventHorizon: return "Your desktop swirls into a black hole."
        case .tesseractFold: return "Your desktop shrinks and turns inside a glowing tesseract."
        case .glassPlane: return "A frosted glass pane covers your desktop and darkens it."
        case .matrixRain: return "Green code rains down the screen and covers your desktop."
        case .pixelDissolve: return "Your desktop breaks into big pixels that fall away."
        case .melt: return "Your desktop drips down the screen like melting wax."
        case .ripple: return "Waves ripple out from the hinge and wash your desktop away."
        case .shatter: return "Your desktop cracks like glass and the pieces fall away."
        case .curtain: return "Your desktop draws to the middle like a pair of curtains."
        case .ghost: return "Your desktop tilts away behind the lid and softly blurs."
        case .roll: return "Your desktop rolls up like a poster, down to the hinge."
        case .shutter: return "Panels slide down and stack up like a roller shutter."
        case .flex: return "Your screen bends and squashes down onto the hinge."
        }
    }

    public var group: LidEffectGroup {
        LidEffectGroup.allCases.first(where: { $0.effects.contains(self) }) ?? .classic
    }
}
