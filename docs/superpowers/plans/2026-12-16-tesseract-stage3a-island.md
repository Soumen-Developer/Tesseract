# Tesseract Stage 3a (Notch Island) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** ship v0.3.0 with the notch island. It covers:
- the island window (a notch shape, or a floating pill on screens without a notch);
- Now Playing from any app, through the bundled music helper, falling back to Spotify and Music only;
- battery, Bluetooth and Wi-Fi pop-ups;
- a preset timer.

**Architecture:**
- **TesseractCore:** pure logic in `Sources/TesseractCore/Island/` (settings, geometry, Now Playing model and parsers, the island state machine, alert detectors, the timer), all unit-tested.
- **`Island` target** (new, depends on TesseractCore): the AppKit/SwiftUI side. It holds the panel, the views, the helper process, the fallback source and the system monitors.
- **The music helper:** mediaremote-adapter v0.9.1, vendored under `ThirdParty/`, built by a script and bundled by `build.sh`.
- **`AppState`:** owns one `IslandController` and applies `settings.island` to it, the way it does for `LidController`.

**Tech Stack:** Swift 5 mode on the Swift 6 toolchain, AppKit `NSPanel`, SwiftUI, Core Animation, Foundation `Process`, DistributedNotificationCenter, NSAppleScript, IOKit power sources, IOBluetooth, CoreBluetooth (authorization only), Network (`NWPathMonitor`), XCTest. Objective-C and clang for the vendored helper.

**Spec:** `docs/superpowers/specs/2026-12-16-tesseract-stage3a-island-design.md` (approved 2026-12-16). Read it in full before each task; it wins over this plan if they disagree.

## Global Constraints

- **Platform:** macOS 13 floor (`platforms: [.macOS(.v13)]`), with every newer API behind `#available` and a working fallback. Universal binary (arm64 + x86_64). Swift 5 language mode. No third-party Swift packages. GPL-3.0-only.
- **Resources (AGENTS.md rule 1):** event-driven only, with no polling loops. Timers run only while their result is visible. Nothing animates in Hidden or Compact except the timer ring. The budget is the spec's "Resource budget" table.
- **Permissions only on demand (rule 5):**
  - Bluetooth is asked only when Bluetooth alerts are switched on.
  - Automation is asked only on the first fallback control press.
  - Nothing is asked at launch.
- **Liquid Glass:** only inside `#if compiler(>=6.2)` and `if #available(macOS 26, *)`, in `UI/Glass.swift`. The island itself is plain black, with no glass.
- **The helper runs** only while `island.enabled && island.nowPlaying`. It is never left running after quit, crash or `kill -9`.
- **Borrowed code (rule 8):** the helper keeps its BSD-3 notice, has an `ATTRIBUTION.md` entry, and every changed file says what changed at its top. Nothing is copied from Needle, boring.notch or Atoll.
- **Commits:**
  - Short conventional messages, made with the owner's own git identity.
  - **No `Co-Authored-By`, "Generated with" or any AI attribution lines.**
  - Work happens on branch `feat/stage3a`.
  - `swift build && swift test` must be green before every commit.
- **Docs (rule 10):** a new flag (`--now-playing-check`) updates README, AGENTS.md and CHANGELOG `[Unreleased]` in the same commit.
- **Live runs:**
  - Back up the owner's settings first (`defaults export io.github.soumen-developer.tesseract <backup>`) and restore them afterwards.
  - Never pass unknown flags to an installed app or an old build.
  - End every live run with exactly one `/Applications/Tesseract.app --background` running.
- **Two stop gates** (G1 in Task 3, G2 in Task 8): if a gate fails, stop and report to the owner. Don't work around it.

## Review Focus

1. **The player changes mid-stream** (Spotify to a browser, or a player quits). The helper sends `diff:false` with a new payload, or an empty one. Expected: the new track replaces the old one completely, and buttons hidden for the old player come back. Tests are in Task 2 (`testFullPayloadReplacesState`, `testEmptyPayloadClears`) and Task 4 (`testHiddenCommandsResetOnPlayerChange`).
2. **Helper output that isn't a data line:** banners like `setup_done`, stderr text, a line split across two reads, or invalid JSON. Expected: it's ignored, with no crash and no state change. Tests: Task 2 `testIgnoresNonDataLines` and Task 3 `testLineSplitterJoinsPartialReads`.
3. **Screens change while the island is open or showing a pop-up** (external display unplugged, clamshell, the main screen switched). Expected: the island moves to the right screen, with no stale panel left behind and the pop-up still shown once. Tests: Task 5 `testClamshellMovesToMainExternalAsPill` and Task 8 `testRebuildKeepsOnePanelPerPlacement`.
4. **Sleep and wake:**
   - A timer that ends during sleep pops up on wake.
   - Devices and Wi-Fi reconnecting at wake don't produce a burst of pop-ups.
   Tests: Task 7 `testTimerFinishedDuringSleep`, `testWakeSuppressesBluetoothBurst` and `testWakeSuppressesWiFiChange`.
5. **A feature is switched off while it has work in flight:**
   - Turning off Now Playing stops the helper.
   - Turning off an alert kind drops its queued pop-ups.
   - Turning off the timer cancels it.
   Tests: Task 3 `testStopTerminatesHelper`, Task 6 `testDisablingKindDropsQueuedAlerts` and Task 7 `testTimerCancel`.

---

### Task 1: Vendor and bundle the music helper

**Files:**
- Create: `ThirdParty/mediaremote-adapter/` (from v0.9.1: `LICENSE`, `README.md`, `include/`, `src/adapter/`, `src/private/`, `src/utility/`, `src/test/`, `bin/mediaremote-adapter.pl`; no CMake or Makefile)
- Create: `ThirdParty/mediaremote-adapter/src/adapter/parent_watch.m` and `parent_watch.h`
- Modify: `ThirdParty/mediaremote-adapter/src/adapter/stream.m` (call the watch; note the change at the top)
- Create: `scripts/build-helper.sh`
- Create: `Resources/Tesseract.entitlements`
- Modify: `scripts/build.sh`, `.gitignore` (if needed), `ATTRIBUTION.md`
- Test: shell verification steps (no XCTest yet; Task 3 adds them)

**Interfaces:**
- Produces:
  - `scripts/build-helper.sh <out-dir>` writes `<out-dir>/MediaRemoteAdapter.framework` (universal, versioned A, `Resources/Info.plist`, id `io.github.soumen-developer.tesseract.MediaRemoteAdapter`), `<out-dir>/MediaRemoteAdapterTestClient` (universal) and `<out-dir>/mediaremote-adapter.pl`. It signs with `$SIGN_IDENTITY`, falling back to ad-hoc as `build.sh` does.
  - The app bundle gains `Contents/Resources/MediaRemoteAdapter/` with those three items.
  - The dev location is `.build/mediaremote-adapter/`.

