<p align="center">
  <img src="docs/assets/logo.png" width="128" height="128" alt="The Tesseract logo: a glowing cube inside a cube">
</p>

<h1 align="center">Tesseract</h1>

<p align="center">
  <b>A hyper-dimensional desktop for your Mac.</b><br>
  <sub>Live video wallpapers today. Lid effects and a notch island on the way. One tiny menu-bar app.</sub>
</p>

<p align="center">
  <img alt="macOS 13+" src="https://img.shields.io/badge/macOS-13%2B-22d3ee?style=for-the-badge&logo=apple&logoColor=white&labelColor=0b0b1a">
  <img alt="Apple silicon and Intel" src="https://img.shields.io/badge/Apple%20silicon%20%7C%20Intel-universal-8b5cf6?style=for-the-badge&labelColor=0b0b1a">
  <a href="LICENSE"><img alt="Licence: GPL-3.0-only" src="https://img.shields.io/badge/license-GPL--3.0--only-6366f1?style=for-the-badge&labelColor=0b0b1a"></a>
  <a href="https://github.com/Soumen-Developer/Tesseract/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/Soumen-Developer/Tesseract?style=for-the-badge&labelColor=0b0b1a&color=22d3ee"></a>
  <a href="https://github.com/Soumen-Developer/Tesseract/actions/workflows/ci.yml"><img alt="CI status" src="https://img.shields.io/github/actions/workflow/status/Soumen-Developer/Tesseract/ci.yml?branch=main&style=for-the-badge&label=CI&labelColor=0b0b1a"></a>
</p>

<p align="center">
  <a href="#-install-in-one-command">Install</a> ·
  <a href="#-settings-tour">Tour</a> ·
  <a href="#-permissions-in-plain-words">Permissions</a> ·
  <a href="#-resource-use-measured-not-promised">Resource use</a> ·
  <a href="#-build-from-source">Build</a> ·
  <a href="#-roadmap">Roadmap</a> ·
  <a href="AGENTS.md">For AI agents</a>
</p>

<p align="center">
  <img src="docs/assets/screenshots/wallpaper.jpg" width="820" alt="Tesseract's Wallpaper settings page: a library of four video wallpapers with the current one highlighted">
</p>

---

A tesseract is a cube that unfolds into the fourth dimension. **Tesseract** does something
similar for your desktop: it adds a dimension your Mac didn't have. Drop in any video and it
becomes a living, looping wallpaper on every screen, then quietly powers down the moment nobody
can see it.

It lives in the menu bar, has no Dock icon, asks for **no permissions**, and is free and open
source under the GPL.

## ◈ What it does

<table>
  <tr>
    <td width="33%" valign="top">
      <h3>▶ Live wallpapers</h3>
      <sub><b>AVAILABLE NOW · v0.1</b></sub>
      <p>Any video becomes your desktop: the same one on every screen or a different one per screen.
      It pauses by itself when windows cover it, so the battery barely notices.</p>
    </td>
    <td width="33%" valign="top">
      <h3>◢ Lid effects</h3>
      <sub><b>COMING SOON · v0.2</b></sub>
      <p>Your desktop reacts as you close the MacBook lid, with Duo, Fade, Tilt and Iris presets.
      Choose wallpaper-only (no permissions) or the full desktop.</p>
    </td>
    <td width="33%" valign="top">
      <h3>⬭ Notch island</h3>
      <sub><b>COMING SOON · v0.3</b></sub>
      <p>A lean Dynamic Island in the notch: Now Playing, volume and brightness, battery alerts,
      a timer, a calendar peek and a file shelf. Macs without a notch get a floating pill.</p>
    </td>
  </tr>
</table>

### Live wallpapers, in detail

- **Any video you like.** MOV, MP4, M4V and anything else macOS can play (HEVC, H.264, ProRes).
  Drag it into the window or use **Add Videos**.
- **Every screen covered.** Show one video everywhere, or choose a video for each screen.
- **Your way.** Fill or Fit, playback speed from 0.5× to 2×, and an optional timer that changes
  the wallpaper every few minutes.
