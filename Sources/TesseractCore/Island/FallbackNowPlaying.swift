import Foundation

/// The two players the fallback source can follow without the music helper.
public enum FallbackPlayer: String, CaseIterable, Sendable {
    case spotify = "com.spotify.client"
    case music = "com.apple.Music"
}

/// Turns the distributed-notification `userInfo` of Spotify (`com.spotify.client.PlaybackStateChanged`)
/// and Music (`com.apple.Music.playerInfo`) into a `NowPlayingInfo`.
public enum FallbackNowPlaying {
    public static let commands: Set<NowPlayingCommand> = [.toggle, .next, .previous]

    public static func info(from userInfo: [AnyHashable: Any], player: FallbackPlayer, now: Date) -> NowPlayingInfo? {
        guard let title = string(userInfo["Name"]) else { return nil }
        let state = string(userInfo["Player State"])
        guard state == "Playing" || state == "Paused" else { return nil }  // Stopped or unknown: nothing to show
        let playing = state == "Playing"
        var info = NowPlayingInfo(title: title)
        info.artist = string(userInfo["Artist"])
        info.album = string(userInfo["Album"])
        info.isPlaying = playing
        info.rate = playing ? 1 : 0
        info.bundleID = player.rawValue
        info.commands = commands
        switch player {
        case .spotify:
            info.duration = number(userInfo["Duration"]).flatMap { $0 > 0 ? $0 / 1000 : nil }
            if let position = number(userInfo["Playback Position"]) {
                info.elapsed = max(0, position)
                info.timestamp = now
                info.canSeek = true
            }
        case .music:
            info.duration = number(userInfo["Total Time"]).flatMap { $0 > 0 ? $0 / 1000 : nil }
        }
        return info
    }

    /// The AppleScript for a control, or nil if the fallback has no such control.
    public static func script(for command: NowPlayingCommand, player: FallbackPlayer) -> String? {
        let verb: String
        switch command {
        case .toggle: verb = "playpause"
        case .next: verb = "next track"
        case .previous: verb = "previous track"
        case .play, .pause: return nil
        }
        return "tell application id \"\(player.rawValue)\" to \(verb)"
    }

    /// The AppleScript that moves Spotify's playhead. Only Spotify exposes `player position` without a
    /// per-track query, so Music gets nil. The number is plain decimal, whatever the locale.
    public static func seekScript(toSeconds seconds: Double, player: FallbackPlayer) -> String? {
        guard player == .spotify, seconds.isFinite else { return nil }
        let value = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), max(0, seconds))
        return "tell application id \"\(player.rawValue)\" to set player position to \(value)"
    }

    private static func string(_ v: Any?) -> String? {
        guard let s = v as? String, !s.isEmpty else { return nil }
        return s
    }

    private static func number(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue.isFinite ? n.doubleValue : nil
    }
}
