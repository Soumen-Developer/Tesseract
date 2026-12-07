import AppKit
import TesseractCore

/// Sets the macOS desktop picture (which the lock screen mirrors) to a still frame of the assigned video,
/// and restores the user's original pictures afterwards.
@MainActor
public enum SystemWallpaper {
    /// For each screen with an assigned video, sets the video's still frame as the desktop image.
    /// Returns `saved` updated with the screen's previous image, recorded only when it was not already
    /// saved, is not a Tesseract-owned image, and the new image was set successfully.
    /// Failures are logged once, never thrown.
    public static func match(_ assignment: ScreenAssignment, library: VideoLibrary,
                             saved: [String: URL]) async -> [String: URL] {
        // Phase 1: all awaits, no shared mutable state.
        var stills: [(screen: NSScreen, key: String, url: URL)] = []
        var logged = false
        for screen in NSScreen.screens {
            let key = WallpaperController.screenKey(screen)
            guard let id = assignment.resolve(screenKey: key),
                  let item = library.items.first(where: { $0.id == id }) else { continue }
            do {
                stills.append((screen, key, try await library.stillFrameURL(for: item)))
            } catch {
                if !logged { NSLog("Tesseract: could not match system wallpaper: \(error)"); logged = true }
            }
        }
        // Phase 2: synchronous.
        var result = saved
        for entry in stills {
            let current = NSWorkspace.shared.desktopImageURL(for: entry.screen)
            do {
                try NSWorkspace.shared.setDesktopImageURL(entry.url, for: entry.screen, options: [:])
            } catch {
                if !logged { NSLog("Tesseract: could not match system wallpaper: \(error)"); logged = true }
                continue
            }
            if result[entry.key] == nil, let current,
               !WallpaperOwnership.isOwnedImage(current, libraryRoot: library.root) {
                result[entry.key] = current
            }
        }
        return result
    }

    /// The macOS default desktop picture, used when a screen's original can't be recovered.
    static let defaultDesktop = URL(fileURLWithPath: "/System/Library/CoreServices/DefaultDesktop.heic")

    /// Puts back saved desktop images on the matching connected screens. The caller clears its own map.
    /// Entries for screens that are no longer connected are dropped by the caller.
    ///
    /// A connected screen with no saved entry (or whose saved file is gone) whose current desktop image is
    /// owned by Tesseract (or the old LiveWallpaper prototype), per `WallpaperOwnership.isOwnedImage(_:libraryRoot:)`, falls back to
    /// the macOS default desktop picture, if that file exists, so a stale still frame is never left behind.
    /// `libraryRoot` is the video library's folder (`VideoLibrary.root`). `onlyKeys` limits the restore
    /// to those screen keys (nil = every connected screen); the caller then removes just those keys.
    public static func restore(saved: [String: URL], libraryRoot: URL, onlyKeys: Set<String>? = nil) {
        var logged = false
        let fm = FileManager.default
        for screen in NSScreen.screens {
            let key = WallpaperController.screenKey(screen)
            if let onlyKeys, !onlyKeys.contains(key) { continue }
            let target: URL
            if let url = saved[key], fm.fileExists(atPath: url.path) {
                target = url
            } else {
                guard let current = NSWorkspace.shared.desktopImageURL(for: screen),
                      WallpaperOwnership.isOwnedImage(current, libraryRoot: libraryRoot),
                      fm.fileExists(atPath: defaultDesktop.path) else { continue }
                target = defaultDesktop
            }
            do {
                try NSWorkspace.shared.setDesktopImageURL(target, for: screen, options: [:])
            } catch {
                if !logged { NSLog("Tesseract: could not restore wallpaper: \(error)"); logged = true }
            }
        }
    }
}
