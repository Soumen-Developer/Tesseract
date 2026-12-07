import Foundation

public enum TesseractCoreVersion {
    public static let string = "0.1.0"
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
    /// 0 = off; allowed values 0/5/15/30/60.
    public var rotateMinutes = 0
    public var matchLockScreen = true
    public var optimizeOnImport = true
    public var pause = PauseRules()
    public var userPaused = false
    public var onboardingDone = false
    public var savedSystemWallpapers: [String: URL] = [:]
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
        schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? 1
    }
}
