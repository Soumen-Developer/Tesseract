# Tesseract Stage 1 (Core, Live Wallpaper, Settings, Install) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship Tesseract v0.1.0. It's a menu-bar macOS app with these parts:
- a video library that accepts any video
- live wallpapers that save resources
- a glass-style settings window
- a first-run guide
- an icon, a logo and a README
- signed releases
- a one-command install

It's published at `Soumen-Developer/Tesseract`, and it replaces the one-file LiveWallpaper player.

**Architecture:**
- **Package:** one Swift package. Two libraries: `TesseractCore` (pure logic, unit-tested) and `Wallpaper` (AppKit/AVFoundation). One executable target, `TesseractApp` (product `Tesseract`), with the SwiftUI and AppKit shell.
- **State:** a single `@MainActor AppState` owns `TesseractSettings` (Codable, stored in UserDefaults) and the `VideoLibrary`.
- **Updates:** `WallpaperController` watches `AppState` and applies changes.
- **Packaging:** shell scripts build the `.app` bundle. GitHub Actions builds, tests and releases.

**Tech Stack:**
- Swift 6 toolchain in Swift 5 language mode, Xcode 27.2 locally.
- SwiftUI and AppKit, AVFoundation, ServiceManagement (`SMAppService`), XCTest.
- Shell scripts, `codesign`, `iconutil` and `gh`.

**Spec:** `docs/superpowers/specs/2026-12-07-tesseract-design.md`. Stage 1 covers its Live wallpapers, UI, Resource budget (idle and playing rows), Packaging and install, and Brand sections. Lid effects and the Island are stages 2 and 3, with separate plans.

## Global Constraints

- **Minimum macOS:** `platforms: [.macOS(.v13)]`. Every API newer than 13 must be behind `if #available`.
- **Universal binary:** `--arch arm64 --arch x86_64`.
- **Bundle details:** bundle id `io.github.soumen-developer.tesseract`, display name `Tesseract`, version `0.1.0`, `LSUIElement = true`.
- **Licence:** GPL-3.0-only. Credits go in `ATTRIBUTION.md`.
- **Storage:** `~/Library/Application Support/Tesseract/Library/` holds the videos, the `<id>.jpg` thumbnails and `library.json`.
- **Optimizing on import** (default on):
  - HEVC, longest side no bigger than the largest screen in pixels, rounded to an even number.
  - At most 30 fps, no audio.
  - A source smaller than the target isn't upscaled.
- **Default pause rules:**

  | Rule | Default |
  |---|---|
  | Covered | on |
  | Sleep/lock | on |
  | Low Power Mode | on |
  | On battery | **off** |

  Full screen is handled by the covered rule.
- **Resource budget** (M3 Air):
  - Idle (paused or covered): about 0% CPU and under 60 MB RAM.
  - Playing: 3% CPU or less in Tesseract.
- **Glass styling:** `.glassEffect()` only inside `#if compiler(>=6.2)` and `if #available(macOS 26, *)`, with `NSVisualEffectView` as the fallback.
- **Signing:** identity `Tesseract Self-Signed`, with an ad-hoc fallback. Repo secrets `SIGNING_CERT_P12` (base64) and `SIGNING_CERT_PASSWORD`.
- **Permissions:** asked for only when a feature needs them. Stage 1 needs none.
- **Commits:** no Claude attribution lines (owner rule). Commits are made with the owner's own git identity.
- **Stage 1 UI:** don't show Lid Effects or Island pages or toggles. Stages 2 and 3 add them.

## Review Focus

1. **A video AVFoundation can't play, or a non-video file, is dropped on the library.** Expected: a friendly error, no crash, and no partial file left behind. Tested in Task 3.
2. **`library.json` is missing or corrupt, or lists files that were deleted.** Expected: the library loads, skips the missing entries and keeps working. Tested in Task 3.
3. **A screen is unplugged or plugged in while playing.** Expected: windows are rebuilt for the current screens, and a per-screen assignment for a missing screen falls back to the "all screens" video. Tested via `ScreenAssignment.resolve` in Task 2.
4. **The video currently set as wallpaper is deleted.** Expected: the wallpaper switches to the next video, or turns off cleanly when none is left. The original system wallpaper is restored. Tested in Task 3 (`removing current selection`) and Task 6.
5. **Settings saved by a future or older version** (unknown or missing keys). Expected: decoding falls back to defaults field by field instead of resetting everything. Tested in Task 2.

---

## File Structure

