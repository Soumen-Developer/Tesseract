# AGENTS.md

A guide for coding agents (and humans) working on **Tesseract**, a macOS 13+ menu-bar app.
v0.1 did live video wallpapers, v0.2 added picture wallpapers and lid effects, and v0.3 adds the notch island (see the
design specs in `docs/superpowers/specs/`). It is a single Swift package with no Xcode project and no
third-party dependencies. Licence: GPL-3.0-only.

## Commands

Run everything from the repository root.

| Task | Command | Notes |
|---|---|---|
| Build (debug) | `swift build` | Binary at `.build/debug/Tesseract`. `swift build` doesn't build the music helper: run `scripts/build-helper.sh .build/mediaremote-adapter` once (and after changing `ThirdParty/`) so debug runs and the helper's live tests find it. |
| Test | `swift test` | XCTest, the full suite. The HEVC optimizer test skips itself when VideoToolbox lists no HEVC encoder or the HEVC export preset can't handle its fixture (some CI runners). The fixture writer and the export it waits for throw after a deadline instead of hanging. If a run hangs, kill it after 15 minutes; CI does the same. |
| Release build | `scripts/build.sh [--version X.Y.Z]` | Universal (arm64 + x86_64) `dist/Tesseract.app`, `dist/Tesseract.zip`, `dist/Tesseract-<version>.zip`. Signs with `Tesseract Self-Signed` if it's in the keychain, otherwise ad-hoc (prints a warning). Version defaults to `0.3.0`. |
| Install from this checkout | `scripts/install.sh --from-source` | Runs `build.sh`, installs into `/Applications` (or `~/Applications`), launches with `--background`. Add `--no-launch` to skip the launch. |
| Install the latest release | `scripts/install.sh` | Downloads `releases/latest/download/Tesseract.zip`. `TESSERACT_ZIP_URL` overrides the URL (any curl URL, including `file://`). |
| Uninstall | `scripts/install.sh --uninstall` | Quits the app, runs it with `--restore-wallpaper-and-quit` (restores the original wallpapers and unregisters Open at login), moves the app to the Trash, then asks before trashing the library; a yes also exports the settings to `~/.Trash/Tesseract-settings-<timestamp>.plist` before `defaults delete` (no terminal means no). System Events is only asked when LiveWallpaper prototype files exist. Never run it against the owner's Mac. |
| Lid smoothness | `scripts/lid-perf.sh [--seconds N] [--demo EFFECT [--desktop]]` | Quits the installed app, relaunches it with `--background --lid-perf` (plus `--lid-demo EFFECT --lid-demo-duration N [--lid-demo-mode desktop]` with `--demo`), records (real lid: move it after the countdown), prints the `perf` lines, saves them to `$OUT` (default a temp file) and, if it was running before, relaunches the app with `--background`. Targets below under "Lid smoothness". |
| Signing identity | `scripts/create-signing-cert.sh` | One-time: creates `Tesseract Self-Signed` in the login keychain. `--export` writes the `.p12` and password for the release secrets into `$TMPDIR/tesseract-signing/`. Interactive (keychain prompts), so leave it to the owner. |
| Screenshots | `swift build && .build/debug/Tesseract --render-screenshots docs/assets/screenshots` | Writes `general.png`, `wallpaper.png`, `lid.png`, `island.png`, `lid-effects.png` (the whole effect grid, in a window made tall enough for it), `lid-finetune.png` (the Lid Effects page scrolled to Fine-tune, with "Fixed starting angle" on), `picture-options.png` (the Picture Options sheet for the demo picture, with Fit, dim, a tint and subtle motion set), `advanced.png`, `about.png`, `onboarding.png` and `onboarding-features.png` (2×) from demo data (four painted videos and one painted picture). The Lid Effects page and the guide's lid option are drawn as if the Mac had the lid-angle sensor. Never touches the real library or wallpaper, and never starts the island or the music helper (the Island page shows no Now Playing source line there). The README uses JPEG copies to keep the repo small: `for f in docs/assets/screenshots/*.png; do sips -s format jpeg -s formatOptions 85 "$f" --out "${f%.png}.jpg"; done; rm docs/assets/screenshots/*.png`. |

