import Foundation
import TesseractCore

/// Spotify and Music without the helper: listens for their distributed notifications (no permission
/// needed) and turns each into a `NowPlayingInfo`. Controls are AppleScript (see `runAppleScript`).
@MainActor
public final class FallbackSource {
    static let notifications: [(name: String, player: FallbackPlayer)] = [
        ("com.spotify.client.PlaybackStateChanged", .spotify),
        ("com.apple.Music.playerInfo", .music),
    ]

    private var tokens: [NSObjectProtocol] = []
    private let onUpdate: (FallbackPlayer, [AnyHashable: Any]) -> Void

    public init(onUpdate: @escaping (FallbackPlayer, [AnyHashable: Any]) -> Void) {
        self.onUpdate = onUpdate
    }

    public var isObserving: Bool { !tokens.isEmpty }

    public func start() {
        guard tokens.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        for (name, player) in Self.notifications {
            let token = center.addObserver(forName: NSNotification.Name(name), object: nil, queue: .main) { [weak self] note in
                let userInfo = note.userInfo ?? [:]
                MainActor.assumeIsolated { self?.onUpdate(player, userInfo) }
            }
            tokens.append(token)
        }
    }

    public func stop() {
        let center = DistributedNotificationCenter.default()
        for token in tokens { center.removeObserver(token) }
        tokens = []
    }

    /// Runs one control script off the main actor. The first call to an app makes macOS ask the user
    /// ("Tesseract wants to control Spotify"). True if the script ran without error.
    public nonisolated static func runAppleScript(player: FallbackPlayer, command: NowPlayingCommand) async -> Bool {
        guard let source = FallbackNowPlaying.script(for: command, player: player) else { return false }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var error: NSDictionary?
                let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
                continuation.resume(returning: result != nil && error == nil)
            }
        }
    }
}
