import Foundation

public enum IslandScreenChoice: String, Codable, CaseIterable {
    case automatic, main, all
}

public struct IslandSettings: Codable, Equatable {
    public static let hoverDelayRange: ClosedRange<Double> = 0.1...1

    public var enabled = true
    public var screen: IslandScreenChoice = .automatic
    public var openOnHover = true
    public var hoverDelay: Double = 0.3 {
        didSet {
            let c = min(max(hoverDelay, Self.hoverDelayRange.lowerBound), Self.hoverDelayRange.upperBound)
            if c != hoverDelay { hoverDelay = c }
        }
    }
    public var nowPlaying = true
    public var batteryAlerts = true
    public var bluetoothAlerts = false
    public var wifiAlerts = true
    public var timer = true

    private enum CodingKeys: String, CodingKey {
        case enabled, screen, openOnHover, hoverDelay, nowPlaying, batteryAlerts, bluetoothAlerts, wifiAlerts, timer
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        screen = (try? c.decodeIfPresent(IslandScreenChoice.self, forKey: .screen)) ?? .automatic
        openOnHover = (try? c.decodeIfPresent(Bool.self, forKey: .openOnHover)) ?? true
        let rawDelay = (try? c.decodeIfPresent(Double.self, forKey: .hoverDelay)) ?? 0.3
        hoverDelay = min(max(rawDelay, Self.hoverDelayRange.lowerBound), Self.hoverDelayRange.upperBound)
        nowPlaying = (try? c.decodeIfPresent(Bool.self, forKey: .nowPlaying)) ?? true
        batteryAlerts = (try? c.decodeIfPresent(Bool.self, forKey: .batteryAlerts)) ?? true
        bluetoothAlerts = (try? c.decodeIfPresent(Bool.self, forKey: .bluetoothAlerts)) ?? false
        wifiAlerts = (try? c.decodeIfPresent(Bool.self, forKey: .wifiAlerts)) ?? true
        timer = (try? c.decodeIfPresent(Bool.self, forKey: .timer)) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(screen, forKey: .screen)
        try c.encode(openOnHover, forKey: .openOnHover)
        try c.encode(hoverDelay, forKey: .hoverDelay)
        try c.encode(nowPlaying, forKey: .nowPlaying)
        try c.encode(batteryAlerts, forKey: .batteryAlerts)
        try c.encode(bluetoothAlerts, forKey: .bluetoothAlerts)
        try c.encode(wifiAlerts, forKey: .wifiAlerts)
        try c.encode(timer, forKey: .timer)
    }
}