### Launch arguments

| Argument | Effect |
|---|---|
| `--background` | Don't open Settings at launch (the first-run guide still shows if it isn't finished). |
| `--start-paused` | Start paused for this session only; the saved setting is unchanged. Use it for resource checks. |
| `--restore-wallpaper-and-quit` | Restore the original system wallpapers, save, unregister Open at login, quit. |
| `--render-screenshots <dir>` | Render the settings pages and the guide to PNGs, then quit. |
| `--render-lid-frames <effect> <dir> [image] [p,p,…]` | Render a built-in test picture (gradient, grid, text-like windows, a Dock row), or `image`, through the lid effect named by its stored name (`duo`, `fade`, `iris`, `tilt`, …) offscreen at p = 0, 0.25, 0.5, 0.75 and 0.9, or at the comma-separated progress values given, into `<dir>/<effect>-<p>.png` (blur on; defocus, tilt and reference angle of a lid closing from 130°, `LidVisualState.at(progress:reference:)`), then quit. Never starts AppState. Use it to check an effect by eye (the Read tool shows PNGs). |
| `--lid-diagnostics` | Read the lid-angle sensor for 10 s with lid effects on (whatever the saved setting), printing `angle=… rate=…Hz target=… progress=…` about 4 times a second, then quit. Prints `lid sensor: not available` and exits 0 without the sensor. Never starts AppState (no wallpaper windows, no status item), so quit the running app first if you want a clean reading. Expect `rate=4Hz` while the lid is still and `rate=60Hz` while it moves. |
| `--now-playing-check` | Check the bundled music helper (`Contents/Resources/MediaRemoteAdapter/`; in debug builds `.build/mediaremote-adapter/`, made by `scripts/build-helper.sh`): prints `helper: found\|missing`, `self-test: pass\|fail`, `playing: yes\|no`, `player: <bundle id or ->`, `commands: <names>` (never a title), then exits 0 if the self-test passes, 1 otherwise. Never starts AppState; safe beside the running app. |
| `--lid-demo [effect]` | Start normally, then play the lid demo sweep (3 s, or `--lid-demo-duration`) on the built-in screen's wallpaper with that effect (any stored name: `duo`, `fade`, `iris`, `tilt`, …; default `duo`), drawn with Metal from the playing video (or a still of the system wallpaper), without changing the saved settings. Logs `lid-demo effect=… p=… source=… surface=… drawn=… presentedFrames=… player=… playing=…` (read from the lid surface) when progress first reaches 0.5 and at the peak, `lid-demo end …` when the effect ends and `lid-demo after-end …` 2 s later (surface removed, video playing as before). Tesseract keeps running. |
| `--lid-demo-mode desktop` | With `--lid-demo <effect>` (any stored effect name: `duo`, `fade`, `iris`, `tilt`, …): play the demo in full-desktop mode, if Screen Recording is already granted (never requested here). Logs `lid-demo desktop p=… window=… level=… stream=… frames=… clock=… drawn=… presented=…` and `lid-demo desktop after-end …` 2 s after the end. Without the permission it logs the fallback and plays the wallpaper-only demo. |
| `--lid-demo-duration <s>` | With `--lid-demo`: the sweep's length, 1…20 s (clamped; default 3). The sweep is 120° → 20° over 40 %, a 20 % hold, then back; 10 s moves at 25°/s, a typical hand speed. |
| `--lid-perf` | Off by default. Every lid session (demo or real lid, either mode) logs one line per second of presentation time, `perf mode=… effect=… drawn=… ticks=… frames=… p50ms=… p95ms=… stalls=… velCV=… gpuMs=<p50>/<p95> mainBlockedPct=… mainMaxMs=…`, then a `perf session … seconds=… moving=… stallPct=… refreshMs=…` line over the whole session when it ends (category `perf`). `frames` are presented frames; `p50ms`/`p95ms` and `stalls` (> 1.5 refreshes) count present intervals while moving; `velCV` is the stutter investigation's velocity CV (median over 30-step chunks); `gpuMs` is per command buffer; `mainBlockedPct` comes from a 10 ms main-queue heartbeat. Off, none of it runs (no heartbeat timer, no GPU completion handlers, no bookkeeping): `LidPerf` in `Sources/LidRender/LidPerf.swift`. |

