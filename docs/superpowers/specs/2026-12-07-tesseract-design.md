# Tesseract — design

Date: 2026-12-07 · Status: approved by owner

## Intent

Tesseract is a free, open-source macOS app that brings three things together in a single lightweight process:

1. **Live wallpapers:** any video the user adds plays as a looping desktop wallpaper.
2. **Lid effects:** the desktop reacts as the MacBook lid closes, the way Mac Duo does.
3. **A notch island:** a lean Dynamic Island in the MacBook notch, or a floating island on Macs without one.

It grows out of a one-file "LiveWallpaper" player built earlier today. That player is running on the owner's MacBook Air M3 (macOS 27.2) and will be replaced by Tesseract.

**Why:** the owner wants one polished, sci-fi-flavoured app instead of three separate tools (a wallpaper app, Mac Duo, Atoll). It has to be simple enough for beginners, give advanced users detailed control, and be published on GitHub for others to install.

## Goals

- **Any video:** add any video (drag-and-drop or file picker) and choose it as the wallpaper, per screen or the same on all screens.
- **Two lid modes, switchable:**
  - **Wallpaper-only:** no extra permissions; only the wallpaper reacts.
  - **Full-desktop:** like Mac Duo; needs Screen Recording.
- **Lean island features:**
  - Now Playing with controls
  - Volume and brightness HUDs
  - Battery and charging alerts
  - Bluetooth, Wi-Fi and Focus alerts
  - Timer
  - Calendar peek
  - A file shelf with AirDrop
  - A floating island on screens without a notch
- **Easy for beginners:** a first-run guide, sensible defaults, plain-language settings, and permissions asked only when a feature that needs them is switched on.
- **Detailed control:** every feature has an on/off switch, and the main behaviours can be tuned.
- **Glass look:** Apple-style glassmorphism. Liquid Glass on macOS 26 and newer, and the system blur materials on older versions.
- **Light on resources (hard rule):**
  - 0% CPU when nothing is happening.
  - Nothing renders, decodes or polls quickly while it can't be seen.
- **Easy install:** one command for people, and a documented, scriptable install for coding agents.
- **Public GitHub repo** `Soumen-Developer/Tesseract`, with an attractive README, an icon and a logo.

## Non-goals (v1)

- Atoll's extras: weather, terminal, lyrics, AI-model usage, an extension SDK, lock-screen widgets.
- Notarized or App Store distribution (the owner has no paid Apple Developer account). Builds are signed with a stable self-signed certificate (see Packaging).
- Translations (English only in v1, with strings kept ready for localization).
- Animating external displays in full-desktop lid mode (same limit as Mac Duo).

## Anti-goals (failure even if it works)

- Noticeable battery drain, fan spin or RAM growth during normal use.
- Asking for every permission at first launch.
- A settings window that confuses a non-technical user.
- Breaking the native macOS volume and brightness keys when the HUD feature is off, or when Tesseract quits or crashes.

## Constraints

- **Minimum version: macOS 13 Ventura.** That gives SMAppService login items, MenuBarExtra and a modern SwiftUI. Full-desktop lid mode relies on ScreenCaptureKit, which arrived in macOS 12.3 and is mature by 13.
- **Universal binary:** arm64 and x86_64.
- **Built only on the owner's Mac (macOS 27.2):** older macOS versions can't be tested here. The README says what was tested.
- **Lid sensor:** only MacBooks with the continuous lid-angle sensor (HID usage page 0x20, usage 0x8A). That's M2 Air and newer, and 14/16-inch Pro M1 Pro and newer. On other Macs the lid settings are hidden, with a short explanation.
- **Now Playing:** on macOS 15.4 and newer, MediaRemote is restricted. We use `ungive/mediaremote-adapter` (BSD-3-Clause), which runs through `/usr/bin/perl`, and bundle its script and framework.
- **Licence: GPL-3.0.** This lets us reuse pieces from Atoll and DynamicNotch (both GPL-3.0) with credit. Mac Duo (MIT), mediaremote-adapter (BSD-3) and Sam Henri Gold's lid research (Apache-2.0) are all compatible and are credited in `ATTRIBUTION.md`.
- **No commit attribution lines:** commits carry no Claude attribution. This is the owner's standing rule.

