import Foundation

public enum NowPlayingCommand: Int, CaseIterable {
    case play = 0, pause = 1, toggle = 2, next = 4, previous = 5
}

/// What the island shows for the current player.
public struct NowPlayingInfo: Equatable {
    public var title: String
    public var artist: String?
    public var album: String?
    public var duration: Double?
    public var elapsed: Double?
    public var timestamp: Date?
    public var rate: Double
    public var isPlaying: Bool
    public var bundleID: String?
    public var commands: Set<NowPlayingCommand>
    public var canSeek: Bool
    public var artworkData: Data?
    public var artworkMIME: String?

    public init(title: String, artist: String? = nil, album: String? = nil, duration: Double? = nil,
                elapsed: Double? = nil, timestamp: Date? = nil, rate: Double = 0, isPlaying: Bool = false,
                bundleID: String? = nil, commands: Set<NowPlayingCommand> = [], canSeek: Bool = false,
                artworkData: Data? = nil, artworkMIME: String? = nil) {
        self.title = title; self.artist = artist; self.album = album; self.duration = duration
        self.elapsed = elapsed; self.timestamp = timestamp; self.rate = rate; self.isPlaying = isPlaying
        self.bundleID = bundleID; self.commands = commands; self.canSeek = canSeek
        self.artworkData = artworkData; self.artworkMIME = artworkMIME
    }

    /// Elapsed seconds at `now`: elapsed + rate * (now - timestamp), clamped to 0...duration.
    public func elapsed(at now: Date) -> Double? {
        guard let elapsed else { return nil }
        var value = elapsed
        if let timestamp, rate != 0 { value += rate * now.timeIntervalSince(timestamp) }
        if let duration, duration > 0 { value = min(value, duration) }
        return max(0, value)
    }
}

/// Reads the music helper's JSON-lines stream and keeps the merged state.
public struct NowPlayingStreamParser {
    public private(set) var current: NowPlayingInfo?
    private var raw: [String: Any] = [:]

    public init() {}

    /// Returns true when `current` changed.
    @discardableResult
    public mutating func consume(line: String) -> Bool {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              obj["type"] as? String == "data",
              let payload = obj["payload"] as? [String: Any] else { return false }
        let isDiff = (obj["diff"] as? Bool) ?? false
        if isDiff {
            for (k, v) in payload {
                if v is NSNull { raw.removeValue(forKey: k) } else { raw[k] = v }
            }
        } else {
            raw = payload.filter { !($0.value is NSNull) }
        }
        let next = Self.build(raw)
        guard next != current else { return false }
        current = next
        return true
    }

    private static func number(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    private static func string(_ v: Any?) -> String? {
        guard let s = v as? String, !s.isEmpty else { return nil }
        return s
    }

    private static func date(_ v: Any?) -> Date? {
        if let s = v as? String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s)
        }
        if let micros = number(v) { return Date(timeIntervalSince1970: micros / 1_000_000) }
        return nil
    }

    private static func build(_ p: [String: Any]) -> NowPlayingInfo? {
        guard let title = string(p["title"]) else { return nil }
        var info = NowPlayingInfo(title: title)
        info.artist = string(p["artist"])
        info.album = string(p["album"])
        info.duration = number(p["duration"]).flatMap { $0 > 0 ? $0 : nil }  // 0 means unknown
        info.elapsed = number(p["elapsedTime"])
        info.timestamp = date(p["timestamp"])
        info.rate = number(p["playbackRate"]) ?? 0
        info.isPlaying = (p["playing"] as? Bool) ?? false
        info.bundleID = string(p["parentApplicationBundleIdentifier"]) ?? string(p["bundleIdentifier"])
        if let list = p["supportedCommands"] as? [[String: Any]] {
            for item in list where (item["enabled"] as? Bool) == true {
                guard let id = number(item["id"]).map(Int.init) else { continue }
                if id == 24 { info.canSeek = true }
                else if let c = NowPlayingCommand(rawValue: id) { info.commands.insert(c) }
            }
        }
        if let b64 = string(p["artworkData"]), let d = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !d.isEmpty {
            info.artworkData = d
            info.artworkMIME = string(p["artworkMimeType"])
        }
        return info
    }
}
