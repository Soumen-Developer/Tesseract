import AppKit
import TesseractCore

/// Sets the macOS desktop picture (which the lock screen mirrors) to a still frame of the assigned video,
/// and restores the user's original pictures afterwards.
@MainActor
public enum SystemWallpaper {
    /// For each screen with an assigned video, remembers the current desktop image in `saved`
    /// (only if not already saved) and sets the video's still frame. Failures are logged, never thrown.
    public static func match(_ assignment: ScreenAssignment, library: VideoLibrary,
                             saved: inout [String: URL]) async {
        var logged = false
        for screen in NSScreen.screens {
            let key = WallpaperController.screenKey(screen)
            guard let id = assignment.resolve(screenKey: key),
                  let item = library.items.first(where: { $0.id == id }) else { continue }
            do {
                let still = try await library.stillFrameURL(for: item)
                if saved[key] == nil, let current = NSWorkspace.shared.desktopImageURL(for: screen) {
                    saved[key] = current
                }
                try NSWorkspace.shared.setDesktopImageURL(still, for: screen, options: [:])
            } catch {
                if !logged { NSLog("Tesseract: could not match system wallpaper: \(error)"); logged = true }
            }
        }
    }

    /// Puts back saved desktop images on the matching connected screens, then empties `saved`.
    /// Entries for screens that are no longer connected are dropped.
    public static func restore(saved: inout [String: URL]) {
        var logged = false
        for screen in NSScreen.screens {
            let key = WallpaperController.screenKey(screen)
            guard let url = saved[key], FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
            } catch {
                if !logged { NSLog("Tesseract: could not restore wallpaper: \(error)"); logged = true }
            }
        }
        saved.removeAll()
    }
}