## Approaches considered

| | Approach | Trade-off | Decision |
|---|---|---|---|
| A | Our own lean island inside Tesseract, using Atoll and DynamicNotch as references and borrowing pieces | One fast app on macOS 13+ that we fully control, but v1 has fewer extras than Atoll | **Chosen by the owner** |
| B | Fork Atoll and add the wallpaper and lid features | Every island feature at once, but macOS 14.6+ only, a huge inherited codebase, heavier, rebranding required | Rejected |
| C | Wallpaper and lid only, with Atoll installed alongside | Least work, but two apps instead of one | Rejected |

Lid modes: the owner asked for **both** wallpaper-only and full-desktop, chosen in settings.

## Design

### Shape

- **Process:** a single Swift Package executable, `Tesseract`. It's an accessory app with a menu-bar icon and no Dock icon. The Settings window still opens normally and comes to the front.
- **Bundling:** `scripts/build.sh` packages it into `Tesseract.app`.
- **Modules (SwiftPM targets):**
  - `TesseractCore`: settings store, video library, power policy, and logic that can be unit-tested.
  - `Wallpaper`: desktop-level windows with AVPlayer.
  - `Lid`: the HID sensor reader, the wallpaper-only effect, and the full-desktop effect (ScreenCaptureKit plus Metal).
  - `Island`: the notch window, its states and activities, and the system monitors.
  - `TesseractApp`: the SwiftUI settings window, onboarding, the menu bar, and app lifecycle.
- **State:** one `@MainActor` `AppState` holding settings saved with `UserDefaults` (`Codable`). Every module reads it, and the UI writes to it.

### Live wallpapers

- **Library location:** `~/Library/Application Support/Tesseract/Library/`, holding videos, a JPG thumbnail for each, and `library.json`.
- **Adding videos:** by drag-and-drop or the file picker. Any format AVFoundation can play: mov, mp4, m4v, plus HEVC, H.264 and ProRes.
- **Optimizing on import:** on by default. Videos are re-encoded to HEVC at a resolution no bigger than the largest connected screen and capped at 30 fps, with the audio removed. This uses the hardware encoder and shows a progress bar. The user can keep the original instead, as an advanced option. This is the main lever for low resource use.
- **Choosing a wallpaper:** one video for all screens, or one per screen. Options: Fill or Fit, playback speed (0.5–2×), and an optional rotate-through-library timer.
- **Playback:** one AVPlayer per distinct video, shared by every screen that shows it. Windows sit at desktop-window level, so desktop icons stay usable. This carries over from the existing player.
- **Pause rules:** each can be switched off under Advanced.
  - Paused when every wallpaper window is fully covered (on by default).
  - Paused while the screen sleeps or the Mac is locked.
  - Paused in Low Power Mode.
  - Paused on battery (off by default).
  - Paused when an app is in full screen.
