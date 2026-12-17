# Changelog

All notable changes to Tesseract are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this
project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.3.0] - 2026-12-17

The third release: **the notch island**, with Now Playing from any app, pop-ups and a timer.

### Added

- **The notch island.** A black island grows from the notch to show what's playing, short alerts
  and a timer. On a screen without a notch it's a floating pill just below the menu bar, shown
  only while it has something to show. It's on by default and stays out of sight until then.
  Hover over it (or click, if you prefer) to open it. It springs open and closed like the
  iPhone's Dynamic Island, its content fading in just behind it (with Reduce Motion, a short
  fade instead).
- **Now Playing from any app**: the song or video playing in Spotify, Music, a browser or a
  podcast app, with artwork, play/pause, next, previous and a seek bar. If the music helper can't
  run on your Mac, Tesseract falls back to Spotify and Music only, and the Island page says so.
  Buttons a player ignores twice in a row are hidden instead of failing.
- Over a full-screen app (filling the screen, or on a notched screen the screen below the
  notch) the compact island hides; pop-ups still show. Hidden in the notch, the island draws
  nothing, so it doesn't show in screenshots, recordings or screen sharing.
- **Pop-ups** for plugging in and unplugging, a full battery and low battery (20 % and 10 %),
  Bluetooth devices connecting and disconnecting (off by default), and Wi-Fi connecting or
  dropping. Devices and Wi-Fi reconnecting in the first 5 s after waking stay quiet, so waking
  doesn't set off a burst of pop-ups; a later reconnect still shows its pop-up.
- **A timer** with 1, 5, 10 and 25 minute presets, started from the open island or the new
  **Timer** menu, with a countdown ring beside the notch. A timer that ends while the Mac sleeps
  pops up when it wakes.
- **Settings › Island**: the main switch, which screen (Automatic, Main screen or All screens),
  open on hover and its delay, a switch for each activity (the battery one only on Macs with a
  battery), and which Now Playing source is in use. The first-run guide has an Island switch, the
  menu-bar menu an **Island** item (checked while on), and the Advanced page shows the music
  helper's memory while it runs.
- `--now-playing-check`: checks the bundled music helper (found, self-test, whether something is
  playing, the player and its controls; never a title) and quits with status 0 or 1. Never touches
  the library, settings or wallpaper.

### Changed

- **Tesseract now bundles a small music helper** (mediaremote-adapter, BSD-3, credited in
  `ATTRIBUTION.md`) to read Now Playing for every app. It runs only while the island and Now
  Playing are both on, and it quits with Tesseract (stopped on quit, and even after a crash).
- **Two new permission prompts, only when used:** Bluetooth, when you switch on Bluetooth alerts,
  and Automation ("Tesseract wants to control Spotify"), the first time you press a control while
  Now Playing uses the Spotify and Music fallback. Nothing new is asked at launch.
- `scripts/build.sh` builds version 0.3.0 by default, with the music helper and an entitlements
  file for Automation.

### Measured

On a MacBook Air M3 (macOS 27.2, external display attached):
- Island on with nothing playing: 0.1 % CPU at 24–27 MB, flat over 88 minutes; the music helper
  0.0 % at 6–17 MB.
- Checked by hand: controls in Spotify, a browser and Music; power, Bluetooth and Wi-Fi pop-ups;
  the timer; full-screen hiding; turning the island off and on.

## [0.2.0] - 2026-12-15

The second release: **lid effects**, now smooth, with 20 effects, and **picture wallpapers**.

### Added

- **Lid effects.** Close a MacBook's lid slowly and the desktop reacts, following the lid angle
  and reversing as the lid reopens. Off by default; the first-run guide offers them already
  switched on when the Mac has the sensor.
  - **Wallpaper only** (default, no permission): the effect is drawn over the built-in screen's
    wallpaper, from the playing video itself (through an `AVPlayerItemVideoOutput` attached only
    during a lid session), from the picture as shown, or from a still of the system wallpaper.
  - **Whole desktop**: everything on the built-in screen, drawn from a ScreenCaptureKit stream of
    the built-in display that runs only while the effect is showing. Needs Screen Recording,
    asked for only when Whole desktop is picked; without it Tesseract uses Wallpaper only and
    says so.
  - Only the built-in screen is animated; external screens never are.