- **Battery-friendly copies.** By default each new video is re-encoded once, using your Mac's
  hardware encoder, to HEVC no bigger than your largest screen, at most 30 fps, with no audio.
  Your original file is never touched, and you can switch this off.
- **Smart pausing.** Playback stops when the desktop is covered (including full-screen apps),
  when the Mac sleeps or locks, and in Low Power Mode. Pausing on battery is there too, off by
  default. Every rule is a switch under **Advanced**.
- **Matching lock screen.** A still frame of the video becomes your macOS wallpaper, so the lock
  screen and Mission Control match. Your original wallpaper is saved first and put back when you
  switch the live wallpaper off or uninstall.
- **Glass settings window**, a four-step first-run guide, and **Open at login**.

## ◈ Install in one command

Open **Terminal** (press <kbd>⌘</kbd> <kbd>Space</kbd>, type `Terminal`, press <kbd>Return</kbd>),
paste this line and press <kbd>Return</kbd>:

```bash
curl -fsSL https://raw.githubusercontent.com/Soumen-Developer/Tesseract/main/scripts/install.sh | bash
```

That's it. The installer:

1. downloads the latest release (`Tesseract.zip`, a universal app for Apple silicon and Intel),
2. installs it into `/Applications` (or `~/Applications` if that folder isn't writable),
3. clears macOS's download quarantine flag, so the app opens without a security prompt,
4. checks the app's code signature, then
5. starts Tesseract. On the first run a short guide helps you pick a video.

No Xcode needed. Running it again updates Tesseract in place. Your videos and settings stay.

**Where is it?** Look for the small cube in the menu bar. On a MacBook with a notch, a crowded
menu bar can hide it behind the notch. If you can't see it, **double-click Tesseract in
Applications** (or open it from Spotlight) and the Settings window appears.

### Manual install

1. Download [`Tesseract.zip`](https://github.com/Soumen-Developer/Tesseract/releases/latest/download/Tesseract.zip)
   from the [latest release](https://github.com/Soumen-Developer/Tesseract/releases/latest).
2. Double-click the zip, then drag `Tesseract.app` into **Applications**.
3. Open it the first time like this:
   - **macOS 13 and 14:** right-click (or Control-click) `Tesseract.app`, choose **Open**, then
     **Open** again.
   - **macOS 15 and later:** double-click it once and close the warning. Then go to
     **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

   Prefer Terminal? `xattr -dr com.apple.quarantine /Applications/Tesseract.app` does the same.

<details>
<summary><b>Why does macOS warn me?</b></summary>
<br>

Apple only skips that warning for apps that are **notarized**, which needs a paid Apple
Developer account. Tesseract is a free hobby project, so it's signed with its own free
certificate, called *Tesseract Self-Signed*, instead. The warning appears once, on the first
launch of a downloaded copy. The one-command installer avoids it by clearing the quarantine flag
on the copy it installs.

Every release is signed with that **same** certificate. That matters: macOS remembers your
choices (the login item now, and Screen Recording or Accessibility when later features ask for
them) by signature, so they **survive updates** and you won't be asked again.

The code is all here, and every release is built from it by GitHub Actions
([`release.yml`](.github/workflows/release.yml)). If you'd rather not trust a download,
[build it yourself](#-build-from-source).
</details>

### Requirements

- macOS 13 Ventura or later, on Apple silicon or Intel.
- **Honest note:** Tesseract is built for macOS 13+, but so far it has only been **tested on
  macOS 27.2** (MacBook Air M3). The Intel half of the universal app is compiled with every
  release but **hasn't been tested on a real Intel Mac yet**. If something misbehaves on an
  older macOS or an Intel Mac, [open an issue](https://github.com/Soumen-Developer/Tesseract/issues).

## ◈ Permissions in plain words

Tesseract asks for a permission only at the moment you switch on a feature that needs it. Never
all at once, never "just in case".

| Permission | v0.1 (this release) | Why it would be needed |
|---|---|---|
| Screen Recording | **Not asked** | Full-desktop lid effects (v0.2) animate a picture of your screen. Wallpaper-only lid mode won't need it. |
| Accessibility | **Not asked** | The volume and brightness HUD (v0.3) listens for the media keys. |
| Calendars | **Not asked** | Calendar peek in the island (v0.3) shows your next events. |
| Login item | Only if you turn on **Open at login** | Starts Tesseract when you log in. macOS may show a notice that a login item was added. |
| Files and folders | **Not asked** | Videos you pick or drop in are copied into Tesseract's own folder, so it never needs access to the rest of your files. |

**v0.1 needs no permissions at all.**

## ◈ Resource use (measured, not promised)

Lightness is a hard rule here: nothing renders, decodes or polls while it can't be seen.

| State | CPU | Memory |
|---|---|---|
| Playing | **≈ 1.7 %** average (peak 3.1 %) | 40–53 MB |
| Paused | **0.0 %** | 20 MB |
| Covered by windows or a full-screen app | **≈ 0 %** | unchanged |

<sub>Measured on a MacBook Air M3, macOS 27.2, two screens (built-in Retina and an external
1080p display) both showing one 2560×1440 HEVC video, with `top -l 6 -s 2` and `footprint`.
The Settings window costs more while it's open; close it and the numbers drop back.</sub>

How it stays this light:

- One video player per distinct video, shared by every screen that shows it.
- Hardware HEVC decoding, plus right-sized, 30 fps, silent copies of your videos.
- Pausing is event-driven (window occlusion, sleep, lock and power notifications), with no
  polling loops.
- The live CPU and memory readout on the Advanced page samples once a second, and only while
  that page is open.

## ◈ Settings tour

<p align="center">
  <img src="docs/assets/screenshots/onboarding.jpg" width="560" alt="The first-run guide: Welcome to Tesseract, with a Get Started button">
  <br><sub><b>First run.</b> A four-step guide: welcome, pick a video, choose features, done.</sub>
</p>

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/assets/screenshots/general.jpg" alt="General page: Live wallpaper switch, Pause button, Open at login and Setup guide">
      <p align="center"><sub><b>General.</b> The main switch, pause/play, Open at login.</sub></p>
    </td>
    <td width="50%" valign="top">
      <img src="docs/assets/screenshots/wallpaper.jpg" alt="Wallpaper page: the video library with four videos">
      <p align="center"><sub><b>Wallpaper.</b> Your library, per-screen choice, Fill/Fit, speed, rotation, lock screen.</sub></p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/assets/screenshots/advanced.jpg" alt="Advanced page: pause rules, the optimize switch and the resource monitor">
      <p align="center"><sub><b>Advanced.</b> Pause rules, video optimizing, a live CPU and memory readout.</sub></p>
    </td>
    <td width="50%" valign="top">
      <img src="docs/assets/screenshots/about.jpg" alt="About page: version, licence and credits">
      <p align="center"><sub><b>About.</b> Version, licence and credits.</sub></p>
    </td>
  </tr>
</table>

From the menu-bar cube you can also **Pause/Play**, skip to the **Next Wallpaper**, open
**Settings…** (<kbd>⌘</kbd> <kbd>,</kbd>) or **Quit**. On macOS 26 and later the panels use
Liquid Glass. Older versions get the classic frosted blur.

## ◈ For AI agents

Coding agents (Claude Code, Codex, Cursor and friends) should start with
**[AGENTS.md](AGENTS.md)**. It has the exact build, test, install and uninstall commands, the
source layout, the house rules and how to check that the app really works. `CLAUDE.md` points to
it too.

Handy launch arguments for scripting and testing:

| Argument | Effect |
|---|---|
| `--background` | Start without opening any window (used by the installer for updates). |
| `--start-paused` | Start paused for this session only. The saved setting is left alone. |
| `--restore-wallpaper-and-quit` | Put the original macOS wallpapers back, turn off Open at login, then quit (used by uninstall). |
| `--render-screenshots <dir>` | Draw every settings page and the guide into `<dir>/*.png` with demo data, then quit. Never touches your library or wallpaper. |

For example: `open -a Tesseract --args --start-paused`. `open` only passes the arguments when
Tesseract isn't already running (otherwise it just shows Settings), so quit it first.

## ◈ Build from source

You need macOS 13+ and **Xcode** with Swift 6 (Xcode 26 or later gets you Liquid Glass). Releases
are built with the newest Xcode on GitHub's macOS runner (Swift 6.2+ required).

```bash
git clone https://github.com/Soumen-Developer/Tesseract.git
cd tesseract
swift build                       # debug build
swift test                        # unit tests
scripts/build.sh                  # universal, signed dist/Tesseract.app + zips
scripts/install.sh --from-source  # build, install into /Applications and launch
```

`scripts/build.sh` signs with the *Tesseract Self-Signed* identity if your keychain has it, and
falls back to an ad-hoc signature if not. To make your own stable identity, so macOS keeps your
permission grants across rebuilds, run `scripts/create-signing-cert.sh` once.

## ◈ Uninstall

```bash
curl -fsSL https://raw.githubusercontent.com/Soumen-Developer/Tesseract/main/scripts/install.sh | bash -s -- --uninstall
```

(Or `scripts/install.sh --uninstall` from a clone.) It quits Tesseract, **puts your original
wallpapers back**, turns off Open at login and moves the app to the Trash. Then it asks before
moving your Tesseract library (imported videos) to the Trash too; if you say yes, it also saves
your settings to the Trash as `Tesseract-settings-<date>.plist` and then clears them. The app and
library go to the Trash through Finder, so **Put Back** works and you can still change your mind.
macOS may ask once to let Terminal control Finder; that's what makes Put Back work. (To bring
the settings back, run `defaults import io.github.soumen-developer.tesseract <that file>`.)

<details>
<summary><b>Uninstalling by hand</b></summary>
<br>

1. Quit Tesseract (menu-bar icon › Quit).
2. Restore your wallpapers and turn off Open at login (this also quits again):
   `/Applications/Tesseract.app/Contents/MacOS/Tesseract --restore-wallpaper-and-quit`
   (Or switch off **Open at login** under General before quitting, and check System Settings ›
   General › Login Items.)
3. Move `Tesseract.app` to the Trash.
4. Optionally delete `~/Library/Application Support/Tesseract` (your imported videos) and run
   `defaults delete io.github.soumen-developer.tesseract` (your settings).
</details>

## ◈ Roadmap

| Version | Codename | What lands |
|---|---|---|
| **v0.1** | Live wallpapers | **This release.** Video wallpapers, per-screen choice, smart pausing, matching lock screen, one-command install. |
| v0.2 | Lid effects | The desktop reacts as the lid closes. Wallpaper-only mode (no permissions) and full-desktop mode, with Duo, Fade, Tilt and Iris presets. |
| v0.3 | Notch island | Now Playing, volume and brightness HUD, battery and connection alerts, timer, calendar peek, file shelf with AirDrop, and a floating pill on screens without a notch. |

Lid effects need a MacBook with a continuous lid-angle sensor (most recent Apple-silicon
MacBooks; the exact list will be verified in v0.2). On other Macs those settings stay hidden.
See [CHANGELOG.md](CHANGELOG.md) for what has shipped.

## ◈ Credits

Tesseract stands on the shoulders of some great open-source work: Mac Duo, Sam Henri Gold's
LidAngleSensor, Atoll, DynamicNotch and mediaremote-adapter. Each is credited, with its licence
and what it's used for, in **[ATTRIBUTION.md](ATTRIBUTION.md)**. v0.1 contains no code from any
of them.

## ◈ Licence

Tesseract is free software, released under the
**[GNU General Public License v3.0 only](LICENSE)** (`GPL-3.0-only`). You may use, study, share
and change it. If you distribute a changed version, you share its source under the same licence.

<p align="center"><sub>Built with Swift, SwiftUI and AVFoundation. Made for desktops with depth.</sub></p>