```
tesseract/
  Package.swift
  LICENSE  README.md  AGENTS.md  CLAUDE.md  ATTRIBUTION.md  CHANGELOG.md  .gitignore
  Sources/TesseractCore/
    Settings.swift            TesseractSettings, PauseRules, FitMode, ScreenAssignment
    SettingsStore.swift       load/save to UserDefaults, field-tolerant decoding
    VideoItem.swift           VideoItem model
    VideoLibrary.swift        library.json persistence, import/remove, thumbnails
    VideoOptimizer.swift      target size math + AVAssetExportSession HEVC export
    PlaybackPolicy.swift      pure shouldPlay(...) decision
    ResourceSampler.swift     task_info CPU% / memory
  Sources/Wallpaper/
    WallpaperController.swift desktop windows, shared players, pause wiring
    WallpaperWindow.swift     one desktop-level window + AVPlayerLayer
    SystemWallpaper.swift     still frame, save/restore originals
  Sources/TesseractApp/
    main.swift                NSApplication bootstrap (accessory)
    AppDelegate.swift         lifecycle, status item, menu
    AppState.swift            @MainActor ObservableObject, owns settings + library + controller
    LoginItem.swift           SMAppService wrapper
    Brand/TesseractMark.swift vector logo drawing (app UI + menu-bar template image)
    UI/Glass.swift            GlassBackground / glassCard modifier
    UI/SettingsWindow.swift   window controller + sidebar
    UI/GeneralPage.swift  UI/WallpaperPage.swift  UI/AdvancedPage.swift  UI/AboutPage.swift
    UI/OnboardingView.swift
  Tests/TesseractCoreTests/
    SettingsTests.swift  LibraryTests.swift  OptimizerTests.swift  PolicyTests.swift
    ResourceSamplerTests.swift  TestVideo.swift (AVAssetWriter fixture generator)
  Resources/AppIcon.icns
  scripts/
    build.sh  install.sh  make-icon.swift  create-signing-cert.sh
  .github/workflows/ci.yml  .github/workflows/release.yml
  docs/assets/ (logo.png, icon.png, screenshots)
```

---

### Task 1: Scaffold package, licence, git

**Files:**
- Create: `Package.swift`, `.gitignore`, `LICENSE` (the GPL-3.0 text, from `gh api licenses/gpl-3.0 --jq .body`)
- Create: `Sources/TesseractCore/Settings.swift` (stub), `Sources/Wallpaper/WallpaperController.swift` (stub), `Sources/TesseractApp/main.swift` (stub)
- Test: `Tests/TesseractCoreTests/SettingsTests.swift`

**Interfaces:**
- Produces: targets `TesseractCore`, `Wallpaper` (depends on Core) and `TesseractApp` (depends on both, product `Tesseract`). All use `swiftSettings: [.swiftLanguageMode(.v5)]`. No SwiftPM resources: SwiftPM puts resource bundles at the `.app` root, which breaks signing. The icon lives at top-level `Resources/AppIcon.icns` and `build.sh` copies it. The logo is drawn in code.

- [ ] **Step 1:** Write `Package.swift` with `// swift-tools-version: 6.0`, `platforms: [.macOS(.v13)]`, the targets above and the test target `TesseractCoreTests` (depends on `TesseractCore`).
- [ ] **Step 2:** Add a placeholder test, `func testPackageBuilds() { XCTAssertTrue(true) }`.
- [ ] **Step 3:** Run `swift build && swift test`. Expected: `Executed 1 test, with 0 failures`.
- [ ] **Step 4:** Run `git init -b main`. The `.gitignore` covers `.build/`, `dist/`, `*.p12`, `.DS_Store` and `.swiftpm/`.
- [ ] **Step 5:** Commit: `chore: scaffold Tesseract package (GPL-3.0)`.

### Task 2: Settings model and store

**Files:**
- Modify: `Sources/TesseractCore/Settings.swift`
- Create: `Sources/TesseractCore/SettingsStore.swift`
- Test: `Tests/TesseractCoreTests/SettingsTests.swift`

