import Foundation

/// Where a picture goes on its screen.
public enum PicturePlacement: String, Codable, CaseIterable, Sendable {
    /// Covers the screen, cropping the overflow equally on both sides.
    case fill
    /// Shows the whole picture, with bars (`PictureBackdrop`).
    case fit
    /// Scaled to the screen, ignoring its aspect ratio.
    case stretch
    /// At its own pixel size, in the middle, with bars around it.
    case center
    /// Repeated from the top-left corner at its own pixel size.
    case tile
}

/// What fills the bars of a `fit` or `center` picture.
public enum PictureBackdrop: String, Codable, CaseIterable, Sendable {
    case black
    /// A blurred, darkened copy of the picture, filling the screen.
    case blurredFill
}

/// A slow zoom and pan ("Ken Burns"), run by Core Animation on the render server.
public enum PictureMotion: String, Codable, CaseIterable, Sendable {
    case off, subtle, medium

    /// Scale at the far end of the zoom (1 = none).
    public var scale: Double {
        switch self {
        case .off: return 1
        case .subtle: return 1.05
        case .medium: return 1.10
        }
    }

    /// Pan at the far end, as a fraction of the screen's width (half that vertically).
    public var pan: Double {
        switch self {
        case .off: return 0
        case .subtle: return 0.02
        case .medium: return 0.04
        }
    }

    /// Seconds for one way of the zoom (it then reverses).
    public var duration: Double {
        switch self {
        case .off: return 0
        case .subtle: return 45
        case .medium: return 30
        }
    }
}

/// An sRGB colour, each channel 0...1 (clamped when set or decoded).
public struct RGBColor: Codable, Equatable, Hashable, Sendable {
    public var red: Double { didSet { red = Self.clamp(red) } }
    public var green: Double { didSet { green = Self.clamp(green) } }
    public var blue: Double { didSet { blue = Self.clamp(blue) } }

    public init(red: Double, green: Double, blue: Double) {
        self.red = Self.clamp(red)
        self.green = Self.clamp(green)
        self.blue = Self.clamp(blue)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(red: (try? c.decodeIfPresent(Double.self, forKey: .red)) ?? 0,
                  green: (try? c.decodeIfPresent(Double.self, forKey: .green)) ?? 0,
                  blue: (try? c.decodeIfPresent(Double.self, forKey: .blue)) ?? 0)
    }

    private static func clamp(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
}

/// How one picture is shown. Dim, blur and tint are baked once into the shown image, never live
/// filters. Ranges are clamped when set or decoded; unknown values fall back per field.
public struct PictureOptions: Codable, Equatable, Hashable, Sendable {
    public static let dimRange: ClosedRange<Double> = 0...0.6
    /// Points (multiplied by the screen's backing scale when baked).
    public static let blurRange: ClosedRange<Double> = 0...30
    public static let tintStrengthRange: ClosedRange<Double> = 0...0.5

    public var placement: PicturePlacement = .fill
    /// Bars for `fit` and `center`.
    public var backdrop: PictureBackdrop = .blurredFill
    public var dim: Double = 0 { didSet { dim = Self.clamp(dim, Self.dimRange) } }
    public var blur: Double = 0 { didSet { blur = Self.clamp(blur, Self.blurRange) } }
    public var tint: RGBColor?
    public var tintStrength: Double = 0.2 {
        didSet { tintStrength = Self.clamp(tintStrength, Self.tintStrengthRange) }
    }
    public var motion: PictureMotion = .off

    public init() {}

    /// Nothing to bake: fill, no dim, blur or tint (motion doesn't change the image).
    public var isPlain: Bool {
        placement == .fill && dim == 0 && blur == 0 && (tint == nil || tintStrength == 0)
    }

    /// The bars of this placement are filled (fit and center only).
    public var hasBars: Bool { placement == .fit || placement == .center }

