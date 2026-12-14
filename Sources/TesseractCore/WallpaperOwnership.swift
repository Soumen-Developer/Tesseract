import Foundation

public enum WallpaperOwnership {
    /// True for images Tesseract (or the old LiveWallpaper prototype) produced, which must never be
    /// recorded as the user's original wallpaper.
    public static func isOwnedImage(_ url: URL, libraryRoot: URL) -> Bool {
        let file = url.standardizedFileURL.resolvingSymlinksInPath()
        let root = libraryRoot.standardizedFileURL.resolvingSymlinksInPath()
        let name = file.lastPathComponent
        // A video's still frame, or a stored picture (shown as the system wallpaper as it is).
        if name.hasSuffix("-still.jpg") || name.contains("-picture."),
           file.deletingLastPathComponent().path == root.path { return true }
        let legacy = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LiveWallpaper", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        return file.path.hasPrefix(legacy.path + "/")
    }
}