**Interfaces:**
- Produces:
  - `public enum FitMode: String, Codable, CaseIterable { case fill, fit }`
  - `public struct PauseRules: Codable, Equatable { var whenCovered = true, whenAsleep = true, inLowPower = true, onBattery = false }`
  - `public struct ScreenAssignment: Codable, Equatable { var allScreensVideoID: UUID?; var perScreen: [String: UUID] /* key = screen localizedName + "#" + CGDirectDisplayID */; var usePerScreen = false }`
    - `func resolve(screenKey: String) -> UUID?`: returns `perScreen[key]` when `usePerScreen` and the key exists, otherwise `allScreensVideoID`.
  - `public struct TesseractSettings: Codable, Equatable`, with these fields and defaults:

    | Field | Default |
    |---|---|
    | `wallpaperEnabled` | `true` |
    | `assignment` | `ScreenAssignment()` |
    | `fit` | `.fill` |
    | `speed: Double` | `1.0`, clamped 0.5…2.0 |
    | `rotateMinutes: Int` | `0`, meaning off; allowed values 0/5/15/30/60 |
    | `matchLockScreen` | `true` |
    | `optimizeOnImport` | `true` |
    | `pause` | `PauseRules()` |
    | `userPaused` | `false` |
    | `onboardingDone` | `false` |
    | `savedSystemWallpapers: [String: URL]` | `[:]` |
    | `schemaVersion` | `1` |

    - A custom `init(from:)` uses `decodeIfPresent` with the default for every key.
  - `public final class SettingsStore { init(defaults: UserDefaults = .standard, key: String = "tesseract.settings"); func load() -> TesseractSettings; func save(_ s: TesseractSettings) }`. JSON goes in a `Data` value, and `load()` returns defaults when the data is missing or undecodable.

- [ ] **Step 1: Write the failing tests.**
  - `testDefaults()`: asserts every default in the table above.
  - `testRoundTrip()`: save, then load through a `UserDefaults(suiteName: UUID().uuidString)!`, and the result is equal.
  - `testUnknownAndMissingKeysFallBackPerField()`: decoding `{"fit":"fit","futureKey":42}` gives `fit == .fit`, `speed == 1.0` and `pause.onBattery == false`.
  - `testCorruptDataGivesDefaults()`: stored `Data("nope".utf8)`, and `load() == TesseractSettings()`.
  - `testSpeedClamped()`: setting `speed = 5` gives `2.0` after a round trip (clamped in `didSet` and in the decoder).
  - `testAssignmentResolve()`:
    - per-screen off → the all-screens ID
    - per-screen on with the key present → the per-screen ID
    - per-screen on with the key missing → the all-screens ID
- [ ] **Step 2:** Run `swift test --filter SettingsTests`. Expected: FAIL to compile, because the types are missing.
- [ ] **Step 3:** Implement the types above.
- [ ] **Step 4:** Run `swift test --filter SettingsTests`. Expected: all pass.
- [ ] **Step 5:** Commit: `feat(core): settings model with tolerant decoding`.

### Task 3: Video library and optimizer

**Files:**
- Create: `Sources/TesseractCore/VideoItem.swift`, `VideoLibrary.swift`, `VideoOptimizer.swift`
- Test: `Tests/TesseractCoreTests/TestVideo.swift`, `LibraryTests.swift`, `OptimizerTests.swift`

