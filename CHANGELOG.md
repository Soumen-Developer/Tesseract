# Changelog

All notable changes to Tesseract are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this
project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `--render-lid-frames <effect> <dir> [image] [p,p,…]` (development): renders a test picture, or an
  image file, through a lid effect offscreen at a few progress values (or the given ones) and
  writes PNGs, then quits.
- Ghost, Roll, Shutter and Flex lid effects, ported from Mac Duo (MIT): the desktop as a plane
  tilting away behind the lid (it narrows at the top and defocuses); a sheet curling into a
  cylinder that travels down to the hinge; four panels sliding and stacking into the hinge; a
  bowing sheet that squashes down onto the hinge.
- Matrix Rain, Pixel Dissolve, Melt, Ripple, Shatter and Curtain lid effects: green code rains
  down over the desktop; the desktop breaks into growing pixels that fall away; it drips down the
  screen in columns like wax; waves ripple out from the hinge; it cracks into glass shards that
  fall and turn; it gathers into two pleated curtains drawn to the middle.

### Changed

- Lid effects draw through a new shared Metal renderer (`LidRender`): one pipeline per effect,
  a display-linked surface for the coming smooth rendering, and Duo ported from Mac Duo's Duo
  (MIT): the picture grows from the hinge, so the Dock stays put while upper content drifts up
  and out, blurring toward the top inside a dark feathered border, then fades to black.
- Whole desktop is smooth: the overlay draws off the main thread, once per display refresh, with
  the progress evaluated at the frame's tick time (presentation time minus the display lead), no
  60 Hz timer, from a de-quantized lid angle. Duo's blur follows Mac Duo's separate defocus curve
  (faint for the first degrees, strong past 15°), and a held lid clears with Mac Duo's 0.6 s
  eased return.
- At rest the overlay is transparent: every effect fades in over the first 5 % of progress as
  the overlay's own alpha, so the real (Retina, wide-gamut) desktop shows instead of the
  half-resolution capture, with no softening or pop as an effect starts and ends.
- The effect starts from the lid's current angle until the lid first rests (at launch, after a
  wake or the demo), and only once the lid is 2° below where it rested: nothing runs at launch,
  and a small nudge never starts screen capture.
- Duo's blur pyramid costs less: none while the blur is invisible, only the levels the blur
  reaches, and rebuilt at most 30 times a second while the desktop keeps changing.
- `--lid-demo-mode desktop` accepts any effect name (`tilt` included); its log lines add
  `clock=… drawn=… presented=…`.
- Wallpaper only draws through the same Metal renderer, from the playing video itself (read
  through an `AVPlayerItemVideoOutput` attached only during a lid session), or from a still of the
  system wallpaper when the built-in screen shows no video. Every effect looks the same in both
  modes, at the panel's full resolution, cropped or letterboxed like the wallpaper. The Core
  Animation transform path (rotation, blur filter, iris mask, snapshot window) is gone.
- The effect fades in from the first frame actually drawn, so a picture that arrives late (the
  video output's first frame, the capture's first frame) never pops in at full opacity.
- Portrait or rotated videos (imported without optimizing) and videos with non-square pixels are
  turned and scaled for the lid effect exactly as the wallpaper shows them.
- During a lid session, the next loop of the video already has its output attached, so the loop
  boundary doesn't stall.
- With "Fixed starting angle", a lid already below the threshold at launch or after a wake needs
  to move 2° before the effect starts, as in resting mode.
- `--lid-demo` accepts any effect name; its log lines now read the lid surface:
  `lid-demo effect=… p=… source=… surface=… drawn=… presentedFrames=… player=… playing=…`, plus
  `lid-demo end …` and `lid-demo after-end …` 2 s later.

## [0.2.0] - 2026-12-08

The second release: **lid effects**.

### Added

- **Lid effects.** Close a MacBook's lid slowly and the desktop reacts, following the lid angle
  continuously below the threshold and reversing as the lid reopens. Off by default; the
  first-run guide offers them already switched on when the Mac has the sensor.
  - **Wallpaper only** (default, no permission): Duo, Fade, Tilt and Iris on the built-in
    screen's wallpaper. Lid movement overrides the wallpaper pause rules, and if no live
    wallpaper is showing, a snapshot of the system wallpaper is used while the lid moves.
  - **Whole desktop**: Duo, Fade and Iris over everything on the built-in screen, drawn with a
    Metal shader from a ScreenCaptureKit stream of the built-in display (only the effect's own
    overlay window is excluded, so the live wallpaper is captured too). The stream runs only
    while the effect is showing below the threshold, and macOS shows its screen-recording
    indicator meanwhile. Needs Screen Recording, which is asked for only when Whole desktop is
    picked; without it Tesseract uses the wallpaper-only effect and says so.
  - **Fine-tune:** where the effect starts (60–140°, default 100°), how long the lid must hold
    still before the screen clears (1–5 s, default 2 s, with a 2° hysteresis so slow motion
    doesn't count as still), and soft blur.
  - Only the built-in screen is animated; external screens never are.
- **Lid-angle sensor reader** (IOKit HID, usage page `0x20`, usage `0x8A`): read 4 times a second
  while the lid is still, 60 times a second while it moves (back to 4 after 1.5 s), and not at
  all when lid effects are off or there is no built-in screen (lid closed on an external
  display); it starts again when the built-in screen comes back, and is reopened after sleep.
  A failing sensor is retried once every 5 seconds.
- **Lid Effects settings page**: the main switch, Wallpaper only or Whole desktop, the preset, a
  "Try it" preview (Settings steps aside while it plays), the fine-tune controls, and a banner
  that explains a missing Screen Recording grant. Macs without the lid-angle sensor (Intel, M1
  MacBook Air, 13-inch M1/M2 MacBook Pro) see a short explanation instead.
- **Lid Effects** in the menu-bar menu, checked while on (hidden without the sensor), and a lid effects
  switch in the first-run guide (on by default on Macs with the sensor).
- **Launch arguments** `--lid-diagnostics` (prints the angle, polling rate and progress for 10 s),
  `--lid-demo [duo|fade|tilt|iris]` and `--lid-demo-mode desktop` (play a 3 s demo sweep and log
  what was drawn to the unified log, subsystem `io.github.soumen-developer.tesseract`, category
  `lid`).
- `--render-screenshots` also writes `lid.png`, `lid-finetune.png` and `onboarding-features.png`.

### Changed

- `scripts/build.sh` builds version 0.2.0 by default.

### Fixed

- The Settings window always reopens visible, even if it was closed during the "Try it" fade.

### Measured

On a MacBook Air M3 (macOS 27.2, external display attached): paused 0.0 % CPU at 21 MB; paused
with lid effects on and the lid still about 0.3 % at 21 MB; playing about 2.7 % with lid effects
off and 2.9 % with them on, at 22 MB. The sensor reads real angles on this Mac (about 132° open).
Not yet verified: closing a real lid with the effect on, and the whole-desktop mode with Screen
Recording granted.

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

[Unreleased]: https://github.com/Soumen-Developer/Tesseract/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/Soumen-Developer/Tesseract/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/Soumen-Developer/Tesseract/releases/tag/v0.1.0
