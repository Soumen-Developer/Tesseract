import Foundation

/// The app's launch arguments: which are known, which make a one-shot run (do a job, then quit,
/// never starting the wallpaper), and the `--help` text. Values that follow a flag (an effect
/// name, a directory, a number) are not flags; only words starting with `--` are checked, so the
/// system's own single-dash arguments (`-NSDocumentRevisionsDebugMode`, `-psn_…`) pass.
public enum LaunchArguments {
    /// Every flag the app reads. `install.sh` and `scripts/lid-perf.sh` pass `--background`; an
    /// Open at login launch passes none.
    public static let known: Set<String> = [
        "--background", "--start-paused", "--restore-wallpaper-and-quit", "--render-screenshots",
        "--render-lid-frames", "--lid-diagnostics", "--lid-demo", "--lid-demo-mode", "--lid-demo-duration",
        "--lid-perf", "--now-playing-check", "--help",
    ]

    /// Flags that run a job and quit without starting the wallpaper, so they may run beside the
    /// running app.
    public static let oneShot: Set<String> = [
        "--restore-wallpaper-and-quit", "--render-screenshots", "--render-lid-frames", "--lid-diagnostics",
        "--now-playing-check",
    ]

    /// `-h` or `--help` among the arguments (not counting the program's path).
    public static func wantsHelp(_ arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0 == "--help" || $0 == "-h" }
    }

    /// The `--` words that aren't known flags, in order.
    public static func unknownFlags(_ arguments: [String]) -> [String] {
        arguments.dropFirst().filter { $0.hasPrefix("--") && !known.contains($0) }
    }

    /// A one-shot run (see `oneShot`).
    public static func isOneShot(_ arguments: [String]) -> Bool {
        arguments.dropFirst().contains { oneShot.contains($0) }
    }

    public static let help = """
    Usage: Tesseract [options]

    Tesseract is a menu-bar app; open it from Finder or with `open -a Tesseract`. From a shell,
    use `open -a Tesseract --args <options>` while it isn't running.

      --background                     Start without opening any window.
      --start-paused                   Start paused for this session only.
      --restore-wallpaper-and-quit     Put the original wallpapers back, turn off Open at login, quit.
      --render-screenshots <dir>       Draw the settings pages into <dir>/*.png, then quit.
      --render-lid-frames <effect> <dir> [image] [p,p,…]
                                       Draw a lid effect at a few progress values into <dir>, then quit.
      --lid-diagnostics                Print the lid angle and the effect's progress for 10 s, then quit.
      --now-playing-check              Check the music helper (found, self-test, what is playing; no titles), then quit.
      --lid-demo [effect]              Play a lid effect demo on the wallpaper once started.
      --lid-demo-mode desktop          With --lid-demo: on the whole desktop.
      --lid-demo-duration <s>          With --lid-demo: the sweep's length, 1 to 20 s (default 3).
      --lid-perf                       Log smoothness numbers for every lid effect session.
      -h, --help                       Show this help and quit.
    """
}
