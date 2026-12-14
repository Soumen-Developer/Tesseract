import Foundation

public enum TesseractCoreVersion {
    public static let string = "0.2.0"
}

public enum FitMode: String, Codable, CaseIterable {
    case fill, fit
}

public struct PauseRules: Codable, Equatable {
    public var whenCovered = true
    public var whenAsleep = true
    public var inLowPower = true
    public var onBattery = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        whenCovered = (try? c.decodeIfPresent(Bool.self, forKey: .whenCovered)) ?? true
        whenAsleep = (try? c.decodeIfPresent(Bool.self, forKey: .whenAsleep)) ?? true
        inLowPower = (try? c.decodeIfPresent(Bool.self, forKey: .inLowPower)) ?? true
        onBattery = (try? c.decodeIfPresent(Bool.self, forKey: .onBattery)) ?? false
    }
}

public struct ScreenAssignment: Codable, Equatable {
    public var allScreensVideoID: UUID?
    /// key = screen localizedName + "#" + CGDirectDisplayID
    public var perScreen: [String: UUID] = [:]
    public var usePerScreen = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        allScreensVideoID = (try? c.decodeIfPresent(UUID.self, forKey: .allScreensVideoID)) ?? nil
        perScreen = (try? c.decodeIfPresent([String: UUID].self, forKey: .perScreen)) ?? [:]
        usePerScreen = (try? c.decodeIfPresent(Bool.self, forKey: .usePerScreen)) ?? false
    }

    public func resolve(screenKey: String) -> UUID? {
        if usePerScreen, let id = perScreen[screenKey] { return id }
        return allScreensVideoID
    }
}

public struct LidSettings: Codable, Equatable {
    public static let thresholdRange: ClosedRange<Double> = 60...140
    public static let clearRange: ClosedRange<Double> = 1...5