- [ ] **Step 1: Copy the helper source.** Copy v0.9.1 from the scratch download `/private/tmp/claude-501/s/691324673326/scratchpad/spike-mra/dl/mediaremote-adapter-0.9.1/` (sha256 of the release zip: `c1ca4935…befe`, as in the ledger). If the scratch copy is gone, download the v0.9.1 tag again from github.com/ungive/mediaremote-adapter and compare it against that hash. Commit it unchanged first: `chore: vendor mediaremote-adapter 0.9.1 (BSD-3)`.
- [ ] **Step 2: Add the parent watch.**
  - Add `void mra_exit_with_parent(void)` in `parent_watch.m`. It reads `getppid()`; if that is 1, it calls `exit(0)`. Otherwise it creates a `DISPATCH_SOURCE_TYPE_PROC` source on that pid with `DISPATCH_PROC_EXIT`, whose handler calls `exit(0)`. This is event-driven, with no polling.
  - Call it first thing in the stream entry point in `stream.m`.
  - Header comment on both changed files: `Modified for Tesseract: exit when the parent process exits.`
  - The perl process is the framework's host, so its parent is Tesseract.
- [ ] **Step 3: Write `scripts/build-helper.sh`.**
  - Use the clang commands proven in the recheck (spec, "Recheck on 2026-12-16"): `-arch x86_64 -arch arm64 -mmacosx-version-min=13.0 -fobjc-arc -fvisibility=default -dynamiclib`.
  - Include dirs: `include`, `src` and `src/test`.
  - The 16 adapter, private and utility sources plus `parent_watch.m`.
  - Link `-framework Foundation -framework AppKit -framework UniformTypeIdentifiers`, with install name `@rpath/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter`.
  - Then the versioned symlinks, `Info.plist`, and the test client (`src/test/main.m` and `NowPlayingTest.m`, `-framework Foundation -framework MediaPlayer`).
  - Sign with `--options runtime --timestamp=none`.
- [ ] **Step 4: Run it and check.**
  - Run: `scripts/build-helper.sh .build/mediaremote-adapter && lipo -archs .build/mediaremote-adapter/MediaRemoteAdapter.framework/MediaRemoteAdapter && /usr/bin/perl .build/mediaremote-adapter/mediaremote-adapter.pl "$PWD/.build/mediaremote-adapter/MediaRemoteAdapter.framework" "$PWD/.build/mediaremote-adapter/MediaRemoteAdapterTestClient" test; echo exit=$?`
  - Expected: `x86_64 arm64` and `exit=0`. The first run after boot may exit 4; run it again.
- [ ] **Step 5: Check the parent watch.**
  - Run: `bash -c '/usr/bin/perl .build/mediaremote-adapter/mediaremote-adapter.pl "$PWD/.build/mediaremote-adapter/MediaRemoteAdapter.framework" stream >/dev/null & sleep 2; kill -9 $$' ; sleep 1; pgrep -f 'mediaremote-adapter.pl.*stream' | wc -l`
  - Expected: `0`.
- [ ] **Step 6: Bundle in `build.sh`.**
  - Call `build-helper.sh "$APP/Contents/Resources/MediaRemoteAdapter"` after assembling the app and before signing it.
  - Add `<key>NSAppleEventsUsageDescription</key><string>Tesseract uses this to play, pause and skip songs from the notch island.</string>` to the Info.plist.
  - Add `<key>NSBluetoothAlwaysUsageDescription</key><string>Tesseract uses this to show a pop-up when a Bluetooth device connects or disconnects.</string>`.
  - Change the app's codesign to `--entitlements "$ROOT/Resources/Tesseract.entitlements"`. That file holds only `com.apple.security.automation.apple-events` = true.
- [ ] **Step 7: Verify the full build.**
  - Run: `scripts/build.sh && codesign --verify --strict --deep dist/Tesseract.app && codesign -d --entitlements - dist/Tesseract.app 2>/dev/null | grep -c apple-events && ls dist/Tesseract.app/Contents/Resources/MediaRemoteAdapter`
  - Expected: `==> Done`, a verify with no output, `1`, and the three items listed.
- [ ] **Step 8: Attribution and commit.**
  - Add an `ATTRIBUTION.md` entry: mediaremote-adapter by Jonas van den Berg (ungive), BSD-3-Clause, v0.9.1, changed (parent watch).
  - Commit: `build: bundle the music helper with a parent-exit watch`.

### Task 2: Now Playing model and stream parser (core)

**Files:**
- Create: `Sources/TesseractCore/Island/NowPlaying.swift`
- Test: `Tests/TesseractCoreTests/NowPlayingTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public enum NowPlayingCommand: Int, CaseIterable { case play = 0, pause = 1, toggle = 2, next = 4, previous = 5 }
  public struct NowPlayingInfo: Equatable {
      public var title: String; public var artist: String?; public var album: String?
      public var duration: Double?            // seconds
      public var elapsed: Double?             // seconds, as of `timestamp`
      public var timestamp: Date?
      public var rate: Double                 // 0 when paused
      public var isPlaying: Bool
      public var bundleID: String?
      public var commands: Set<NowPlayingCommand>   // enabled ones only
      public var canSeek: Bool                // command id 24 present and enabled
      public var artworkData: Data?; public var artworkMIME: String?
      public func elapsed(at now: Date) -> Double?  // elapsed + rate·(now − timestamp), clamped to 0…duration
  }
  public struct NowPlayingStreamParser {
      public init()
      public private(set) var current: NowPlayingInfo?
      /// Returns true when `current` changed.
      public mutating func consume(line: String) -> Bool
  }
  ```