    private enum CodingKeys: String, CodingKey {
        case placement, backdrop, dim, blur, tint, tintStrength, motion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        placement = (try? c.decodeIfPresent(PicturePlacement.self, forKey: .placement)) ?? .fill
        backdrop = (try? c.decodeIfPresent(PictureBackdrop.self, forKey: .backdrop)) ?? .blurredFill
        dim = Self.clamp((try? c.decodeIfPresent(Double.self, forKey: .dim)) ?? 0, Self.dimRange)
        blur = Self.clamp((try? c.decodeIfPresent(Double.self, forKey: .blur)) ?? 0, Self.blurRange)
        tint = (try? c.decodeIfPresent(RGBColor.self, forKey: .tint)) ?? nil
        tintStrength = Self.clamp((try? c.decodeIfPresent(Double.self, forKey: .tintStrength)) ?? 0.2,
                                  Self.tintStrengthRange)
        motion = (try? c.decodeIfPresent(PictureMotion.self, forKey: .motion)) ?? .off
    }

    private static func clamp(_ v: Double, _ range: ClosedRange<Double>) -> Double {
        guard v.isFinite else { return range.lowerBound }
        return min(max(v, range.lowerBound), range.upperBound)
    }
}

/// The crossfade or cut between slideshow items.
public enum SlideTransition: String, Codable, CaseIterable, Sendable {
    case none, crossfade
}

/// The slideshow ("Change wallpaper every …"): which items, in order or shuffled, and the
/// transition. The interval is `TesseractSettings.rotateMinutes`.
public struct SlideshowSettings: Codable, Equatable, Sendable {
    /// The crossfade's length.
    public static let crossfadeSeconds: Double = 0.8
    /// Minutes offered for the interval (0 = off).
    public static let intervalChoices = [0, 1, 3, 5, 15, 30, 60]

    /// The items to cycle through; empty means the whole library.
    public var items: [UUID] = []
    public var shuffle = false
    public var transition: SlideTransition = .crossfade

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case items, shuffle, transition
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decodeIfPresent([UUID].self, forKey: .items)) ?? []
        shuffle = (try? c.decodeIfPresent(Bool.self, forKey: .shuffle)) ?? false
        transition = (try? c.decodeIfPresent(SlideTransition.self, forKey: .transition)) ?? .crossfade
    }

    /// The ids to cycle through: the chosen items still in `library` (in their chosen order), or,
    /// when none is chosen or left, the whole library.
    public func pool(library: [UUID]) -> [UUID] {
        let present = Set(library)
        let chosen = items.filter { present.contains($0) }
        return chosen.isEmpty ? library : chosen
    }
}

/// Picks the next slideshow item. In order: the one after the current, wrapping around. Shuffled:
/// a shuffled round of every item, each shown once before any repeats (the first round leaves out
/// the item already on screen), never the same item twice
/// in a row (also across rounds); items added to or removed from the pool mid-round join or leave
/// the round in progress. Not persisted (a relaunch starts a new round).
public struct SlideshowDeck: Sendable {
    /// Still to come this round (shuffled; drawn from the end).
    private var remaining: [UUID] = []
    /// The pool the round was dealt from.
    private var dealt: Set<UUID> = []

    public init() {}

    public mutating func next(after current: UUID?, pool: [UUID], shuffle: Bool) -> UUID? {
        var rng = SystemRandomNumberGenerator()
        return next(after: current, pool: pool, shuffle: shuffle, using: &rng)
    }

    public mutating func next<G: RandomNumberGenerator>(after current: UUID?, pool: [UUID], shuffle: Bool,
                                                        using rng: inout G) -> UUID? {
        guard !pool.isEmpty else {
            remaining = []
            dealt = []
            return nil
        }
        guard shuffle else {
            remaining = []
            dealt = []
            guard let current, let index = pool.firstIndex(of: current) else { return pool[0] }
            return pool[(index + 1) % pool.count]
        }
        guard pool.count > 1 else { return pool[0] }
        let members = Set(pool)
        if dealt.isEmpty {
            // The first round: every item except the one already on screen (it has been seen).
            remaining = pool.filter { $0 != current }.shuffled(using: &rng)
        } else {
            // Follow the pool: drop items that left it, add new ones to this round.
            remaining.removeAll { !members.contains($0) }
            let added = pool.filter { !dealt.contains($0) }
            if !added.isEmpty {
                remaining.append(contentsOf: added)
                remaining.shuffle(using: &rng)
            }
        }
        dealt = members
        if remaining.isEmpty || remaining == [current] {
            // A new round of every item.
            remaining = pool.shuffled(using: &rng)
        }
        // Never the current item twice in a row: it goes to the back of the round instead.
        if remaining.last == current { remaining.swapAt(0, remaining.count - 1) }
        return remaining.popLast()
    }
}