    public var enabled = false
    public var mode: LidMode = .wallpaperOnly
    /// The one effect, shared by both modes.
    public var effect: LidEffect = .duo
    /// Off: the effect starts from the angle the lid last rested at. On: from `thresholdDegrees`.
    public var useFixedStart = false
    public var thresholdDegrees: Double = 100 {
        didSet {
            let c = min(max(thresholdDegrees, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound)
            if c != thresholdDegrees { thresholdDegrees = c }
        }
    }
    public var clearSeconds: Double = 2 {
        didSet {
            let c = min(max(clearSeconds, Self.clearRange.lowerBound), Self.clearRange.upperBound)
            if c != clearSeconds { clearSeconds = c }
        }
    }
    public var blur = true

    /// Legacy bridge onto `effect` for code not yet moved to `LidEffect`. Effects without a
    /// wallpaper preset read as `.duo`. Not stored: only `effect` is encoded.
    public var wallpaperPreset: WallpaperLidPreset {
        get { WallpaperLidPreset(rawValue: effect.name) ?? .duo }
        set { effect = LidEffect(newValue) }
    }

    /// Legacy bridge onto `effect`, as `wallpaperPreset`. Effects without a desktop preset read as `.duo`.
    public var desktopPreset: DesktopLidPreset {
        get { DesktopLidPreset(rawValue: effect.name) ?? .duo }
        set { effect = LidEffect(newValue) }
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, mode, effect, useFixedStart, thresholdDegrees, clearSeconds, blur
        // Decode-only: settings saved before the single effect.
        case wallpaperPreset, desktopPreset
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        mode = (try? c.decodeIfPresent(LidMode.self, forKey: .mode)) ?? .wallpaperOnly
        // `effect` if it is known, else migrate from `wallpaperPreset`, else `desktopPreset`, else Duo.
        // An unknown effect name (say, one saved by a newer version) throws in `LidEffect`'s decoder,
        // so `try?` turns it into nil and decoding falls through to the legacy fields, then `.duo`.
        if let effect = try? c.decodeIfPresent(LidEffect.self, forKey: .effect) {
            self.effect = effect
        } else if let legacy = try? c.decodeIfPresent(WallpaperLidPreset.self, forKey: .wallpaperPreset) {
            effect = LidEffect(legacy)
        } else if let legacy = try? c.decodeIfPresent(DesktopLidPreset.self, forKey: .desktopPreset) {
            effect = LidEffect(legacy)
        } else {
            effect = .duo
        }
        useFixedStart = (try? c.decodeIfPresent(Bool.self, forKey: .useFixedStart)) ?? false
        let rawThreshold = (try? c.decodeIfPresent(Double.self, forKey: .thresholdDegrees)) ?? 100
        thresholdDegrees = min(max(rawThreshold, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound)
        let rawClear = (try? c.decodeIfPresent(Double.self, forKey: .clearSeconds)) ?? 2
        clearSeconds = min(max(rawClear, Self.clearRange.lowerBound), Self.clearRange.upperBound)
        blur = (try? c.decodeIfPresent(Bool.self, forKey: .blur)) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(mode, forKey: .mode)
        try c.encode(effect, forKey: .effect)
        try c.encode(useFixedStart, forKey: .useFixedStart)
        try c.encode(thresholdDegrees, forKey: .thresholdDegrees)
        try c.encode(clearSeconds, forKey: .clearSeconds)
        try c.encode(blur, forKey: .blur)
    }
}

public struct TesseractSettings: Codable, Equatable {
    public static let speedRange: ClosedRange<Double> = 0.5...2.0

    public var wallpaperEnabled = true
    public var assignment = ScreenAssignment()
    public var fit: FitMode = .fill
    public var speed: Double = 1.0 {
        didSet {
            let clamped = min(max(speed, Self.speedRange.lowerBound), Self.speedRange.upperBound)
            if clamped != speed { speed = clamped }
        }
    }
    /// The slideshow interval; 0 = off; allowed values `SlideshowSettings.intervalChoices`.
    public var rotateMinutes = 0
    /// Which items the slideshow cycles through, shuffle and transition.
    public var slideshow = SlideshowSettings()
    /// Options for each picture in the library (no entry = defaults). Stored keyed by the id's string.
    public var pictureOptions: [UUID: PictureOptions] = [:]
    public var matchLockScreen = true
    public var optimizeOnImport = true
    public var pause = PauseRules()
    public var userPaused = false
    public var onboardingDone = false
    public var savedSystemWallpapers: [String: URL] = [:]
    public var lid = LidSettings()
    public var schemaVersion = 1

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        wallpaperEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .wallpaperEnabled)) ?? true
        assignment = (try? c.decodeIfPresent(ScreenAssignment.self, forKey: .assignment)) ?? ScreenAssignment()
        fit = (try? c.decodeIfPresent(FitMode.self, forKey: .fit)) ?? .fill
        let rawSpeed = (try? c.decodeIfPresent(Double.self, forKey: .speed)) ?? 1.0
        speed = min(max(rawSpeed, Self.speedRange.lowerBound), Self.speedRange.upperBound)
        rotateMinutes = (try? c.decodeIfPresent(Int.self, forKey: .rotateMinutes)) ?? 0
        matchLockScreen = (try? c.decodeIfPresent(Bool.self, forKey: .matchLockScreen)) ?? true
        optimizeOnImport = (try? c.decodeIfPresent(Bool.self, forKey: .optimizeOnImport)) ?? true
        pause = (try? c.decodeIfPresent(PauseRules.self, forKey: .pause)) ?? PauseRules()
        userPaused = (try? c.decodeIfPresent(Bool.self, forKey: .userPaused)) ?? false
        onboardingDone = (try? c.decodeIfPresent(Bool.self, forKey: .onboardingDone)) ?? false
        savedSystemWallpapers = (try? c.decodeIfPresent([String: URL].self, forKey: .savedSystemWallpapers)) ?? [:]
        lid = (try? c.decodeIfPresent(LidSettings.self, forKey: .lid)) ?? LidSettings()
        schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? 1
        slideshow = (try? c.decodeIfPresent(SlideshowSettings.self, forKey: .slideshow)) ?? SlideshowSettings()
        let options = (try? c.decodeIfPresent([String: PictureOptions].self, forKey: .pictureOptions)) ?? [:]
        pictureOptions = [:]
        for (key, value) in options {
            if let id = UUID(uuidString: key) { pictureOptions[id] = value }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case wallpaperEnabled, assignment, fit, speed, rotateMinutes, slideshow, pictureOptions, matchLockScreen,
             optimizeOnImport, pause, userPaused, onboardingDone, savedSystemWallpapers, lid, schemaVersion
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(wallpaperEnabled, forKey: .wallpaperEnabled)
        try c.encode(assignment, forKey: .assignment)
        try c.encode(fit, forKey: .fit)
        try c.encode(speed, forKey: .speed)
        try c.encode(rotateMinutes, forKey: .rotateMinutes)
        try c.encode(slideshow, forKey: .slideshow)
        // A [UUID: _] dictionary would encode as a flat array; keys as strings keep it readable.
        var options: [String: PictureOptions] = [:]
        for (id, value) in pictureOptions { options[id.uuidString] = value }
        try c.encode(options, forKey: .pictureOptions)
        try c.encode(matchLockScreen, forKey: .matchLockScreen)
        try c.encode(optimizeOnImport, forKey: .optimizeOnImport)
        try c.encode(pause, forKey: .pause)
        try c.encode(userPaused, forKey: .userPaused)
        try c.encode(onboardingDone, forKey: .onboardingDone)
        try c.encode(savedSystemWallpapers, forKey: .savedSystemWallpapers)
        try c.encode(lid, forKey: .lid)
        try c.encode(schemaVersion, forKey: .schemaVersion)
    }

    /// The options for picture `id` (defaults when none are stored).
    public func options(for id: UUID) -> PictureOptions {
        pictureOptions[id] ?? PictureOptions()
    }
}