- **20 effects**, each working in both modes, in three groups:
  - Classic: **Duo** (default), **Ghost**, **Roll**, **Shutter**, **Flex**, **Fade**, **Iris**,
    **Tilt**, **Curtain**, **Blinds**.
  - Sci-fi: **Warp**, **Hologram**, **Event Horizon**, **Tesseract Fold**, **Glass Plane**,
    **Matrix Rain**.
  - Playful: **Pixel Dissolve**, **Melt**, **Ripple**, **Shatter**.
- **Duo, Ghost, Roll, Shutter and Flex are ports of Mac Duo's effects (MIT).** Duo zooms out
  toward the hinge while the screen stays in place: the Dock stays put, upper content drifts up
  and out, blurring toward the top (a height-weighted blur from a mip pyramid) inside a dark
  feathered border, then it fades to black. Its blur follows Mac Duo's separate defocus curve,
  and a held lid clears with Mac Duo's 0.6 s eased return. Mac Duo's notice is kept in the ported
  files and in `ATTRIBUTION.md`.
- **The new effects grid** on the Lid Effects page: the selected effect with **Try it** at the
  top, then the 20 effects as cards in their three groups, each with a symbol and a one-line
  summary. One effect is shared by both modes.
- **Fixed starting angle** (off by default): the effect begins as soon as you start closing the
  lid, from wherever it was resting; turn it on to pick the angle instead (**Starts at**, 60–140°,
  default 100°). Also **Clear after holding still** (1–5 s, default 2 s, with a 2° hysteresis)
  and **Soft blur**.
- **Static pictures as wallpapers**: JPEG, PNG, HEIC, TIFF, WebP and more, imported from **Add
  Videos or Pictures** or by drag and drop (optimized to HEIC no bigger than your largest screen,
  EXIF orientation applied, unless optimizing is off). An All / Videos / Pictures filter appears
  when the library holds both, and the picture itself becomes the lock-screen match.
- **Picture Options** (right-click a picture): placement (fill, fit, stretch, centre or tile),
  black or blurred bars, dim, blur, a tint with its strength, and a gentle zoom and pan (subtle
  or medium) that follows the pause rules, with a live preview. Options are baked once, so a
  still picture costs about 0 % CPU.
- **Slideshow**: change the wallpaper every 1–60 minutes through all items or the ones you
  choose (**Choose Items…**), in order or shuffled (every item once per round, never twice in a
  row), with a crossfade or a cut.
- **Lid-angle sensor reader** (IOKit HID, usage page `0x20`, usage `0x8A`): read 4 times a second
  while the lid is still, 60 times a second while it moves (back to 4 after 1.5 s), and not at
  all when lid effects are off or there is no built-in screen (lid closed on an external
  display). A failing sensor is retried once every 5 seconds.
- **Lid Effects** in the menu-bar menu, checked while on (hidden without the sensor), and a lid
  effects switch in the first-run guide. Macs without the sensor (Intel, M1 MacBook Air, 13-inch
  M1/M2 MacBook Pro, iMac) see "Not available on this Mac"; Macs without a built-in screen
  (Mac mini, Mac Studio, Mac Pro) see that the sensor can't be checked.
- **Launch arguments:**
  - `--lid-diagnostics`: prints the angle, polling rate and progress for 10 s.
  - `--lid-demo [effect]` (any effect by its stored name) and `--lid-demo-mode desktop`: play a
    demo sweep and log what was drawn (unified log, subsystem
    `io.github.soumen-developer.tesseract`, category `lid`).
  - `--lid-demo-duration <s>`: the demo's length, 1–20 s (default 3).
  - `--lid-perf`: logs smoothness numbers for every lid session, one `perf …` line per second and
    a `perf session …` summary (frames, frame-interval p50/p95, stalls, velocity CV, GPU time,
    main-thread blocking; category `perf`). Off by default, and nothing of it runs when off.
  - `--render-lid-frames <effect> <dir> [image] [p,p,…]` (development): renders a test picture
    through an effect offscreen and writes PNGs.