**Interfaces:**
- Produces:
  - `public struct VideoItem: Codable, Identifiable, Equatable { let id: UUID; var name: String; let fileName: String; let thumbnailName: String; let pixelWidth: Int; let pixelHeight: Int; let duration: Double; let addedAt: Date }`
  - `public enum LibraryError: LocalizedError { case notPlayable(String), copyFailed(String), exportFailed(String) }`, with user-facing descriptions such as "“x.pdf” isn't a video Tesseract can play."
  - `public enum VideoOptimizer`:
    - `static func targetSize(source: CGSize, maxLongSide: Int) -> CGSize`: keeps the aspect ratio, makes both sides even, and never upscales.
    - `static func optimize(input: URL, output: URL, maxLongSide: Int, maxFPS: Int = 30, progress: @escaping (Double) -> Void) async throws`
      - Builds an `AVMutableComposition` with only the first video track.
      - Uses an `AVMutableVideoComposition` with `renderSize = targetSize` and `frameDuration = CMTime(1, maxFPS)` (or the source's rate if lower), plus a transform layer instruction that respects `preferredTransform`.
      - Exports with `AVAssetExportSession(preset: AVAssetExportPresetHEVCHighestQuality)` to `.mov`.
      - Polls the export's progress every 0.25 s only while exporting.
  - `@MainActor public final class VideoLibrary: ObservableObject`:
    - `init(root: URL)`, with `static var defaultRoot: URL`
    - `@Published private(set) var items: [VideoItem]`
    - `func importVideo(from url: URL, optimize: Bool, maxLongSide: Int, progress: @escaping (Double) -> Void) async throws -> VideoItem`
    - `func remove(_ id: UUID)`, `func rename(_ id: UUID, to: String)`
    - `func fileURL(for item: VideoItem) -> URL`, `func thumbnailURL(for item: VideoItem) -> URL`
    - `func next(after id: UUID?) -> UUID?`: wraps around, and returns nil when the library is empty.
  - **Import steps:**
    1. Validate with `AVURLAsset.load(.isPlayable)` and a video track. Otherwise throw `.notPlayable`.
    2. Write to `<root>/<id>.mov.partial`, then rename. On any error, delete the partial file.
    3. Make the thumbnail at 1 s (or 0 s if shorter) with `AVAssetImageGenerator`, `maximumSize` 640, saved as JPEG.
    4. Save `library.json` atomically.
  - **Load:** decode `library.json`. On a decode error, start empty and keep the bad file as `library.json.bad`. Drop items whose video file doesn't exist.
  - **Test fixture:** `TestVideo.make(at: URL, width: Int, height: Int, fps: Int, seconds: Double, withAudio: Bool) throws`, using `AVAssetWriter` with H.264 and solid-colour frames. With `withAudio`, it adds a silent AAC track.

- [ ] **Step 1: Write the failing tests.**
  - `OptimizerTests`:
    - `testTargetSizeDownscales4KToScreen()`: (3840,2160) with max 2560 gives (2560,1440).
    - `testTargetSizeNeverUpscales()`: (1280,720) with max 2560 gives (1280,720).
    - `testTargetSizeEven()`: (1001,1001) with max 501 gives even sides of 500 or less.
    - `testOptimizeProducesHEVCNoAudio30fps()`: a 1920×1080, 60 fps, 2 s fixture with audio, max 1280. The output has one video track, the codec `kCMVideoCodecType_HEVC`, natural size (1280,720), `nominalFrameRate` 30.5 or less, and no audio tracks.
  - `LibraryTests` (temp root per test):
    - `testImportAddsItemThumbnailAndPersists()`: after import, `items.count == 1`, the thumbnail exists, and a new `VideoLibrary(root:)` loads the same item.
    - `testImportRejectsNonVideoAndLeavesNoFiles()`: importing a `.txt` throws `notPlayable`, and the root contains no `.mov` or `.partial` files.
    - `testCorruptJSONRecovers()`: writing "garbage" to `library.json` gives `items == []`, and `library.json.bad` exists.
    - `testMissingFileEntriesDropped()`: delete the item's `.mov` and reload, and items is empty.
    - `testRemovingCurrentSelection()`: `next(after:)` on the removed ID's neighbour wraps around correctly, and on an empty library returns nil.
    - `testImportWithoutOptimizeCopiesOriginal()`
- [ ] **Step 2:** Run `swift test --filter 'OptimizerTests|LibraryTests'`. Expected: FAIL (missing types).
- [ ] **Step 3:** Implement `VideoItem`, `VideoOptimizer` and `VideoLibrary` as specified.
- [ ] **Step 4:** Run the same command. Expected: all pass.
- [ ] **Step 5:** Commit: `feat(core): video library with hardware HEVC optimisation`.

### Task 4: Playback policy and resource sampler

**Files:**
- Create: `Sources/TesseractCore/PlaybackPolicy.swift`, `ResourceSampler.swift`
- Test: `PolicyTests.swift`, `ResourceSamplerTests.swift`

**Interfaces:**
- Produces:
  - `public struct PlaybackConditions: Equatable { var userPaused, asleepOrLocked, anyWindowVisible, lowPowerMode, onBattery: Bool }`
  - `public enum PlaybackPolicy { static func shouldPlay(_ c: PlaybackConditions, rules: PauseRules, wallpaperEnabled: Bool) -> Bool }`
  - `public struct ResourceSample { let cpuPercent: Double; let residentBytes: UInt64 }`
  - `public final class ResourceSampler { func sample() -> ResourceSample }`
    - Memory: `task_info(TASK_VM_INFO).phys_footprint`.
    - CPU: the difference in `task_info(TASK_THREAD_TIMES_INFO)` plus `TASK_BASIC_INFO` user+system time between calls, divided by the wall-clock difference.

- [ ] **Step 1: Write the failing tests.**
  - `testPlaysWhenAllClear()`
  - `testUserPauseWins()`
  - `testDisabledNeverPlays()`
  - `testCoveredPausesOnlyIfRuleOn()`: with `rules.whenCovered = false` and not visible, it plays.
  - `testAsleepRule()`, `testLowPowerRule()`
  - `testBatteryRuleOffByDefault()`: on battery with default rules, it plays; with `onBattery = true`, it doesn't.
  - `testSamplerReportsMemory()`: `residentBytes > 1_000_000`, and `cpuPercent >= 0` on the second sample.
- [ ] **Step 2:** Run `swift test --filter 'PolicyTests|ResourceSamplerTests'`. Expected: FAIL.
- [ ] **Step 3:** Implement both.
- [ ] **Step 4:** Run the same command. Expected: pass.
- [ ] **Step 5:** Commit: `feat(core): playback policy and resource sampler`.

### Task 5: Wallpaper engine

**Files:**
- Create: `Sources/Wallpaper/WallpaperWindow.swift`
- Modify: `Sources/Wallpaper/WallpaperController.swift`

**Interfaces:**
- Consumes: `TesseractSettings`, `ScreenAssignment.resolve`, `PlaybackPolicy.shouldPlay`, `VideoLibrary.fileURL(for:)`
- Produces:
  - `@MainActor public final class WallpaperController`:
    - `init(library: VideoLibrary)`
    - `func apply(_ settings: TesseractSettings)`
    - `var onStateChange: ((Bool) -> Void)?` (true while playing)
    - `func stop()`
    - `static func screenKey(_ s: NSScreen) -> String`
  - **Windows:** `WallpaperWindow(screen:player:fit:)`
    - Borderless, at the level from `CGWindowLevelForKey(.desktopWindow)`.
    - Collection behaviour `[.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]`, `ignoresMouseEvents`, black background.
    - Content is an `AVPlayerLayer` with `videoGravity` set from fit (`resizeAspectFill` or `resizeAspect`).
  - **Players:** one `AVQueuePlayer` and `AVPlayerLooper` per distinct video ID, shared by every screen showing it.
    - `isMuted`, `preventsDisplaySleepDuringVideoPlayback = false`, `automaticallyWaitsToMinimizeStalling = false`, `preferredForwardBufferDuration = 2`.
    - Speed is applied as `rate` when playing.
  - **Updating:** `apply` rebuilds only when the assignment, fit or screens change. Pause-rule and speed changes just re-evaluate playback.
  - **Observers:** occlusion, `didChangeScreenParameters`, screen sleep and wake, session resign and become active, `NSProcessInfoPowerStateDidChange`, and IOKit power-source changes (`IOPSNotificationCreateRunLoopSource`, for on-battery).
  - **Rotate:** a single `Timer` only when `rotateMinutes > 0`. It calls back through `var onRotateRequest: (() -> Void)?`.
  - **No video:** if no video resolves for a screen, that screen gets no window.

- [ ] **Step 1:** Implement both classes, carrying over the occlusion and policy wiring from `live-wallpaper/main.swift`.
- [ ] **Step 2:** Run `swift build`. Expected: success with no warnings in the Wallpaper target.
- [ ] **Step 3:** Commit: `feat(wallpaper): multi-screen engine with shared players and pause rules`. (This is verified end to end in Task 9.)

### Task 6: System wallpaper match and restore

**Files:**
- Create: `Sources/Wallpaper/SystemWallpaper.swift`
- Test: add `testStillFrameWritten` to `LibraryTests` (the frame helper lives in Core: `VideoLibrary.stillFrameURL(for:) async throws -> URL`, which writes `<id>-still.jpg` at full resolution, once).

**Interfaces:**
- Produces:
  - `@MainActor public enum SystemWallpaper`
  - `static func match(_ assignment: ScreenAssignment, library: VideoLibrary, saved: inout [String: URL]) async`
    - For each `NSScreen`, if `saved[key] == nil`, store `NSWorkspace.shared.desktopImageURL(for:)` first.
    - Then call `setDesktopImageURL(still, for: screen, options: [:])`.
  - `static func restore(saved: inout [String: URL])`
    - Sets each saved URL back on the matching screen, if that file still exists, then empties `saved`.

- [ ] **Step 1:** Write the failing test `testStillFrameWritten`: the still exists, and its pixel size equals the video's size.
- [ ] **Step 2:** Run `swift test --filter LibraryTests/testStillFrameWritten`. Expected: FAIL.
- [ ] **Step 3:** Implement `stillFrameURL` and `SystemWallpaper`.
- [ ] **Step 4:** Run the test. Expected: PASS.
- [ ] **Step 5:** Commit: `feat(wallpaper): match lock screen and restore original wallpapers`.

### Task 7: Brand, icon and app shell

**Files:**
- Create: `Sources/TesseractApp/Brand/TesseractMark.swift`, `scripts/make-icon.swift`, `Resources/AppIcon.icns`, `docs/assets/logo.png`, `docs/assets/icon.png`
- Create: `main.swift`, `AppDelegate.swift`, `AppState.swift`, `LoginItem.swift`

**Interfaces:**
- Produces:
  - `enum TesseractMark { static func draw(in rect: CGRect, ctx: CGContext, monochrome: Bool); static func menuBarImage() -> NSImage /* 18pt, isTemplate = true */ }`
    - **The mark:** two concentric squares rotated 0° (outer 100%, inner 52%), corners joined by four lines, a 2:1 perspective offset for the inner square, and round line caps.
    - **Colours:** stroke gradient from cyan `#3EF2FF` to violet `#9B5CFF`; tile background radial gradient from `#1B1446` to `#05040F`; a white top glass sheen at 18% opacity.
  - **`scripts/make-icon.swift`** (run as `swift scripts/make-icon.swift <outdir>`):
    - Renders a 1024 px icon (macOS rounded-rect tile, corner radius 22.4%) through `TesseractMark`, with the drawing code duplicated in the script, which is self-contained.
    - Writes the iconset sizes 16, 32, 128, 256 and 512 at @1x and @2x, then runs `iconutil -c icns`.
    - Also writes `logo.png` (transparent background, 512 px) and `icon.png` (1024 px).
  - `@MainActor final class AppState: ObservableObject`:
    - `@Published var settings: TesseractSettings`, which saves through `SettingsStore` and calls `wallpaper.apply` in `didSet`
    - `let library: VideoLibrary`, `let wallpaper: WallpaperController`
    - `@Published var isPlaying: Bool`, `@Published var importProgress: Double?`, `@Published var lastError: String?`
    - Methods: `func addVideos(_ urls: [URL]) async`, `func select(_ id: UUID, screenKey: String?)`, `func removeVideo(_ id: UUID)` (follows Review Focus 4), `func togglePause()`, `func nextWallpaper()`, `func setWallpaperEnabled(_ on: Bool)` (restores the system wallpaper when off).
    - `maxLongSide` is `NSScreen.screens.map { max(frame) * backingScaleFactor }.max()`, rounded.
  - `enum LoginItem { static var isEnabled: Bool; static func set(_ on: Bool) throws }`, using `SMAppService.mainApp`.
  - **AppDelegate:**
    - Accessory activation policy.
    - Status item with `TesseractMark.menuBarImage()`.
    - Menu: Pause/Play Wallpaper, Next Wallpaper, separator, Settings… (⌘,), separator, Quit Tesseract (⌘Q).
    - Shows onboarding when `!settings.onboardingDone`.
    - On quit, nothing is restored. The system wallpaper keeps the still frame on purpose, so the lock screen matches.
  - **Launch arguments:**
    - `--restore-wallpaper-and-quit`: calls `SystemWallpaper.restore`, saves, then quits. Used by the uninstall.
    - `--start-paused`: sets `userPaused = true` at launch. Used for resource checks.
    - `--render-screenshots <dir>`: opens each settings page and writes `<page>.png` through `NSView.cacheDisplay(in:to:)`. Capturing its own views needs no Screen Recording permission.
  - **Migration:** if `~/Library/Application Support/LiveWallpaper/wallpaper.mov` exists, import it on first launch (`optimize: false`, since it's already optimized) and select it.

- [ ] **Step 1:** Write `TesseractMark` and `make-icon.swift`, then run `swift scripts/make-icon.swift Resources docs/assets`. The first argument is where the icns goes, the second where the PNGs go. Expected: `AppIcon.icns`, `logo.png` and `icon.png` exist. Open `icon.png` with the Read tool and check it visually.
- [ ] **Step 2:** Write the app shell files. Run `swift build`. Expected: success.
- [ ] **Step 3:** Commit: `feat(app): brand mark, icon, menu bar shell and app state`.

### Task 8: Glass settings window and onboarding

**Files:**
- Create: `UI/Glass.swift`, `UI/SettingsWindow.swift`, `UI/GeneralPage.swift`, `UI/WallpaperPage.swift`, `UI/AdvancedPage.swift`, `UI/AboutPage.swift`, `UI/OnboardingView.swift`

**Interfaces:**
- Consumes: `AppState`, `LoginItem`, `ResourceSampler`, `TesseractMark`
- Produces:
  - `struct GlassBackground: NSViewRepresentable`, wrapping `NSVisualEffectView` (material and blending configurable).
  - `extension View { func glassCard(cornerRadius: CGFloat = 16) -> some View }`, which uses `.glassEffect(.regular, in: .rect(cornerRadius:))` when available and otherwise `.background(GlassBackground(.hudWindow)).clipShape(...)` with a 0.5 pt white stroke at 15%.
  - `final class SettingsWindowController: NSWindowController`:
    - 860×580, transparent titlebar with a full-size content view, `NavigationSplitView` with a sidebar.
    - Brings itself to the front with `NSApp.activate(ignoringOtherApps: true)`.
  - **Pages.** Each has a header (an SF Symbol, a title and one plain sentence), then `glassCard` groups:
    - **General:** Live wallpaper on/off, Open at login, Show setup guide again.
    - **Wallpaper:**
      - A library grid: adaptive columns of at least 180 pt, with thumbnails at 16:9.
      - The current video gets a cyan ring.
      - Hover shows "Set as wallpaper" and a context menu with Rename and Remove.
      - A "+ Add videos" button (`NSOpenPanel`, `allowedContentTypes: [.movie]`, multiple selection), and drag-and-drop of file URLs onto the grid.
      - A progress bar while importing. Errors appear as an inline banner showing `lastError`.
      - Options: Same video on all screens / Choose per screen (a picker for each screen when on), Fill/Fit, Speed slider 0.5–2.0 with ticks, Change wallpaper every Off/5/15/30/60 min, and Match lock screen.
    - **Advanced:**
      - Pause rules, four toggles, each with a one-line explanation.
      - Optimize new videos (recommended).
      - A resource dashboard (CPU %, memory MB) that samples once a second only while the page is visible (`onAppear` and `onDisappear` start and stop the timer).
    - **About:** the logo, the version, a GitHub link, and the GPL-3.0 and credits text.
  - `OnboardingView`, a separate 620×460 glass window with four steps:
    1. Welcome, with the logo and the line "Your desktop, in motion."
    2. Pick a video: a big drop zone plus an "Choose a video…" button; Skip is allowed.
    3. Features: in stage 1 only the "Live wallpaper" toggle, plus a note that "Lid effects and the notch island arrive in the next updates".
    4. Done, with "Open Tesseract at login" (on).
    - Finishing sets `onboardingDone = true`.

- [ ] **Step 1:** Implement `Glass.swift` and `SettingsWindow` with the four pages, then the onboarding.
- [ ] **Step 2:** Run `swift build`. Expected: success. Check by reading that every `.glassEffect` use sits inside `#if compiler(>=6.2)` and `if #available(macOS 26, *)`.
- [ ] **Step 3:** Commit: `feat(ui): glass settings window and first-run guide`.

### Task 9: Build, sign, install scripts, and end-to-end verification

**Files:**
- Create: `scripts/build.sh`, `scripts/install.sh`, `scripts/create-signing-cert.sh`

**Interfaces:**
- **`build.sh [--version X.Y.Z]`** produces `dist/Tesseract.app` and `dist/Tesseract-<version>.zip` (through `ditto -c -k --keepParent`).
  - Builds with `swift build -c release --arch arm64 --arch x86_64`, then copies the binary from `.build/apple/Products/Release/Tesseract`.
  - Writes `Info.plist` with the keys listed under Global Constraints, plus `LSMinimumSystemVersion 13.0`, `CFBundleIconFile AppIcon`, `NSHumanReadableCopyright`, and `CFBundleVersion` = the git commit count.
  - Copies `Resources/AppIcon.icns` into `Contents/Resources`.
  - Runs `codesign --force --options runtime --timestamp=none --sign "${SIGN_IDENTITY:-Tesseract Self-Signed}"`, falling back to `-` if that identity isn't in `security find-identity -p codesigning`.
- **`create-signing-cert.sh`:**
  - Uses openssl to make an RSA 2048 self-signed certificate, CN "Tesseract Self-Signed", with the codeSigning EKU, valid for 10 years.
  - Imports it into the login keychain with `-T /usr/bin/codesign`.
  - Prints the base64 of a password-protected `.p12` to a file under `$TMPDIR`. The script never echoes the password.
- **`install.sh [--from-source] [--no-launch] [--uninstall]`:**
  - **Default:** downloads `https://github.com/Soumen-Developer/Tesseract/releases/latest/download/Tesseract.zip`.
  - Installs to `/Applications` if writable, otherwise `~/Applications`.
  - Runs `xattr -dr com.apple.quarantine`.
  - Removes the old player: quits `LiveWallpaper`, deletes its login item through `osascript`, and moves `~/Applications/LiveWallpaper.app` to the Trash. The video folder is kept for migration.
  - Launches with `open`.
  - **`--uninstall`:** quits Tesseract, restores the saved wallpapers by launching the app with `--restore-wallpaper-and-quit` (the AppDelegate handles that argument), removes the app, and asks before deleting the library.
- **Release asset:** both `Tesseract.zip` (stable name) and the versioned zip.

- [ ] **Step 1:** Write the three scripts. Run `scripts/create-signing-cert.sh`, then `security find-identity -p codesigning | grep "Tesseract Self-Signed"`. Expected: one match.
- [ ] **Step 2:** Run `scripts/build.sh`. Expected: `codesign -dv dist/Tesseract.app` shows `Authority=Tesseract Self-Signed`, and `lipo -archs dist/Tesseract.app/Contents/MacOS/Tesseract` gives `x86_64 arm64`.
- [ ] **Step 3:** Run `scripts/install.sh --from-source`. Expected:
  - The old LiveWallpaper process is gone and its login item removed.
  - Tesseract is running.
  - The migrated video is in the library and playing.
  - `CGWindowListCopyWindowInfo` shows one desktop-level Tesseract window per screen.
- [ ] **Step 4: Resource check.** Measure with `footprint <pid>` and `top -l 6 -s 2 -pid <pid> -stats cpu,mem`, once in the normal launch (playing) and once after relaunching with `open -a Tesseract --args --start-paused`. Expected:
  - Playing: 3% CPU or less, under 60 MB.
  - Paused or covered: about 0% CPU.
  - Record the numbers for the README.
- [ ] **Step 5:** Commit: `build: universal build, self-signed signing, installer`.

### Task 10: Docs, CI and release

**Files:**
- Create: `README.md`, `AGENTS.md`, `CLAUDE.md` (one line: `See AGENTS.md.`), `ATTRIBUTION.md`, `CHANGELOG.md`, `.github/workflows/ci.yml`, `.github/workflows/release.yml`, `docs/assets/screenshots/*.png` (made with `Tesseract --render-screenshots docs/assets/screenshots`)

**Interfaces:**
- **README sections:**
  - A centred hero (logo.png at 128 px), "**Tesseract**", the tagline "A hyper-dimensional desktop for your Mac.", and badges (macOS 13+, Apple silicon and Intel, GPL-3.0, latest release).
  - A feature grid: Live wallpapers now; Lid effects and Notch island marked "coming soon".
  - **One-command install:**

    ```bash
    curl -fsSL https://raw.githubusercontent.com/Soumen-Developer/Tesseract/main/scripts/install.sh | bash
    ```

  - Manual install, a "Permissions in plain words" table (stage 1: none), the measured resource numbers, Settings tour screenshots, "For AI agents" (link to AGENTS.md), Build from source, Uninstall, a Roadmap, Credits and the Licence.
- **AGENTS.md:** the exact commands (`swift build`, `swift test`, `scripts/build.sh`, `scripts/install.sh --from-source`, `scripts/install.sh --uninstall`), the layout table, rules (low-resource rules, macOS 13 floor, `#available` guards, no attribution lines, GPL headers on borrowed code), and how to verify (CGWindowList and the resource commands from Task 9).
- **ATTRIBUTION.md:** Mac Duo (MIT, lid approach, stages 2+), Sam Henri Gold's LidAngleSensor (Apache-2.0), Atoll and DynamicNotch (GPL-3.0, references), and mediaremote-adapter (BSD-3, stage 3).
- **`ci.yml`:** on push and PR, `runs-on: macos-latest`, `swift build` and `swift test`, plus `scripts/build.sh` with an ad-hoc signature.
- **`release.yml`:** on tags `v*`:
  - Imports `SIGNING_CERT_P12` into a temporary keychain.
  - Runs `scripts/build.sh --version ${GITHUB_REF_NAME#v}`.
  - Runs `gh release create` with `dist/Tesseract.zip`, the versioned zip and the notes from the CHANGELOG section.

- [ ] **Step 1:** Write the docs and workflows. Check the YAML with `ruby -e 'require "yaml"; YAML.load_file(ARGV[0])'` for each file. Expected: no error.
- [ ] **Step 2:** Commit: `docs: README, agent guide, attribution; ci: build, test, release`.

### Task 11: Publish

- [ ] **Step 1: Confirm the account and identity.** Run `gh auth switch -u Soumen-Developer`, then `gh api user --jq .login`. Expected: `Soumen-Developer`. Set the repo-local `git config user.name/user.email` from `gh api user` (`name`, and the noreply email `<id>+Soumen-Developer@users.noreply.github.com`).
- [ ] **Step 2: Create the repo.** Run `gh repo create Soumen-Developer/Tesseract --public --source . --push --description "A hyper-dimensional desktop for your Mac: live video wallpapers, lid effects and a notch island."`, then add topics.
- [ ] **Step 3: Store the secrets.** Run `gh secret set SIGNING_CERT_P12 < <file>` and `gh secret set SIGNING_CERT_PASSWORD` (from the script's file), then delete the temp files.
- [ ] **Step 4: Release.** Run `git tag v0.1.0 && git push origin v0.1.0`, then watch the run once with `gh run watch`. Expected: the release has `Tesseract.zip`.
- [ ] **Step 5: Install the release.** Run the one-command install on this Mac. Expected: it installs and launches the release build, and `codesign -dv` shows `Tesseract Self-Signed`.
- [ ] **Step 6:** Switch `gh` back to the account that was active before publishing.