- **Static wallpaper:** a still frame of the current video is set as the macOS wallpaper, so the lock screen and Mission Control match. This "Match lock screen" option is on by default.
  - *(Builder's call)* Before changing anything, Tesseract saves each screen's original wallpaper URL.
  - It restores them when the option or the live wallpaper is turned off, and on `--uninstall`.
  - A dynamic or Aerial wallpaper is restored as its file, and the UI says so.

### Lid effects

- **Sensor:** a HID feature-report reader written for Tesseract, based on the documented report layout and credited.
  - Polls at **4 Hz while the angle is stable**.
  - Switches to **60 Hz once the angle changes by more than 1°**, and drops back after 1.5 s of stillness.
  - Doesn't poll at all when lid effects are off.
- **Wallpaper-only mode** (default):
  - **How it works:** the wallpaper layer is transformed with Core Animation as the angle drops below a threshold (default 100°): 3D tilt around the hinge, scale, fade, and optional blur.
  - **Cost and permissions:** this is cheap, needs no permission, and affects only the wallpaper.
  - **Presets:** Duo, Fade, Tilt and Iris.
- **Full-desktop mode:**
  - **Capture:** a ScreenCaptureKit stream of the built-in display, excluding Tesseract itself, started only while the lid is moving below the threshold and stopped once the lid is still.
  - **Rendering:** a full-screen overlay window drawn by a Metal shader. The effect is written fresh, with Mac Duo's approach as the reference and credited.
  - **Permission:** Screen Recording, asked for only when this mode is switched on.
  - **Effects at launch:** Duo, Fade and Iris. Others can come later.
- **Clearing:** when the lid holds still for 2 s (adjustable 1–5 s), the screen clears, as in Mac Duo.
- **Behaviour** *(builder's call, after review)*:
  - Both modes follow the lid angle continuously, below the threshold. Closing further deepens the effect, and reopening plays it back in reverse.
  - Once the lid has held still for the clearing time, the effect animates back to a clear screen and stays clear until the lid moves again.
  - Full-desktop mode keeps the last captured frame while it animates the clearing, then removes the overlay.
- **Live wallpaper off or paused** *(builder's call)*:
  - Lid effects still work. Wallpaper-only mode shows a snapshot of the current system wallpaper (`NSWorkspace.desktopImageURL`) in the wallpaper window, only while the lid is moving.
  - Lid movement always overrides the wallpaper pause rules.

### Island

- **Window:** a borderless, non-activating `NSPanel` at status-bar level, sized to the notch from `NSScreen.auxiliaryTopLeftArea` and `auxiliaryTopRightArea`. Screens without a notch get a floating pill instead.
- **Rendering:** SwiftUI with spring animations. It redraws only on state changes; there are no timers while idle.
- **Displays** *(builder's call)*:
  - One island by default, on the screen with a notch, or the main screen when there's no notch.
  - A setting offers Built-in / Main / All screens. All screens means one island per screen, sharing one activity state.
  - In clamshell mode with an external monitor, the island moves to that monitor as a floating pill.
- **States:**
  - **Hidden:** matches the notch exactly, so it's invisible.
  - **Compact:** small live activities on either side of the notch.
  - **Expanded:** opens on hover or click, with full controls.
  - **HUD:** a temporary pop-up that closes itself.
- **Activities** (each can be switched off):
  - **Now Playing:** artwork, title, play/pause/next/previous, a seek bar, and a mini visualizer that only animates while expanded. Reads through mediaremote-adapter as a child process that streams updates (no polling).
  - **Volume and brightness HUD:** off by default because it needs Accessibility permission. Uses an event tap on the media keys and sets volume through CoreAudio and brightness through DisplayServices. It hides the native macOS pop-up only while the feature is on, and restores it on quit.
  - **Battery:** charging, fully charged and low-battery alerts from IOKit power-source notifications.
  - **Connections:** Bluetooth connect and disconnect (IOBluetooth notifications), Wi-Fi changes (CoreWLAN), Focus changes (where readable without extra permission).
  - **Timer:** presets plus a custom time, with a countdown ring in compact mode.
  - **Calendar:** today's next events (EventKit, asked for when switched on).
  - **Shelf:** drop files on the island to hold them, drag them out again, or AirDrop them through `NSSharingService`.

### UI

- **Settings window:** a sidebar with General, Wallpaper, Lid Effects, Island, Advanced and About.
  - **Each page:** a short sentence explaining what it does, the main switch at the top, and detailed options in groups below.
  - **Advanced page:** the pause rules and the resource dashboard.
- **Glass styling:** `.glassEffect()` (Liquid Glass) on macOS 26+, and `NSVisualEffectView` materials (`.hudWindow`, `.sidebar`) on 13–25, behind one `GlassBackground` helper.
- **First-run guide:** four steps.
  1. Welcome.
  2. Pick a video.
  3. Choose features, as three big toggles: Live wallpaper, Lid effects, Island.
  4. Done, with an Open at login switch (on).
- **Permissions:** asked for at the moment a feature needs them, never in bulk.
- **Menu-bar menu:** Pause/Play wallpaper, Next wallpaper, Lid effects on/off, Island on/off, Settings…, Quit.
- **Resource dashboard** (Advanced): Tesseract's live CPU % and memory, read from `task_info`. It refreshes once a second only while the page is open.

### Resource budget (acceptance targets on the M3 Air)

- **Idle** (wallpaper paused or covered, island hidden): about 0% CPU and under 60 MB RAM.
- **Wallpaper playing:** 3% CPU or less in Tesseract, with hardware decoding.
- **Island expanded with media playing:** 5% CPU or less.
- **Lid not moving:** no ScreenCaptureKit stream and no Metal drawing.

### Packaging and install

- **Signing:** decided by the owner.
  - A free self-signed code-signing certificate, "Tesseract Self-Signed", is created on the owner's Mac and stored in the login keychain.
  - It's exported as a password-protected .p12 into the GitHub repo secrets: `SIGNING_CERT_P12` (base64) and `SIGNING_CERT_PASSWORD`.
  - Local builds and CI releases sign with this same identity, so macOS keeps Screen Recording, Accessibility and Calendar permissions across updates.
  - Builds fall back to an ad-hoc signature when the certificate isn't available, as for contributors.
  - This isn't notarization: the first launch of a downloaded app is still blocked until the user approves it, which the one-command installer handles.
- **One-command install for people:**
  - The README gives a `curl -fsSL …/install.sh | bash` command, which downloads the latest release zip, so there's no Xcode download.
  - It unpacks into `/Applications`, or `~/Applications` if that isn't writable.
  - It clears the quarantine flag (`xattr -dr com.apple.quarantine`) and launches the app.
- **Building from source** (developers and agents, needs Xcode 26+ for Liquid Glass): `scripts/install.sh --from-source`.
  - Liquid Glass code is guarded with `#if compiler(>=6.2)`, so older toolchains still build, falling back to blur materials.
- **Build:** `scripts/build.sh` builds a universal release, assembles `Tesseract.app` (Info.plist, icon, the mediaremote-adapter resources) and signs it with the stable certificate, or ad-hoc if the certificate isn't available.
- **Install:** `scripts/install.sh` installs the latest release by default (or builds with `--from-source`) to `/Applications`, falling back to `~/Applications` if that isn't writable.
  - Removes the old LiveWallpaper app and its login item, and migrates its video into the library.
  - Launches Tesseract.
  - Flags: `--no-launch` and `--uninstall`.
- **Login:** Open at login uses `SMAppService.mainApp`.
- **Releases:** a GitHub Actions workflow on a macOS runner builds and tests every push. Tags attach a zipped `Tesseract.app` to a release.
- **Agent notes:** `AGENTS.md` (with `CLAUDE.md` pointing to it) lists the exact build, test, install and uninstall commands, the layout, and the conventions (low-resource rules, no attribution lines).

### Brand

- **Name:** Tesseract.
- **Logo:** a tesseract wireframe (a cube inside a cube with connecting edges) in neon cyan and violet on a deep-space gradient, drawn as vector art.
- **Icon:** the logo on a rounded macOS app-icon tile with a glass sheen. Rendered to `.icns` with `iconutil`.
- **Menu-bar icon:** a monochrome template version of the logo.
- **README:** a hero logo, a one-line pitch, badges, a feature grid, screenshots, a one-command install, permissions explained in plain words, a section for agents, the resource budget, and credits.

## Left to the builder

- Exact module boundaries, file layout and naming.
- Animation curves and spring values.
- Exact presets for the wallpaper-only lid effects.
- How to detect "an app is in full screen".
- Which pieces to borrow from Atoll and DynamicNotch versus write fresh. Anything borrowed keeps its GPL header and is listed in `ATTRIBUTION.md`.
- The test strategy for pure logic (power policy, angle smoothing, library, settings migration).
- The order of delivery. The suggested order is:
  1. Core with the wallpaper library and the settings UI.
  2. Lid effects.
  3. Island.

  Push to GitHub once stage 1 works.

## Addendum: stage 2.1 (2026-12-08, owner feedback after the first hardware test)

- **Owner reported:** the Whole-desktop mode stutters.
- **Measured root causes** (`stutter-investigation.md`):
  - Whole-degree sensor steps are smoothed too briefly, so the fold moves in pulses (velocity variation 0.50 vs 0.04).
  - Draws aren't tied to the display refresh and block the main thread (74–92 % blocked, 64 ms latency).
- **Fix:**
  - One display link drives rendering while a lid session runs: `CAMetalDisplayLink` on macOS 14+, `CVDisplayLink` on 13. It runs off the main thread.
  - Progress is evaluated at each frame's presentation time from a continuous angle estimate (the whole-degree readings are de-quantized using their timing).
  - The separate 60 Hz timer is removed. Blur strength becomes continuous.
  - Targets: velocity variation < 0.15, main thread blocked < 5 %, and ≤ 4 ms GPU per effect at 60 Hz on the M3 Air.
- **Owner decision, Duo (second correction, 2026-12-08): match Mac Duo's Duo.**
  - The owner reviewed Mac Duo's Duo and asked for that behaviour.
  - Port its Duo mapping (MIT, credited in `ATTRIBUTION.md` and in a header comment).
  - **Hinge-anchored, height-dependent expansion:**
    - `expansion = 1 + p·(0.12 + mix(0.30, 0.66, perspective)·height)`, where `height = 1 − uv.y` (top-left UV) and `perspective` defaults to 0.5.
    - Sample at `(0.5 + (x − 0.5)/expansion, 1 − height/expansion)`.
    - The bottom (hinge) barely changes and the top stretches most, cancelling the physical lid's perspective, so the UI appears to stay in place.
  - **Blur:** grows with height (`spread = 0.12 + 0.88·height^1.15`) and is sampled from a mip pyramid by LOD.
  - **Edges:** feathered dark edges (top widest, bottom thinnest).
  - **Shading:** `1 − 0.12·p²·height`.
  - **Disappear:** `1 − smoothstep(0.86, 1, p)`.
  - It depends only on `p`, so opening reverses it exactly.
  - This supersedes the earlier same-day "zoom out toward the hinge" definition.
- **Owner-driven change, start point:**
  - Progress is measured from the **lid's resting angle** (the last still angle, capped at 140°), with span `max(20°, rest − 5°)` and smoothstep easing, as Mac Duo does.
  - The effect therefore starts as soon as the lid begins closing.
  - A "Fixed starting angle" option keeps the old threshold slider for those who want it; it is off by default.
- **Owner decision, effects:** these 12 are added to Duo, Fade, Tilt and Iris, for 16 in total:
  - Warp, Hologram, Blinds, Event Horizon
  - Tesseract Fold, Glass Plane, Matrix Rain, Pixel Dissolve
  - Melt, Ripple, Shatter, Curtain
- **Shared effects (builder's call, so every effect works in both modes):**
  - Both modes draw through one Metal effect library.
  - Whole desktop keeps its ScreenCaptureKit source.
  - Wallpaper only gets its frames from the playing video (`AVPlayerItemVideoOutput`), attached only during a lid session, so it still needs no permission. With no video, it uses a still of the system wallpaper.
  - Settings hold a single effect choice, shared by both modes. The older per-mode picks are migrated.
- **Resource promises are unchanged:** nothing polls, ticks or draws when lid effects are off or the lid is at rest.

## Addendum: static pictures (2026-12-10, owner request)

- **Pictures in the library.** The library also takes static pictures (JPEG, PNG, HEIC, TIFF, WebP and more). They work like videos: per-screen assignment, slideshow, lock-screen match and lid effects.
- **Options for each picture:**
  - Placement: fill, fit, stretch, centre or tile. Fit and centre bars show black or a blurred fill.
  - Dim.
  - Blur.
  - Tint colour and strength.
  - Gentle motion (a slow zoom and pan): off, subtle or medium.
- **Slideshow.** Choose which items, set the interval, shuffle, and a crossfade transition.
- **Resources.** A static picture costs about 0 % CPU. Dim, blur and tint are baked in once, not applied as live filters. Gentle motion is a GPU-side Core Animation, paused by the normal pause rules.