- `scripts/lid-perf.sh`: relaunches the installed app with `--lid-perf`, records a real-lid
  movement (or `--demo EFFECT [--desktop]`), prints the perf lines and relaunches it normally.
- `--render-screenshots` also writes `lid.png`, `lid-effects.png`, `lid-finetune.png`,
  `picture-options.png` and `onboarding-features.png`, with a demo picture in the library.

### Changed

- **Smooth rendering.** Every effect is drawn by one shared Metal renderer (`LidRender`, one
  pipeline per effect), off the main thread, once per display refresh, on a display link
  (`CAMetalDisplayLink` on macOS 14+, `CVDisplayLink` on 13) that runs only during a lid
  session. The lid angle is de-quantized (the sensor's whole degrees become a continuous
  estimate) and evaluated at each frame's tick time (presentation time minus the display lead),
  with no 60 Hz timer. Blur comes from a mip pyramid, so it grows continuously, and the pyramid
  is built only when the blur is visible, only to the levels it reaches, and at most 30 times a
  second while the picture keeps changing. Measured: velocity CV about 0.10 (was 0.50), the main
  thread blocked about 0.3–0.5 % (was 74–92 %), every frame one refresh apart.
- At rest the effect is transparent and fades in over the first 5 % of progress, from the first
  frame actually drawn, so the real desktop shows until the effect starts and nothing pops.
- The effect starts from the angle the lid last rested at (the current angle until it first
  rests, so nothing runs at launch, after a wake or after the demo), and only once the lid is 2°
  below it, so a nudge never starts screen capture.
- Portrait or rotated videos and videos with non-square pixels are turned and scaled for the
  lid effect exactly as the wallpaper shows them.
- Wallpaper only draws the effect at the video's own resolution as shown (at most the panel's,
  at least half of it), so a 1440p video shades about 43 % fewer pixels than the full panel.
- The still the effect starts from (the picture shown, or the system wallpaper) is built off the
  main thread and kept between sessions, built ahead when lid effects are on in Wallpaper only.
- Shatter draws its shards as polygons, Pixel Dissolve reads a per-frame table of its falling
  blocks, and Warp reads 8 taps from the blur pyramid: each costs a fraction of its first
  version's GPU time, with the same look.
- A covered built-in wallpaper stops decoding during a lid session too, the slideshow doesn't
  rotate during one, and both modes share one compiled renderer.
- `-h`/`--help` lists the launch arguments; an unknown `--` argument exits with status 2; a
  second copy started while Tesseract runs quits at once.
- `library.json` is read item by item: an entry Tesseract can't read (a newer version's, or a
  damaged one) is left out of the list but written back as it was, with any keys it doesn't
  know on the others. An unreadable file is put aside as `library.json.bad-<UTC time>`, never
  over an earlier copy, and only the newest five are kept.
- Wording across the app says "wallpaper" where it covers videos and pictures.
- `scripts/build.sh` builds version 0.2.0 by default.

### Fixed

- The Settings window always reopens visible, even if it was closed during the "Try it" fade.
- On macOS 13 a stuck drawable can no longer hang the app when a lid session ends (the
  `CVDisplayLink` path keeps a 1 s drawable timeout).

### Measured

On a MacBook Air M3 (macOS 27.2, 60 Hz, external display attached):
- Paused 0.0 % CPU at 21 MB; paused with lid effects on and the lid still about 0.1 % at 22 MB;
  playing about 2.7 % with lid effects off and 2.9 % with them on.