The lid demo lines go to the unified log, subsystem `io.github.soumen-developer.tesseract`,
category `lid` (the `--lid-perf` lines: category `perf`), as public values:
`log show --last 2m --style compact --predicate 'subsystem == "io.github.soumen-developer.tesseract"'`.

Opening the app while it's running (`open -a Tesseract`, a Finder double-click) shows Settings.
The menu-bar icon can be hidden behind the notch, so this is the reliable way in.

**Careful:** running `.build/debug/Tesseract` (or the installed app) without a one-shot flag
(`--render-screenshots`, `--render-lid-frames`, `--lid-diagnostics`, `--now-playing-check`) starts
the real app. It uses the real library in `~/Library/Application Support/Tesseract/`, changes the
real desktop wallpaper and, with the island on, shows the island and starts the music helper.

## Layout

| Path | What it is |
|---|---|
| `Package.swift` | SwiftPM manifest: `platforms: [.macOS(.v13)]`, Swift 5 language mode, product `Tesseract`. |
| `Sources/TesseractCore/` | Logic with no UI, all unit-tested: `Settings` (model + pause rules), `SettingsStore` (UserDefaults, field-tolerant decoding), `VideoItem` (a video or, with `kind: .image`, a picture), `VideoLibrary` (library.json, video and picture import, thumbnails), `PictureOptions` (per-picture placement, dim, blur, tint, motion; `SlideshowSettings`, `SlideshowDeck`), `VideoOptimizer` (target size, HEVC export), `PlaybackPolicy` (pure `shouldPlay`), `ResourceSampler` (task_info CPU and memory), `WallpaperOwnership`. |
| `Sources/TesseractCore/Lid/` | Pure lid logic, unit-tested: `LidMath` (report decoding, smoothstep progress from the threshold down to 5°, smoothing), `LidVisualState` (Mac Duo's progress, defocus and tilt curves, the reference angle and its 0.6 s eased clear), `LidStillness` (dwell with a 2° hysteresis anchor), `LidPollingPolicy` (0 / 4 / 60 Hz), `LidPresets` (modes, decode-only legacy presets), `LidEngine` (progress + stillness, the start angle (the resting angle, else the first reading) and the 2° activation, `LidModeResolver`), `LidRestingReference`, `LidBanner` (what the Lid Effects page warns about). `LidSettings` lives in `Settings.swift`. |
| `Sources/TesseractCore/Island/` | Pure island logic, unit-tested: `IslandSettings` (its own per-field decoder), `IslandGeometry` (notch or pill placement per screen, clamshell), `IslandModel` (the state machine: hidden, compact, expanded, pop-ups and their queue and priorities), `NowPlaying` (the helper's JSON lines merged into a full state, elapsed time extrapolated), `FallbackNowPlaying` (Spotify and Music's broadcast messages), `IslandAlerts` (battery transitions, the Wi-Fi flap filter, the Bluetooth quiet period), `IslandTimer` (presets, the end across sleep). |
| `Sources/Island/` | The island at runtime (depends on `TesseractCore`): `IslandController` (`@MainActor`; `apply(IslandSettings)` starts or stops everything; with the island off it holds no panels, observers, timers, monitors or helper; one-shot timers only), `Window/` (`IslandPanel`, a non-activating `NSPanel` above the menu bar sized to each state's shape outside a transition; `IslandWindowController` (a state change springs the drawn shape inside a panel covering both shapes, then gives the panel the new shape's frame at a one-shot settle; no window-frame animation); `IslandMotion` (the spring and fade values, Reduce Motion's ease, and `IslandTransitionPlan`, the panel frames of a transition); `FullScreenDetector`, one window-list check per space or app change), `Views/` (compact and expanded Now Playing, the seek scrub, pop-ups, the timer presets and its Core Animation ring), `NowPlaying/` (`NowPlayingHelper` runs the bundled helper, `NowPlayingService` picks the helper or the fallback and restarts with back-off, `FallbackSource` listens to Spotify and Music and controls them with AppleScript, `HelperLocation`, `LineSplitter`), `Monitors/` (`PowerSourceMonitor` with IOKit power-source notifications, `WiFiMonitor` with `NWPathMonitor`, `BluetoothMonitor` with IOBluetooth connect notifications; each exists only while its switch is on). |
| `Sources/Wallpaper/` | The engine: `WallpaperController` (one desktop window per screen, one shared `AVPlayer` per distinct video, pictures baked once per screen size and cached, cut or crossfade swaps, pause wiring, `setLid` for the wallpaper-only lid effect), `WallpaperWindow` (desktop-level window with an `AVPlayerLayer`, or a picture layer with an optional Core Animation zoom and pan; hosts the lid surface on top during a session), `PictureCompositor` (bakes placement, blur, tint and dim into one image), `WallpaperLidSession` (one lid session: a `LidSurface` over the built-in screen's video or picture), `VideoFrameSource` (the playing video through an `AVPlayerItemVideoOutput`, attached only during a session, following looped and replaced items), `StillFrameSource` (the system wallpaper as a still, when that screen shows no video, and the lid source for a picture: the shown frame, cropped to its frozen zoom and pan), `SystemWallpaper` (still frame, save and restore the originals). |
| `Sources/Lid/` | Lid effects at runtime: `LidSensor` (IOKit HID reader on its own queue: usage page `0x20`, usage `0x8A`, feature report 1), `LidController` (`@MainActor`: polling, engine, no animation timer: `onOutput` fires only on active/inactive transitions and mode changes, and `motionSnapshot()` gives a surface the progress at any presentation time; demo sweep; backs off to one retry every 5 s if the sensor fails), `LidMotionModel` (the lock-protected estimator, engine and Mac Duo clear behind the snapshot), `DesktopCapture` (ScreenCaptureKit stream of the built-in display, excluding only the overlay window so the live wallpaper is captured; it is the surface's frame source), `DesktopFoldOverlay` (a display-linked `LidSurface` in the overlay window, with a watchdog on the clock and the session) and `FoldOverlayWindow`. |
| `Sources/LidRender/` | The shared lid renderer: `LidShaders` (Metal source compiled at runtime, one pipeline per effect via the function constant `effectIndex`; Duo, Ghost, Roll, Shutter, Flex, the pyramid sampler and downsample kernel are Mac Duo ports), `LidRenderer` (pipelines, async warm-up, blur pyramid, encode, offscreen render), `LidDisplayClock` (`CAMetalDisplayLink` on 14+, `CVDisplayLink` on 13), `LidSurface` (a `CAMetalLayer` drawn once per refresh off main), `LidFrameSource`, `LidFrameDump` (`--render-lid-frames`), `LidTesseract` (Tesseract Fold's wireframe, projected on the CPU per frame), `LidShatter` (Shatter's 36 shards: their cracks and fall per frame, and their polygons, fixed per size, drawn as triangles by Shatter's own vertex and fragment stages), `LidDissolve` (Pixel Dissolve's per-frame block table, filled by a small compute pass), `LidPerf` (`--lid-perf`: per-second smoothness lines and the main-thread heartbeat, only when enabled). |
| `Sources/TesseractApp/` | The app: `main.swift`, `AppDelegate` (lifecycle, launch arguments, status item with a **Lid Effects** item that carries a checkmark while on), `AppState` (`@MainActor`, owns settings, library and controller), `LoginItem` (`SMAppService`), `Brand/TesseractMark` (vector logo), `UI/` (glass helpers, settings window and pages including `LidPage` and `IslandPage`, first-run guide, screenshot renderer). `AppState` also wires the lid controller and the island controller (including screen-change and wake notifications) and the Screen Recording flow. The status menu has an **Island** item (checked while on) and a **Timer** submenu (shown while the island and its timer are on). |
| `Tests/TesseractCoreTests/` | XCTest suites for the core (including the `Lid*Tests`), plus `TestVideo.swift`, which generates fixture videos with `AVAssetWriter`. |
| `Tests/LidTests/` | XCTest suites for the `Lid` module: sensor back-off and stopping, controller polling, clamshell mode, wake and sensor re-probing, desktop mode, the motion snapshot and transition-only outputs, the motion model, the fold overlay (timeout, watchdog, display removal, drawing off main). |
| `Tests/IslandTests/` | XCTest suites for the `Island` module: the controller (panels per placement, rebuilds on screen changes, hover, full screen), the monitor wiring (each monitor only while its switch is on, Bluetooth access read only then), the timer and its ring, the Now Playing service (helper and fallback, restarts, hidden commands), the helper process (its live tests skip when the helper isn't built or its self-test fails, and check that killing the parent leaves no helper), the line splitter, the artwork cache, the views and the seek scrub. |
| `Tests/WallpaperTests/` | XCTest suites for the wallpaper lid path: the video source across item swaps (queued loop items warmed, the track's transform and pixel aspect carried) and its outputs attached only during a session, the still source, the session's surface over the (always visible) player, the controller's routing (video or still, an end during a pending still load) with an injected environment, and pictures (baked options, placement, motion paused by the pause rules, crossfade swaps, the picture as the lid source). They skip without a screen or a Metal device. |
| `Tests/LidRenderTests/` | XCTest suites for `LidRender` (Metal tests skip without a device): uniform layout against shader reflection, every pipeline builds, transparency at p = 0 and the alpha fade-in, Duo's hinge and top mapping, every effect the identity at p → 0 and changed at p = 0.5, the pyramid budget, a report-only GPU benchmark per effect at 2940×1912 (`lid-gpu …` lines; skipped on CI and on a paravirtual GPU), Ghost's own Perspective, Shatter's shards staying local to their grid cell and its triangles tiling the screen back to front, Pixel Dissolve's table covering every block the shader reads, the `--render-lid-frames` progress list, `pyramidLevelsNeeded` covering what each shader samples (drawn with the levels asked for vs every level), Shatter's shard buffer size tied to the shader's `static_assert`, the surface's clock stopping on `end` and drawing only on change, and `LidPerf`'s numbers (velocity CV, stalls, percentiles) and its heartbeat running only with `--lid-perf` during a session. |
| `Resources/AppIcon.icns` | App icon, made by `scripts/make-icon.swift`. |
| `Resources/Tesseract.entitlements` | `com.apple.security.automation.apple-events`, so the hardened-runtime app may ask for Automation (the fallback's Spotify and Music controls). `build.sh` signs the app with it. |
| `ThirdParty/mediaremote-adapter/` | The music helper, vendored at v0.9.1 (BSD-3, `LICENSE` kept, entry in `ATTRIBUTION.md`): a framework that `/usr/bin/perl` loads to read and control Now Playing for every app. Changed files say so at their top; `src/adapter/parent_watch.m` (added) makes it exit when Tesseract does. |
| `scripts/build-helper.sh` | `scripts/build-helper.sh <out-dir>` builds the helper with `clang` (universal framework, test client, the `.pl` script), signed like the app. `build.sh` runs it into `Contents/Resources/MediaRemoteAdapter/`; for debug runs and tests, run it into `.build/mediaremote-adapter/`. |
| `scripts/` | `build.sh`, `build-helper.sh`, `install.sh`, `lid-perf.sh` (smoothness capture), `create-signing-cert.sh`, `make-icon.swift`. |
| `.github/workflows/` | `ci.yml` (build and test every push and PR), `release.yml` (tags `vX.Y.Z` become GitHub releases). |
| `docs/assets/` | `logo.png`, `icon.png` and `screenshots/*.jpg` for the README. |
| `docs/superpowers/` | Design spec and implementation plans. |
| `README.md`, `CHANGELOG.md`, `ATTRIBUTION.md`, `LICENSE` | Public docs. `CLAUDE.md` only points here. |

Runtime data: videos, pictures (`<id>-picture.<ext>`), `<id>.jpg` thumbnails and `library.json` live in
`~/Library/Application Support/Tesseract/Library/`. Settings are in the UserDefaults domain
`io.github.soumen-developer.tesseract`.

## Rules

1. **Low resource use is a hard rule.** Nothing renders, decodes or polls while it can't be seen.
   - Pause on events (occlusion, sleep, lock, power-state notifications), never with polling loops.
   - Timers run only while their result is visible. For example, the Advanced page's sampler
     runs once a second only while that page is open.
   - One `AVPlayer` per distinct video, shared across screens.
   - Budget on an M3 Air: idle (paused or covered) about 0 % CPU and under 60 MB; playing 3 % CPU
     or less. Re-measure after any change to playback or windows (see below).
   - Lid effects: no sensor polling when they're off or the sensor is missing (only one-shot
     existence checks: at launch, and while it hasn't been found, on a screen change or when the
     Lid Effects page opens, at most once a second), and no reads or checks at all with no
     built-in screen (clamshell mode); 4 Hz while the lid is still (≤ 0.5 % CPU over idle);
     60 Hz only while it moves, back to 4 Hz after 1.5 s. Polling drops after 1.5 s, but the
     effect stays (and, for Whole desktop, the stream runs) until the clear time. No
     ScreenCaptureKit stream and no Metal drawing at rest (lid above the threshold, or the effect
     cleared), and no timer or display clock outside a lid session (the display link runs from
     a session's begin to the end of its clear). `--lid-perf` adds its heartbeat and GPU timing
     only when passed, and only during a session.
   - The island: event callbacks only (power sources, `NWPathMonitor`, IOBluetooth, distributed
     notifications, the helper's stream). Its timers are one-shots, and nothing animates while it
     is hidden or compact except the timer ring (one Core Animation animation). The music helper
     runs only while the island and Now Playing are both on, and never outlives Tesseract. With
     the island off there are no panels, monitors, timers or helper.
2. **macOS 13 is the floor.** Keep `platforms: [.macOS(.v13)]`. Every API newer than macOS 13
   goes behind `if #available(macOS NN, *)` with a working fallback.
3. **Liquid Glass only behind both guards:** `.glassEffect` must be inside `#if compiler(>=6.2)`
   *and* `if #available(macOS 26, *)`, with an `NSVisualEffectView` blur as the fallback. Keep it
   in `UI/Glass.swift`.
4. **Universal binary.** Release builds are `--arch arm64 --arch x86_64`. Don't add
   architecture-specific code without both paths.
5. **Permissions only on demand.** Ask for a permission at the moment the feature that needs it
   is switched on, never at launch. There are three:
   - **Screen Recording**, only when the user picks Whole desktop on the Lid Effects page
     (`CGRequestScreenCaptureAccess` is called from nowhere else).
   - **Bluetooth**, only when Bluetooth alerts are switched on (the Bluetooth monitor's start is
     the first IOBluetooth call; `CBManager.authorization` is read only while they're on).
   - **Automation** (control Spotify or Music), only on the first control press while Now Playing
     uses the Spotify and Music fallback.
6. **Stage discipline.** Island controls are shown from v0.3. Lid controls are shown only on
   Macs with the lid-angle sensor.
7. **Commits:** short conventional messages (`feat(core): …`, `fix(app): …`, `docs: …`). Make
   them with the owner's own git identity. **Never add `Co-Authored-By`, "Generated with …" or
   any other AI attribution lines** to commits or PRs. This is the owner's standing rule.
8. **Borrowed code:** anything taken from another project keeps its original copyright and
   licence header, notes what was changed, and gets an entry in `ATTRIBUTION.md`. Only bring in
   GPL-3.0-compatible licences.
9. **Tests:** pure logic goes in `TesseractCore` with XCTest coverage. Keep `swift build` and
   `swift test` green before committing.
10. **Updating the docs:** if you change a command, flag or launch argument, update the README,
    this file and `CHANGELOG.md` (under `[Unreleased]`) in the same change.

## How to verify

### Build and tests

```bash
swift build && swift test
scripts/build.sh                         # expect "==> Done" and lipo listing "x86_64 arm64"
codesign -dv dist/Tesseract.app 2>&1 | grep -E 'Authority|Signature'
```

### The wallpaper windows exist

Install (`scripts/install.sh --from-source`), then list Tesseract's windows. Expect **one window
per screen at layer -2147483623**, which is `CGWindowLevelForKey(.desktopWindow)`. A layer-0
window is the Settings window.

```bash
swift -e 'import CoreGraphics
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as! [[String: Any]]
for w in list where (w[kCGWindowOwnerName as String] as? String) == "Tesseract" {
    let b = w[kCGWindowBounds as String] as! [String: Any]
    print("layer=\(w[kCGWindowLayer as String]!) bounds=\(b["X"]!),\(b["Y"]!) \(b["Width"]!)x\(b["Height"]!)")
}
print("desktop level =", CGWindowLevelForKey(.desktopWindow))'
```

### Resource use

```bash
PID=$(pgrep -f '/Tesseract.app/Contents/MacOS/Tesseract' | head -n 1)
footprint "$PID" | head -n 5                 # physical footprint (memory)
top -l 6 -s 2 -pid "$PID" -stats cpu,mem     # ignore the first sample: it is always 0.0
```

Measure twice: once playing (a normal launch, desktop visible, Settings closed), and once paused
(`osascript -e 'quit app "Tesseract"'`, then `open -a Tesseract --args --start-paused`). The
Settings window costs extra CPU and memory while open, so close it before measuring. Reference
numbers (M3 Air, macOS 27.2, two screens, one 2560×1440 HEVC video): playing about 1.7 % CPU
(peak 3.1 %) at 40–53 MB; paused 0.0 % at 20 MB; covered about 0 %.

Lid effects add a third state (lid effects on, lid still). Switch them on in Settings › Lid
Effects (or in the stored settings: JSON under the key `tesseract.settings`, field `lid.enabled`,
with the app quit), relaunch, and compare with the paused figure. Then check the polling rate and
that nothing reads the sensor when they're off:

```bash
osascript -e 'quit app "Tesseract"'
/Applications/Tesseract.app/Contents/MacOS/Tesseract --lid-diagnostics   # expect rate=4Hz, lid still
# With lid effects off and the app running normally: no HID read frames.
sample "$PID" 3 | grep -E 'IOHIDDeviceGetReport|LidSensor'           # expect no output
```

Reference numbers (v0.2, same Mac, external display attached): paused 0.0 % at 21 MB; paused
with lid effects on and the lid still about 0.1 % (0.0–0.2 %, 8 samples of `top -l 9 -s 2`) at
22 MB; playing about 2.7 % with lid effects off and 2.9 % with them on, 22 MB.

Island (v0.3, same Mac): island on, nothing playing, 0.1 % CPU at 24–27 MB footprint, flat over
88 minutes; the music helper (`pgrep -f mediaremote-adapter`) 0.0 % at 6–17 MB resident.

### Lid smoothness

`scripts/lid-perf.sh --demo <effect> [--desktop]` plays the 10 s demo sweep with `--lid-perf`
(R3: install from source first; it quits and relaunches the installed copy). Check `uptime` first
and quote the load average next to every number. Targets for each `perf session` line: `velCV`
under 0.15, `stallPct` at most 1, `mainBlockedPct` under 5, the p95 of `gpuMs` at most 4. In
Wallpaper only mode nothing is presented while windows cover the desktop (`frames=0`, and the
display link ticks only a few times a second): measure it on an uncovered desktop. GPU times
include other apps' GPU work; `swift test --filter LidEffectBenchmarkTests` gives each effect's
own cost at 2940×1912 (`lid-gpu …` lines; Warp 2.2, Pixel Dissolve 2.2 and Shatter 0.6 ms p95
with the pyramid rebuilt every frame, no effect above 3.3 ms). Reference (v0.2, Whole desktop):
velCV 0.098–0.115, GPU p95 about 2.2 ms (Duo, Ghost, Matrix Rain, load 7–12) and 1.8–1.9 ms
(Shatter), 4.2–7.9 ms (Warp, Pixel Dissolve) at load 60–175 from other apps.
With the real lid, run `scripts/lid-perf.sh` and move the lid through the effect when it says so.

AVFoundation logs playback changes too (`new playback state: Playing` / `Paused`):
`log stream --predicate 'process == "Tesseract"' --level debug | grep -i 'playback state'`.

### The music helper

```bash
scripts/build-helper.sh .build/mediaremote-adapter     # once, for debug builds
.build/debug/Tesseract --now-playing-check             # expect helper: found, self-test: pass, exit 0
/Applications/Tesseract.app/Contents/MacOS/Tesseract --now-playing-check   # the installed copy
```

`--now-playing-check` never starts AppState, so it is safe beside the running app. Then, with the
island (or Now Playing) switched off in Settings, check that no helper is left:

```bash
pgrep -f mediaremote-adapter.pl          # expect no output
```

With the island and Now Playing on, the same command shows one helper, a child of Tesseract; it
goes away within a second when either is switched off or Tesseract quits (`kill -9` included).

## Releases

1. Move the `[Unreleased]` notes in `CHANGELOG.md` into a new `## [X.Y.Z] - YYYY-MM-DD` section,
   and update the comparison links at the bottom.
2. Commit, then tag and push: `git tag vX.Y.Z && git push origin main vX.Y.Z`.
3. `release.yml` selects the newest Xcode on the runner and stops if Swift is older than 6.2
   (Liquid Glass needs it), runs `swift test`, then builds with `scripts/build.sh --version X.Y.Z`
   and checks with `lipo -archs` that the app has both `arm64` and `x86_64`. It signs with the
   repo secrets `SIGNING_CERT_P12` (base64 `.p12`) and `SIGNING_CERT_PASSWORD`, and runs
   `gh release create`
   with `Tesseract.zip`, `Tesseract-X.Y.Z.zip` and that CHANGELOG section as the notes. Without
   the secrets it still releases, signed ad-hoc, and logs a warning. Ad-hoc builds lose macOS
   permission grants on every update, so set the secrets.

## Set up on a new Mac

Follow these steps in order. Each one says how to check it worked.

1. **Xcode.** Install Xcode from the App Store (Xcode 26 or later for Liquid Glass; releases are
   built with the newest Xcode on GitHub's macOS runner, Swift 6.2+ required). Command Line
   Tools alone are not enough, because the tests need XCTest. Then select it. This needs an
   administrator password, so ask the user to run it:
   ```bash
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   sudo xcodebuild -license accept
   ```
   Check: `swift --version` prints Swift 6.0 or later.
2. **Clone.**
   ```bash
   git clone https://github.com/Soumen-Developer/Tesseract.git
   cd tesseract
   ```
3. **Git identity.** Commits use the owner's identity. Check that
   `git config user.name` and `git config user.email` print the owner's details. If they don't,
   ask the user to set them; never make them up.
4. **Build and test.**
   ```bash
   swift build && swift test
   ```
   Check: `Build complete!`, then `Executed N tests, with 0 failures`.
5. **Signing identity (optional, owner only).** For a signature that stays stable across
   rebuilds, the owner runs `scripts/create-signing-cert.sh` (it shows keychain prompts). Skip
   this for contributors; builds then sign ad-hoc.
   Check: `security find-identity -p codesigning | grep "Tesseract Self-Signed"`.
6. **Install and launch.**
   ```bash
   scripts/install.sh --from-source
   ```
   Check: it ends with `==> Tesseract is installed at /Applications/Tesseract.app` (or
   `~/Applications`), and `pgrep -fl Tesseract.app` shows the process.
7. **Verify.** Run the window check and the resource check from "How to verify" above. On the
   first launch the guide opens. The desktop windows appear only once a video has been picked,
   so finish the guide (or add a video in Settings) first.
