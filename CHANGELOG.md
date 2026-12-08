# Changelog

All notable changes to Tesseract are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this
project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- **Lid Effects settings page**: the main switch, Wallpaper only or Whole desktop (Screen
  Recording is asked for only when Whole desktop is picked), the preset, a "Try it" preview, when
  the effect starts, how long until it clears, and soft blur. Macs without the lid-angle sensor
  see a short explanation instead.
- **Lid Effects On/Off** in the menu-bar menu (hidden without the sensor), and a lid effects
  switch in the first-run guide (on by default on Macs with the sensor).
- `--render-screenshots` also writes `lid.png`, `lid-finetune.png` and `onboarding-features.png`.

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

[Unreleased]: https://github.com/Soumen-Developer/Tesseract/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/Soumen-Developer/Tesseract/releases/tag/v0.1.0