- Each of Duo, Ghost, Warp, Matrix Rain, Shatter and Pixel Dissolve as a 10 s demo in Whole
  desktop mode (`--lid-perf`, two runs each): velocity CV 0.098–0.115; GPU p95 2.2–2.4 ms for
  Duo, Ghost and Matrix Rain (load average 7–12) and 1.8–1.9 ms for Shatter, 4.2–7.9 ms for Warp
  and Pixel Dissolve at load average 60–175 from other apps, where up to 1.6 % of frames were late.
  Drawn on their own at 2940×1912 with the blur rebuilt every frame, Warp and Pixel Dissolve take
  2.2 ms at the 95th percentile, Shatter 0.6 ms, and no effect more than 3.3 ms.
- Not yet verified: Wallpaper only on an uncovered desktop, and a real lid through every
  effect.

## [0.1.0] - 2026-12-07

The first release: **live wallpapers**.

### Added

- **Live video wallpapers.** Any video macOS can play (MOV, MP4, M4V; HEVC, H.264, ProRes) loops
  on the desktop, behind your desktop icons, on every screen.
- **Video library** in `~/Library/Application Support/Tesseract/Library/`, with thumbnails.
  Add videos by drag-and-drop or the file picker; rename or remove them from the library.
- **Optimize on import** (on by default): a one-time hardware HEVC re-encode, no bigger than
  your largest screen, at most 30 fps, without audio. The original file is never changed. It can
  be switched off to keep an exact copy instead.
- **Screens:** the same video on every screen, or a different video per screen.
- **Playback options:** Fill or Fit, speed from 0.5× to 2×, and an optional timer that changes
  the wallpaper every few minutes.
- **Automatic pausing**, each rule switchable under Advanced: when the desktop is covered
  (including full-screen apps), when the Mac sleeps or locks, in Low Power Mode (all on by
  default), and on battery (off by default).
- **Match lock screen:** a still frame of the video becomes the macOS wallpaper, so the lock
  screen and Mission Control match. The original wallpapers are saved first and restored when
  the live wallpaper or this option is switched off, and on uninstall.
- **Menu-bar app** with no Dock icon: Pause/Play, Next Wallpaper, Settings… and Quit. Opening the
  app again (for example by double-clicking it) shows Settings, since the menu-bar icon can hide
  behind the notch.
- **Settings window** with General, Wallpaper, Advanced and About pages, using Liquid Glass on
  macOS 26 and later and a frosted blur on earlier versions. The Advanced page includes a live CPU
  and memory readout.
- **First-run guide** in four steps: welcome, pick a video, choose features, done (with Open at
  login).
- **Open at login** through `SMAppService`.
- **One-command installer** (`scripts/install.sh`): downloads the latest release, installs it
  into `/Applications` (or `~/Applications`), clears the quarantine flag and launches the app.
  Also supports `--from-source`, `--no-launch` and `--uninstall`. Uninstalling restores the
  original wallpapers. It also replaces the earlier LiveWallpaper prototype and imports its
  video.
- **Universal build** for Apple silicon and Intel (`scripts/build.sh`), signed with the stable
  *Tesseract Self-Signed* identity (`scripts/create-signing-cert.sh`), or ad-hoc when that
  identity isn't available.
- **Launch arguments** for scripting: `--background`, `--start-paused`,
  `--restore-wallpaper-and-quit` and `--render-screenshots <dir>`.
- **Docs and automation:** README, `AGENTS.md` for coding agents, `ATTRIBUTION.md`, and GitHub
  Actions workflows that build and test every push and publish tagged releases.

### Measured

On a MacBook Air M3 (macOS 27.2, two screens): about 1.7 % CPU while playing (peak 3.1 %) at
40–53 MB, and 0.0 % CPU at 20 MB when paused. Tested only on macOS 27.2; macOS 13 is the minimum
the app is built for.

[Unreleased]: https://github.com/Soumen-Developer/Tesseract/compare/v0.3.0...HEAD
[0.3.0]: https://github.com/Soumen-Developer/Tesseract/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/Soumen-Developer/Tesseract/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/Soumen-Developer/Tesseract/releases/tag/v0.1.0