The line format, from the spike:
- `{"type":"data","diff":Bool,"payload":{…}}`.
- `diff:false` replaces the whole state.
- `diff:true` merges the changed keys, and a JSON `null` removes that key.
- Keys: `title`, `artist`, `album`, `duration`, `elapsedTime`, `timestamp` (ISO 8601, or µs with `--micros`; parse whichever the stream is started with in Task 3), `playbackRate`, `playing`, `bundleIdentifier`, `parentApplicationBundleIdentifier` (use it when present, as the player's ID), `supportedCommands` (`[{id,name,enabled}]`), `artworkData` (base64) and `artworkMimeType`.
- `current` is nil when the payload is empty or has no `title`.

- [ ] **Step 1: Write the failing tests.** Use hand-written fixture lines only; nothing recorded from the owner's listening.
  - `testFullPayloadParses`: title "Song A", duration 200, elapsedTime 10, playing true, rate 1, commands [0,1,4], enabled. Assert those fields, `commands == [.play,.pause,.next]` and `canSeek == false`.
  - `testDiffMergesAndNullRemoves`: full, then `{"diff":true,"payload":{"elapsedTime":50,"album":null}}`. Assert elapsed is 50 and album is nil, with the title unchanged.
  - `testFullPayloadReplacesState`: full A, then `diff:false` B with no album. Assert the title is B and album is nil.
  - `testEmptyPayloadClears`: a full line, then `{"type":"data","diff":false,"payload":{}}`. Assert `current == nil` and the return value is true.
  - `testIgnoresNonDataLines`: `setup_done`, `""`, `{not json`, `{"type":"error"}`. Each returns false, and state is unchanged.
  - `testDisabledCommandsExcluded`, `testSeekCommandSetsCanSeek` (id 24 enabled).
  - `testElapsedExtrapolates`: elapsed 10 at T, rate 1. At T+5 → 15. At T+1000 with duration 200 → 200. With rate 0 → 10.
  - `testParentBundleIDPreferred`.
  - `testArtworkDecoded`: base64 of 4 bytes gives `artworkData.count == 4`.
- [ ] **Step 2: Run them to see them fail.** Run: `swift test --filter NowPlayingTests`. Expected: they fail to compile (the types aren't defined).
- [ ] **Step 3: Implement it in `NowPlaying.swift`.** Keep the raw merged payload as `[String: Any]` inside the parser, and rebuild `current` from it after each data line.
- [ ] **Step 4: Run them to see them pass.** Run: `swift test --filter NowPlayingTests`. Expected: all pass.
- [ ] **Step 5: Commit.** `feat(core): now playing model and helper stream parser`

### Task 3: Island target, helper process, `--now-playing-check`, gate G1

**Files:**
- Modify: `Package.swift`: add target `Island` (deps `TesseractCore`), test target `IslandTests` (deps `Island`, `TesseractCore`), and `Island` to `TesseractApp`'s deps
- Create: `Sources/Island/NowPlaying/HelperLocation.swift`, `Sources/Island/NowPlaying/NowPlayingHelper.swift`, `Sources/Island/NowPlaying/LineSplitter.swift`
- Modify: `Sources/TesseractCore/LaunchArguments.swift`, `Sources/TesseractApp/AppDelegate.swift` (handle the flag), README, AGENTS.md, CHANGELOG
- Test: `Tests/IslandTests/LineSplitterTests.swift`, `Tests/IslandTests/NowPlayingHelperTests.swift`, `Tests/TesseractCoreTests/LaunchArgumentsTests.swift`

**Interfaces:**
- Consumes: Task 1's layout, and Task 2's `NowPlayingCommand`.
- Produces:
  ```swift
  public struct HelperLocation: Equatable {
      public let script: URL; public let framework: URL; public let testClient: URL
      /// Bundle `Contents/Resources/MediaRemoteAdapter/`; else, in debug builds only, `<package root>/.build/mediaremote-adapter/`
      /// with the package root found by walking up from `#filePath` to `Package.swift` (works for `swift test` and `.build/debug`); nil if missing.
      public static func find(bundle: Bundle = .main) -> HelperLocation?
  }
  public struct LineSplitter { public init(); public mutating func append(_ data: Data) -> [String] }
  @MainActor public final class NowPlayingHelper {
      public init(location: HelperLocation)
      public func selfTest() async -> Bool                       // `test`, true on exit 0
      public func startStream(onLine: @escaping (String) -> Void, onExit: @escaping (Int32) -> Void)
      public func stop()                                           // SIGTERM, then SIGKILL after 1 s
      public var isStreaming: Bool { get }
      public var streamPID: pid_t? { get }
      public func send(_ command: NowPlayingCommand) async -> Bool // `send <id>`, true on exit 0
      public func seek(toSeconds: Double) async -> Bool            // `seek <µs>`
      public static func killLeftovers(matching location: HelperLocation)  // pgrep-equivalent on the script path
  }
  ```

Notes:
- The stream starts as `perl <script> <framework> stream` with `--debounce=100`.
- Artwork stays in the stream; the recheck measured 125–160 KB per event.
- One-shot commands run off the main actor.
- The helper's stderr goes to `Logger(subsystem: "io.github.soumen-developer.tesseract", category: "island")`.

- [ ] **Step 1: Write the failing tests.**
  - `LineSplitterTests`:
    - `testLineSplitterJoinsPartialReads`: `{"a":` then `1}\n{"b"` gives `["{\"a\":1}"]`, then `:2}\n` gives `["{\"b\":2}"]`.
    - `testCRLFAndEmptyLines`.
  - `NowPlayingHelperTests`: each test starts with `try XCTSkipUnless(HelperLocation.find() != nil)` and skips when `selfTest()` is false.
    - `testSelfTest`.
    - `testStreamDeliversADataLine`: the first line within 5 s starts with `{"type":"data"`.
    - `testStopTerminatesHelper`: after `stop()`, within 2 s, `kill(pid, 0)` fails.
    - `testOrphanExitsWhenParentDies`: start a `/bin/sh -c` wrapper that launches the stream and then `kill -9`s itself. Within 2 s no process matches the script path.
  - `LaunchArgumentsTests`: `--now-playing-check` is known and one-shot.
- [ ] **Step 2: Run them to see them fail.** Run: `swift test --filter 'LineSplitterTests|NowPlayingHelperTests|LaunchArgumentsTests'`. Expected: compile failure.
- [ ] **Step 3: Implement** `HelperLocation`, `LineSplitter`, `NowPlayingHelper`, and the flag. `--now-playing-check`:
  - finds the helper;
  - runs `selfTest()`, then `get --no-artwork` once;
  - prints `helper: found|missing`, `self-test: pass|fail`, then `playing: yes|no`, `player: <bundle id or ->`, `commands: <names>`;
  - exits 0 when the self-test passes and 1 otherwise;
  - prints no titles, for privacy.
  Add it to `known`, `oneShot` and `help`. Document it in the README's launch-argument list, the AGENTS.md table and CHANGELOG `[Unreleased]`.
- [ ] **Step 4: Run them to see them pass.**
  - First: `scripts/build-helper.sh .build/mediaremote-adapter && swift test --filter 'LineSplitterTests|NowPlayingHelperTests|LaunchArgumentsTests'`. Expected: all pass, with none skipped on the owner's Mac.
  - Then: `swift build && swift test`. Expected: green.
- [ ] **Step 5: Commit.** `feat(island): music helper process and --now-playing-check`
- [ ] **Step 6: Gate G1, the shipped form.**
  - Back up the settings.
  - Run `scripts/install.sh --from-source --no-launch`, then `/Applications/Tesseract.app/Contents/MacOS/Tesseract --now-playing-check` while any music plays. The flag is one-shot, so it's safe beside the running app.
  - Expected: `self-test: pass` and `playing: yes`.
  - Relaunch with `open -a Tesseract --args --background` and confirm there's exactly one process.
  - **If the self-test fails, stop and report to the owner.**
  - Record the result in the ledger.

### Task 4: Fallback source, Now Playing service, control failures

**Files:**
- Create: `Sources/TesseractCore/Island/FallbackNowPlaying.swift` (pure parsing), `Sources/Island/NowPlaying/FallbackSource.swift`, `Sources/Island/NowPlaying/NowPlayingService.swift`
- Test: `Tests/TesseractCoreTests/FallbackNowPlayingTests.swift`, `Tests/IslandTests/NowPlayingServiceTests.swift`

**Interfaces:**
- Consumes: `NowPlayingInfo`, `NowPlayingStreamParser`, `NowPlayingHelper`, `HelperLocation`.
- Produces:
  ```swift
  // core
  public enum FallbackPlayer: String { case spotify = "com.spotify.client", music = "com.apple.Music" }
  public enum FallbackNowPlaying {
      public static func info(from userInfo: [AnyHashable: Any], player: FallbackPlayer, now: Date) -> NowPlayingInfo?
  }
  // island
  public enum NowPlayingSourceKind: Equatable { case off, allApps, spotifyAndMusic }
  @MainActor public final class NowPlayingService: ObservableObject {
      public init(helperLocation: HelperLocation?, clock: @escaping () -> Date = Date.init)
      @Published public private(set) var info: NowPlayingInfo?
      @Published public private(set) var source: NowPlayingSourceKind
      @Published public private(set) var hiddenCommands: Set<NowPlayingCommand>
      @Published public private(set) var seekHidden: Bool
      public func start(); public func stop()
      public func perform(_ command: NowPlayingCommand) async
      public func seek(toSeconds: Double) async
      public var helperPID: pid_t? { get }   // the stream's pid while it runs (Advanced page)
      /// Test hook: feed a helper line as if streamed.
      func ingest(line: String)
      /// Test hook: report a command result.
      func commandFinished(_ command: NowPlayingCommand, succeeded: Bool, player: String?)
  }
  ```

Rules, from the spec:
- `start()`:
  - Run `selfTest()`. If it fails, retry once.
  - If it fails twice, or no helper is found, use the fallback until the next launch.
  - If the stream exits unexpectedly, restart it after 1 s, then 5 s, then 30 s. After 3 exits within 10 minutes, use the fallback.
  - Call `killLeftovers` first.
- **A command fails** on a non-zero exit, or when `info` doesn't change within 1 s (for play, pause or toggle: `isPlaying` doesn't flip; for next or previous: the title doesn't change). Its command, or the seek, is then hidden until `bundleID` changes or the service restarts.
- **Fallback:**
  - Observe `com.spotify.client.PlaybackStateChanged` and `com.apple.Music.playerInfo`.
  - Spotify: `Duration` (ms) → seconds, `Playback Position` (s), and `Player State` ∈ `Playing`/`Paused`/`Stopped`. `Stopped` → nil.
  - Music: `Total Time` (ms) and no position. `canSeek` is false.
  - The commands are `[.toggle, .next, .previous]`. Controls are `NSAppleScript` (`tell application id "<id>" to playpause|next track|previous track`), run off the main actor.
  - **Before writing the parser, log one real `userInfo` key list per app** (the spec requires it; Spotify's keys are already in the spec).

- [ ] **Step 1: Write the failing tests.**
  - `FallbackNowPlayingTests`:
    - `testSpotifyPlaying`: Name "S", Artist "A", Duration 200000, Playback Position 12.5, Player State "Playing". Assert duration 200, elapsed 12.5, `isPlaying`, bundle `com.spotify.client`, commands `[.toggle,.next,.previous]` and `canSeek == true`.
    - `testSpotifyStoppedIsNil`.
    - `testMusicHasNoPosition` (elapsed nil, `canSeek` false).
    - `testMissingNameIsNil`.
  - `NowPlayingServiceTests` (use `ingest`; no helper needed):
    - `testFailedCommandIsHidden`.
    - `testHiddenCommandsResetOnPlayerChange`: hide `.next` for Spotify, then ingest a full payload for another bundle. Assert `hiddenCommands` is empty.
    - `testSeekFailureHidesSeek`.
- [ ] **Step 2: Run them to see them fail.** Run: `swift test --filter 'FallbackNowPlayingTests|NowPlayingServiceTests'`. Expected: compile failure.
- [ ] **Step 3: Implement** the core parser, `FallbackSource` and `NowPlayingService`.
- [ ] **Step 4: Run them to see them pass.** Run the same filter, then `swift test`. Expected: all green.
- [ ] **Step 5: Commit.** `feat(island): now playing service with the Spotify and Music fallback`

### Task 5: Island settings and screen geometry (core)

**Files:**
- Create: `Sources/TesseractCore/Island/IslandSettings.swift`, `Sources/TesseractCore/Island/IslandGeometry.swift`
- Modify: `Sources/TesseractCore/Settings.swift`: add `island` to `CodingKeys`, `init(from:)` and `encode(to:)`
- Test: `Tests/TesseractCoreTests/IslandSettingsTests.swift`, `Tests/TesseractCoreTests/IslandGeometryTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public enum IslandScreenChoice: String, Codable, CaseIterable { case automatic, main, all }
  public struct IslandSettings: Codable, Equatable {
      public static let hoverDelayRange: ClosedRange<Double> = 0.1...1
      public var enabled = true; public var screen: IslandScreenChoice = .automatic
      public var openOnHover = true; public var hoverDelay: Double = 0.3   // clamped like LidSettings
      public var nowPlaying = true; public var batteryAlerts = true
      public var bluetoothAlerts = false; public var wifiAlerts = true; public var timer = true
      public init()   // + per-field try? decoder like LidSettings
  }
  // TesseractSettings: public var island = IslandSettings()
  public struct IslandScreen: Equatable {
      public let id: String; public let frame: CGRect; public let visibleFrame: CGRect
      public let leftArea: CGRect?; public let rightArea: CGRect?; public let safeTop: CGFloat
      public let isBuiltIn: Bool; public let isMain: Bool
  }
  public enum IslandPlacement: Equatable {
      case notch(screenID: String, rect: CGRect)      // the notch itself, in screen coordinates
      case pill(screenID: String, topCenter: CGPoint) // top-centre anchor point of the pill
  }
  public enum IslandGeometry {
      public static let pillGap: CGFloat = 6
      public static func notchRect(_ s: IslandScreen) -> CGRect?
      public static func placements(_ screens: [IslandScreen], choice: IslandScreenChoice) -> [IslandPlacement]
  }
  ```

How the geometry works:
- **`notchRect`:**
  - It is nil unless both areas are non-nil and `safeTop > 0`.
  - `x = frame.minX + left.width`, `width = frame.width − left.width − right.width`, `y = frame.maxY − safeTop`, `height = safeTop`.
- **The pill's top centre:**
  - `x = frame.midX`.
  - `y = visibleFrame.maxY − pillGap` when `visibleFrame.maxY < frame.maxY` (the screen has a menu bar); otherwise `frame.maxY − pillGap`.
- **`.automatic`:** the built-in screen with a notch gets a notch. Otherwise the main screen gets a pill. With no built-in screen (clamshell), the main screen gets a pill.
- **`.main`:** the main screen gets a notch if it has one, else a pill.
- **`.all`:** every screen gets a notch or a pill.

- [ ] **Step 1: Write the failing tests.**
  - `IslandSettingsTests`:
    - `testDefaults` (as in the table above).
    - `testDecodesV02SettingsWithoutIsland`: decode 0.2's JSON with no `island` key. Expect the defaults, with the `lid` fields kept.
    - `testOneBadFieldKeepsTheRest` (`"screen":"bogus"` → `.automatic`, other fields kept).
    - `testHoverDelayClamped` (5 → 1).
    - `testRoundTrip`.
  - `IslandGeometryTests` use the owner's Mac:
    - The built-in screen: frame `0,0,1470,956`; visible `0,51,1470,872`; left `0,924,645.5,32`; right `824.5,924,645.5,32`; safeTop 32; built-in; main.
    - The external screen: frame `-1920,-35,1920,1080`; visible equal to the frame; no areas; safeTop 0; not main.
    - Tests:
      - `testNotchRectOwnerMac` → `645.5,924,179,32`.
      - `testNoNotchIsNil`.
      - `testAutomaticPrefersBuiltInNotch` → one `.notch`.
      - `testClamshellMovesToMainExternalAsPill`: only the external screen, now main → `.pill` at `(-960, 1039)`.
      - `testPillBelowMenuBar`: a screen with visible maxY 1055 and frame maxY 1080 → y 1049.
      - `testAllGivesOnePerScreen`.
      - `testMainWithoutNotchIsPill`.
- [ ] **Step 2: Run them to see them fail.** Run: `swift test --filter 'IslandSettingsTests|IslandGeometryTests'`. Expected: compile failure.
- [ ] **Step 3: Implement** both files, and wire `island` into `TesseractSettings`.
- [ ] **Step 4: Run them to see them pass.** Run the same filter, then `swift test`. Expected: green, with `SettingsTests` unchanged.
- [ ] **Step 5: Commit.** `feat(core): island settings and screen geometry`

### Task 6: Island state machine (core)

**Files:**
- Create: `Sources/TesseractCore/Island/IslandModel.swift`
- Test: `Tests/TesseractCoreTests/IslandModelTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public enum BluetoothKind: Equatable { case headphones, speaker, keyboard, mouse, gameController, generic }
  public enum IslandAlert: Equatable {
      case pluggedIn(percent: Int), unplugged(percent: Int), fullyCharged, lowBattery(percent: Int)
      case bluetoothConnected(name: String, kind: BluetoothKind), bluetoothDisconnected(name: String, kind: BluetoothKind)
      case wifiConnected, wifiDisconnected, timerDone
      public var kind: IslandAlertKind { get }
      public var duration: TimeInterval { get }   // 30 for .timerDone, else 3
  }
  public enum IslandAlertKind { case battery, bluetooth, wifi, timer }
  public enum IslandCompact: Equatable { case nowPlaying, timer }
  public enum IslandPresentation: Equatable { case hidden, compact(IslandCompact), expanded, popup(IslandAlert) }
  public struct IslandModel {
      public static let maxQueuedAlerts = 3
      public static let pausedGrace: TimeInterval = 10
      public init()
      public private(set) var presentation: IslandPresentation
      public private(set) var pausedGraceDeadline: Date?   // host schedules one one-shot timer for it
      public mutating func setNowPlaying(hasTrack: Bool, isPlaying: Bool, now: Date)
      public mutating func pausedGraceEnded(now: Date)
      public mutating func setTimerRunning(_ running: Bool)
      public mutating func setExpandable(_ canExpand: Bool)  // false: nothing playing and timer off
      public mutating func enqueue(_ alert: IslandAlert)
      public mutating func popupFinished()
      public mutating func setExpanded(_ expanded: Bool)    // host calls after its hover/click delays
      public mutating func dropAlerts(of kind: IslandAlertKind)
  }
  ```

The rules:
- **Priority:** pop-up, then Now Playing (playing, or paused within the grace period), then the timer.
- **Paused:** when `isPlaying` turns false, set the deadline to `now + 10`. At the deadline, Now Playing drops out of compact.
- **Pop-ups:**
  - They don't interrupt `expanded`; they wait until it collapses.
  - When the queue is full, the oldest waiting one is dropped.
  - `popupFinished` shows the next pop-up, or returns to the resting state.
- **Expanding:** `setExpanded(true)` is ignored when `setExpandable(false)`.

- [ ] **Step 1: Write the failing tests.**
  - `testHiddenByDefault`.
  - `testPlayingShowsCompactNowPlaying`.
  - `testPausedStaysForGraceThenHides`.
  - `testTimerShowsWhenNothingPlays`.
  - `testNowPlayingBeatsTimer`.
  - `testPopupPreemptsCompactThenReturns`.
  - `testPopupWaitsWhileExpanded`.
  - `testQueueDropsOldestBeyondThree` (enqueue 5 while expanded; after collapsing, the order is alerts 3, 4, 5).
  - `testDisablingKindDropsQueuedAlerts`.
  - `testNotExpandableIgnoresHover`.
  - `testTimerDoneDurationIs30`.
- [ ] **Step 2: Run them to see them fail.** Run: `swift test --filter IslandModelTests`. Expected: compile failure.
- [ ] **Step 3: Implement** `IslandModel`.
- [ ] **Step 4: Run them to see them pass.** Run `swift test --filter IslandModelTests`, then `swift test`. Expected: green.
- [ ] **Step 5: Commit.** `feat(core): island state machine`

### Task 7: Alert detectors and the timer (core)

**Files:**
- Create: `Sources/TesseractCore/Island/IslandAlerts.swift`, `Sources/TesseractCore/Island/IslandTimer.swift`
- Test: `Tests/TesseractCoreTests/IslandAlertsTests.swift`, `Tests/TesseractCoreTests/IslandTimerTests.swift`

**Interfaces:**
- Consumes: `IslandAlert`, `BluetoothKind`.
- Produces:
  ```swift
  public struct BatteryReading: Equatable { public var percent: Int; public var onAC: Bool; public var isCharging: Bool; public var isCharged: Bool }
  public struct BatteryAlertDetector { public init(); public mutating func observe(_ r: BatteryReading) -> IslandAlert? }
  public struct WiFiAlertFilter {
      public static let settle: TimeInterval = 3
      public init()
      public mutating func observe(connected: Bool, at: Date)        // first call sets the baseline only
      public var settleDeadline: Date? { get }                        // host schedules one one-shot
      public mutating func settle(now: Date) -> IslandAlert?
      public mutating func suppress(until: Date)                      // sleep/wake
  }
  public struct BluetoothAlertGate {
      public static let quietPeriod: TimeInterval = 5
      public init()
      public mutating func started(at: Date)                          // launch, switch-on, wake
      public func allows(at: Date) -> Bool
      public static func kind(major: UInt32, minor: UInt32) -> BluetoothKind
  }
  public struct IslandTimer: Equatable {
      public static let presets: [TimeInterval] = [60, 300, 600, 1500]
      public private(set) var endDate: Date?
      public init()
      public mutating func start(duration: TimeInterval, now: Date)
      public mutating func cancel()
      public func remaining(at: Date) -> TimeInterval?                // nil when not running
      public func isFinished(at: Date) -> Bool
      public func minutesLabel(at: Date) -> String                    // ceil(remaining/60), e.g. "5m", "1m"
      public func progress(at: Date) -> Double                        // 1 → 0
  }
  ```

The rules:
- **Battery:**
  - The first reading is the baseline only.
  - `onAC` false→true gives `.pluggedIn(percent)`; true→false gives `.unplugged(percent)`.
  - `isCharged` false→true gives `.fullyCharged`.
  - Off AC, `percent` crossing to ≤ 20 gives `.lowBattery(20)` once per discharge, and crossing ≤ 10 gives `.lowBattery(10)` once. Plugging in re-arms both.
  - Otherwise nil.
- **Bluetooth kind** (major and minor class of device):
  - Major 0x04 (audio): minor 0x01, 0x02 or 0x06 → headphones; 0x05 → speaker.
  - Major 0x05 (peripheral): `minor & 0x10` → keyboard; `minor & 0x20` → mouse; `minor & 0x0F == 0x02` → gameController.
  - Anything else → generic.

- [ ] **Step 1: Write the failing tests.**
  - `testBatteryBaselineSilent`.
  - `testPlugAndUnplug`.
  - `testFullyChargedOnce`.
  - `testLowAt20And10OncePerDischarge` (21→20 alerts; 20→19 doesn't; →10 alerts; plugging in re-arms).
  - `testWiFiFlapIgnored` (off at t, on at t+1: settle at t+3 → nil).
  - `testWiFiChangeReported`.
  - `testWiFiBaselineSilent`.
  - `testWakeSuppressesWiFiChange`.
  - `testWakeSuppressesBluetoothBurst` (`started(at: t)`: `allows(t+4)` false, `allows(t+6)` true).
  - `testBluetoothKinds` (the table above).
  - `testTimerStartRemainingLabel` (300 s: at +1 s gives "5m"; at +241 s gives "1m").
  - `testTimerFinishedDuringSleep` (start 60 s at t; `isFinished(at: t+3600)`).
  - `testTimerCancel`.
- [ ] **Step 2: Run them to see them fail.** Run: `swift test --filter 'IslandAlertsTests|IslandTimerTests'`. Expected: compile failure.
- [ ] **Step 3: Implement** both files.
- [ ] **Step 4: Run them to see them pass.** Run the same filter, then `swift test`. Expected: green.
- [ ] **Step 5: Commit.** `feat(core): battery, Wi-Fi and Bluetooth alert rules and the island timer`

### Task 8: The island window, placement, hover; gate G2

**Files:**
- Create: `Sources/Island/Window/IslandPanel.swift`, `Sources/Island/Window/IslandWindowController.swift`, `Sources/Island/Window/FullScreenDetector.swift`, `Sources/Island/IslandController.swift`, `Sources/Island/Views/IslandRootView.swift`
- Modify: `Sources/TesseractApp/AppState.swift` (own and apply the controller)
- Test: `Tests/IslandTests/IslandControllerTests.swift`

**Interfaces:**
- Consumes: `IslandSettings`, `IslandGeometry`, `IslandModel`, `NowPlayingService`.
- Produces:
  ```swift
  @MainActor public final class IslandController: ObservableObject {
      public init(helperLocation: HelperLocation? = HelperLocation.find(),
                  screens: @escaping () -> [IslandScreen] = IslandController.systemScreens)
      public static func systemScreens() -> [IslandScreen]           // from NSScreen.screens
      @Published public private(set) var model: IslandModel
      public let nowPlaying: NowPlayingService
      public func apply(_ settings: IslandSettings)                  // starts/stops everything; idempotent
      public func screensChanged()                                   // AppState's existing observer calls it
      public func systemDidWake()
      public var placements: [IslandPlacement] { get }               // for tests
      public var panelCount: Int { get }                             // for tests
  }
  ```

What to build:
- **`IslandPanel`** is an `NSPanel` with:
  - `[.borderless, .nonactivatingPanel]`, level `.mainMenu + 3`;
  - `collectionBehavior [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]`;
  - `isOpaque false`, `.clear` background, `hasShadow false`;
  - `canBecomeKey` and `canBecomeMain` false;
  - `orderFrontRegardless()`.
- **The hosting view** returns true from `acceptsFirstMouse`.
- **Size and position:** one panel per placement, sized to the expanded size and anchored at the notch rect's top centre, or at the pill anchor.
- **Hover:**
  - SwiftUI `.onHover` on the drawn shape.
  - If G2 shows it doesn't fire while another app is frontmost, replace it with an `NSTrackingArea` (`[.mouseEnteredAndExited, .activeAlways, .inVisibleRect]`).
  - The host applies `hoverDelay` before `setExpanded(true)`, and 0.3 s before collapsing.
  - With `openOnHover` off, a click toggles instead.
- **`FullScreenDetector`:**
  - It runs on `NSWorkspace.activeSpaceDidChangeNotification`, `didActivateApplicationNotification` and screen changes.
  - It makes one `CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)` call. A screen counts as full screen if a layer-0 window's bounds equal that screen's frame.
  - Compact hides on those screens; pop-ups still show.
- **In this task** the view draws only the black shape in each state, with no content yet. Wire `AppState`:
  - add `let island = IslandController()`;
  - call `island.apply(settings.island)` in `start` and whenever `settings.island` changes;
  - call `island.screensChanged()` from the existing screen observer and `island.systemDidWake()` from the wake observer.

- [ ] **Step 1: Write the failing tests.** Use the injected `screens` closure, and avoid real windows where possible.
  - `testDisabledHasNoPanels`.
  - `testOwnerMacGivesOneNotchPanel`.
  - `testRebuildKeepsOnePanelPerPlacement` (switch the closure to clamshell, call `screensChanged()`: one panel, a pill).
  - `testApplyIsIdempotent`.
  - `testNowPlayingOffStopsService` (after applying `nowPlaying = false`, the service source is `.off`).
- [ ] **Step 2: Run them to see them fail.** Run: `swift test --filter IslandControllerTests`. Expected: compile failure.
- [ ] **Step 3: Implement** the panel, the window controller, the detector, the controller, the root view and the `AppState` wiring.
- [ ] **Step 4: Run them to see them pass.** Run `swift test --filter IslandControllerTests`, then `swift build && swift test`. Expected: green.
- [ ] **Step 5: Commit.** `feat(island): notch panel, placement, hover and full-screen handling`
- [ ] **Step 6: Gate G2, with the owner on their Mac.**
  - Install from source and play music.
  - **Click-through:** click the menu-bar items right beside the notch while the island is hidden and while it's compact. Both must work.
  - **Hover:** with another app frontmost, hover the notch. It expands after about 0.3 s and collapses after leaving.
  - **First click:** clicking a placeholder hit area in the expanded shape registers without first activating Tesseract.
  - If click-through fails, switch to per-state panel sizing (spec, "Clicks must reach the menu bar") and repeat. If hover fails, switch to the `NSTrackingArea`.
  - **If both fallbacks fail, stop and report to the owner.**
  - Record the result in the ledger.

### Task 9: Now Playing views

**Files:**
- Create: `Sources/Island/Views/NowPlayingCompactView.swift`, `Sources/Island/Views/NowPlayingExpandedView.swift`, `Sources/Island/Views/ArtworkCache.swift`, `Sources/Island/Views/DecorativeBars.swift`
- Modify: `Sources/Island/Views/IslandRootView.swift`
- Test: `Tests/IslandTests/ArtworkCacheTests.swift`

**Interfaces:**
- Consumes: `NowPlayingService` (`info`, `hiddenCommands`, `seekHidden`, `perform`, `seek`), `NowPlayingInfo.elapsed(at:)`.
- Produces:
  ```swift
  @MainActor final class ArtworkCache {
      static let side: CGFloat = 128    // pixels
      /// Decodes, scales to `side`×`side` (aspect fill), keeps only the latest; same data → same image without re-decoding.
      func image(for data: Data?, trackKey: String) -> NSImage?
  }
  ```

What to build, from the spec:
- **Compact:** a small rounded artwork image left of the notch, and a still glyph on the right (`waveform`, resolved via `SymbolCompat`). It stays within 40 pt per side.
- **Expanded:**
  - artwork, title, artist;
  - previous / play-pause / next, each shown only if it's in `info.commands` and not in `hiddenCommands`;
  - a seek bar with elapsed and total time, draggable only when `info.canSeek && !seekHidden`.
- **Elapsed time:** `TimelineView(.periodic(from: .now, by: 1))` only while expanded and playing.
- **Decorative bars:** animate only while expanded and playing.
- **Artwork click:** clicking the artwork activates the player app with `NSRunningApplication.runningApplications(withBundleIdentifier:)`.

- [ ] **Step 1: Write the failing tests.**
  - `testScalesToSide`: a 600×600 PNG gives an image whose pixel size is 128.
  - `testSameTrackNotRedecoded`: count the decodes through an injected decoder closure.
  - `testNilDataGivesNil`.
- [ ] **Step 2: Run them to see them fail.** Run: `swift test --filter ArtworkCacheTests`. Expected: compile failure.
- [ ] **Step 3: Implement** the cache and the views.
- [ ] **Step 4: Run them to see them pass.** Run `swift test --filter ArtworkCacheTests`, then `swift build && swift test`. Expected: green.
- [ ] **Step 5: Check the cost live.**
  - With music playing and compact, `top -l 6 -s 2 -pid <pid> -stats cpu,mem` (ignore the first sample) is within the spec's "Music playing, compact" row.
  - Open the island and measure the "Expanded" row.
  - Write the numbers in the ledger.
- [ ] **Step 6: Commit.** `feat(island): now playing compact and expanded views`

### Task 10: Battery, Wi-Fi and Bluetooth pop-ups

**Files:**
- Create: `Sources/Island/Monitors/PowerSourceMonitor.swift`, `Sources/Island/Monitors/WiFiMonitor.swift`, `Sources/Island/Monitors/BluetoothMonitor.swift`, `Sources/Island/Views/AlertView.swift`
- Modify: `Sources/Island/IslandController.swift`, `Sources/Island/Views/IslandRootView.swift`
- Test: `Tests/IslandTests/MonitorWiringTests.swift`

**Interfaces:**
- Consumes: `BatteryAlertDetector`, `WiFiAlertFilter`, `BluetoothAlertGate`, `IslandModel.enqueue`, `dropAlerts(of:)`.
- Produces:
  ```swift
  @MainActor final class PowerSourceMonitor { init(onReading: @escaping (BatteryReading) -> Void); static var hasBattery: Bool { get }; func start(); func stop() }
  @MainActor final class WiFiMonitor { init(onChange: @escaping (Bool) -> Void); func start(); func stop() }
  @MainActor final class BluetoothMonitor {
      enum Access { case allowed, denied, unknown }   // from CBManager.authorization; .denied/.restricted → .denied
      init(onEvent: @escaping (_ connected: Bool, _ name: String, _ major: UInt32, _ minor: UInt32) -> Void)
      static var access: Access { get }
      func start(); func stop()                     // keeps and unregisters every IOBluetoothUserNotification
  }
  // IslandController additions:
  @Published public private(set) var bluetoothAccess: BluetoothMonitor.Access   // read by the Island page (Task 12)
  public static var hasBattery: Bool { get }
  ```

The pieces:
- **Power:** `IOPSNotificationCreateRunLoopSource` on the main run loop, read via `IOPSCopyPowerSourcesInfo` and `IOPSGetPowerSourceDescription` (keys `Current Capacity`, `Max Capacity`, `Power Source State`, `Is Charging`, `Is Charged`).
- **Wi-Fi:** `NWPathMonitor(requiredInterfaceType: .wifi)` on a private queue, hopping to main.
- **Bluetooth:** `IOBluetoothDevice.register(forConnectNotifications:selector:)`, plus a per-device `register(forDisconnectNotification:selector:)`.
- **The controller:**
  - starts each monitor only while its switch is on and the island is on;
  - calls `BluetoothAlertGate.started` on start and on wake, and `WiFiAlertFilter.suppress(until: now + 5)` on wake;
  - schedules one one-shot timer for `settleDeadline`;
  - drops queued alerts of a kind that's switched off.
- **`AlertView`:** one symbol and one short line per alert (for example "Charging · 42 %", "AirPods connected", "Wi-Fi disconnected", "Battery low · 10 %").

- [ ] **Step 1: Write the failing tests.** Inject fake monitors through `IslandController` init parameters (add `monitors: IslandMonitors = .system`, where `IslandMonitors` is a struct of three factory closures).
  - `testBatteryOffDoesNotStartMonitor`.
  - `testBluetoothOffByDefaultNotStarted`.
  - `testUnpluggedReadingQueuesAlert`.
  - `testSwitchingWiFiOffDropsQueued`.
- [ ] **Step 2: Run them to see them fail.** Run: `swift test --filter MonitorWiringTests`. Expected: compile failure.
- [ ] **Step 3: Implement** the monitors, the wiring and `AlertView`.
- [ ] **Step 4: Run them to see them pass.** Run `swift test --filter MonitorWiringTests`, then `swift build && swift test`. Expected: green.
- [ ] **Step 5: Commit.** `feat(island): battery, Wi-Fi and Bluetooth pop-ups`

### Task 11: Timer in the island and the menu

**Files:**
- Create: `Sources/Island/Views/TimerRingView.swift` (an `NSViewRepresentable` around a `CAShapeLayer`), `Sources/Island/Views/TimerPresetsView.swift`
- Modify: `Sources/Island/IslandController.swift`, `Sources/Island/Views/IslandRootView.swift`, `Sources/TesseractApp/AppDelegate.swift` (the Timer submenu)
- Test: `Tests/IslandTests/IslandTimerControllerTests.swift`

**Interfaces:**
- Consumes: `IslandTimer`, `IslandModel.setTimerRunning`, `.enqueue(.timerDone)`.
- Produces (on `IslandController`):
  ```swift
  @Published public private(set) var timer: IslandTimer
  public func startTimer(_ duration: TimeInterval)
  public func cancelTimer()
  public var timerAvailable: Bool { get }   // island.enabled && island.timer
  func timerFired()                          // internal; the one-shot end timer and tests call it
  ```

What to build:
- **The ring:**
  - A `CABasicAnimation` on `strokeEnd` from `progress(at: now)` to 0, over `remaining(at: now)`, with `isRemovedOnCompletion = false`.
  - Restart it from the wall-clock end date on `systemDidWake()` and whenever the view reappears.
- **The minutes label:** a one-shot timer at each minute boundary while compact is shown.
- **Finishing:**
  - One one-shot `Timer` fires at `endDate`. On wake, check `isFinished`.
  - Then enqueue `.timerDone` and play `NSSound.beep()` (it respects the user's alert volume and mute).
  - It closes on click or after 30 s.
- **The menu:**
  - A **Timer** submenu with "1 Minute", "5 Minutes", "10 Minutes" and "25 Minutes", plus **Cancel Timer** while one runs.
  - It's hidden when `timerAvailable` is false.
  - Turning off `timer` or `enabled` cancels the running timer.

- [ ] **Step 1: Write the failing tests.**
  - `testStartSetsRunningAndCompact`.
  - `testCancelReturnsHidden`.
  - `testDisablingTimerCancels`.
  - `testFinishEnqueuesTimerDone` (inject a clock, call the controller's `timerFired()` test hook).
  - `testWakeAfterEndEnqueuesOnce`.
- [ ] **Step 2: Run them to see them fail.** Run: `swift test --filter IslandTimerControllerTests`. Expected: compile failure.
- [ ] **Step 3: Implement** the ring, the presets, the controller methods and the submenu.
- [ ] **Step 4: Run them to see them pass.** Run `swift test --filter IslandTimerControllerTests`, then `swift build && swift test`. Expected: green.
- [ ] **Step 5: Check the cost live.** With a 25-minute timer running in compact and nothing playing, measure CPU. It must be within the "Island on, nothing playing" row plus the ring's small window-server cost. Record the number in the ledger.
- [ ] **Step 6: Commit.** `feat(island): preset timer with a countdown ring`

### Task 12: Settings page, menu item, first-run guide, docs

**Files:**
- Create: `Sources/TesseractApp/UI/IslandPage.swift`
- Modify: `Sources/TesseractApp/UI/SettingsWindow.swift` (add `case island` between `lid` and `advanced`: title "Island", symbol `capsule.fill` via `SymbolCompat`, its own tint), `Sources/TesseractApp/AppDelegate.swift` (the **Island** checkmark item, below Lid Effects), `Sources/TesseractApp/UI/OnboardingView.swift` (replace the "arrives in the next update" line with an Island row and switch), `Sources/TesseractApp/UI/AdvancedPage.swift`, `Sources/TesseractCore/ResourceSampler.swift`, `scripts/build.sh` (default `VERSION="0.3.0"`), README, AGENTS.md (layout, rules 5 and 6, verification), CHANGELOG, `docs/assets/screenshots/` (regenerate)
- Test: `Tests/TesseractCoreTests/ResourceSamplerTests.swift` (extend)

**Interfaces:**
- Consumes: `IslandController` (`nowPlaying.source`, `bluetoothAccess`, `hasBattery`), `IslandSettings`.
- Produces: `public func residentBytes(pid: pid_t) -> UInt64?` on `ResourceSampler` (via `proc_pid_rusage`; nil when the process is gone). The Advanced page reads `island.nowPlaying.helperPID`.

The page, built like the Lid Effects page:
- **Intro sentence:** "A black island grows from the notch to show what's playing, short alerts and a timer."
- **Main switch** on top.
- **"Show on" group:** the screen choice (Automatic / Main screen / All screens), "Open on hover" and the delay slider (0.1–1 s).
- **"Activities" group:** one switch per activity, each with one line of explanation. The Battery switch is hidden without a battery.
  - The Bluetooth line says it asks for Bluetooth access.
  - When `bluetoothAccess == .denied`: "Bluetooth access is off." with an **Open System Settings** button (`x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth`).
- **Now Playing status line:** "Source: All music apps" or "Source: Spotify and Music only".
- **Control note:** when a command is hidden: "This player can't be controlled from the island."
- **Advanced page:** adds "Music helper: N MB" while `nowPlaying.helperPID` is set.

- [ ] **Step 1: Write the failing test.** `testResidentBytesForOwnPid` (non-nil and > 0) and `testResidentBytesForDeadPidIsNil` (pid 999999).
- [ ] **Step 2: Run it to see it fail.** Run: `swift test --filter ResourceSamplerTests`. Expected: compile failure.
- [ ] **Step 3: Implement** the sampler method, the page, the sidebar case, the menu item, the onboarding row and the Advanced line. Then update:
  - **AGENTS.md:** rule 6 is replaced by "Island controls are shown from v0.3"; rule 5 lists the Bluetooth and Automation prompts; the Layout table gains `Sources/Island/`, `ThirdParty/` and `scripts/build-helper.sh`; "How to verify" gains the helper check (`--now-playing-check`, and no helper with the island off: `pgrep -f mediaremote-adapter` → nothing).
  - **README:** an Island section.
  - **CHANGELOG `[Unreleased]`:** Added/Changed for 3a.
- [ ] **Step 4: Run and regenerate.**
  - Run: `swift build && swift test && .build/debug/Tesseract --render-screenshots docs/assets/screenshots`. Expected: green, plus the PNGs including the Island page. Convert them as the existing README images are.
  - The screenshot renderer must not start the island or the helper.
- [ ] **Step 5: Commit.** `feat(app): Island settings page, menu item and first-run row`

### Task 13: Whole-stage verification

**Files:**
- Create: `.superpowers/sdd/2026-12-16-tesseract-stage3a-island/owner-checklist.md`, `.superpowers/sdd/2026-12-16-tesseract-stage3a-island/progress.md` (the ledger; started in Task 1)

- [ ] **Step 1: Run the build and tests.**
  - Run: `swift build && swift test && scripts/build.sh && lipo -archs dist/Tesseract.app/Contents/MacOS/Tesseract && codesign --verify --strict --deep dist/Tesseract.app`.
  - Expected: green; `x86_64 arm64`; no output from verify.
- [ ] **Step 2: Check resources against every row of the spec's budget table**, using the AGENTS.md method (close Settings, ignore the first `top` sample, use `footprint`).
  - Include "Island off: no helper process" (`pgrep -f mediaremote-adapter.pl` → nothing).
  - Include the helper's RSS from `ps -o rss=`.
  - Record the numbers in the ledger and in AGENTS.md's reference numbers.
- [ ] **Step 3: Write the owner's checklist** from the spec's "Owner's hands-on checklist" (items 1–8). Item 1 is the first real check that controls work with Spotify.
- [ ] **Step 4: Whole-branch review.** Dispatch the final reviewer on `main..feat/stage3a` with the spec and this plan. Fix Critical and Important findings in their own commits, and re-review.
- [ ] **Step 5: Hand over to the owner.** Give them the checklist. Release v0.3.0 only after the owner approves, following AGENTS.md "Releases" and publishing as Soumen-Developer.
