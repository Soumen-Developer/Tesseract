<p align="center">
  <img src="docs/assets/logo.png" width="128" height="128" alt="The Tesseract logo: a glowing cube inside a cube">
</p>

<h1 align="center">Tesseract</h1>

<p align="center">
  <b>A hyper-dimensional desktop for your Mac.</b><br>
  <sub>Live video and picture wallpapers and lid effects today. A notch island on the way. One tiny menu-bar app.</sub>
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
  <a href="#-lid-effects">Lid effects</a> ·
  <a href="#-settings-tour">Tour</a> ·
  <a href="#-permissions-in-plain-words">Permissions</a> ·
  <a href="#-resource-use-measured-not-promised">Resource use</a> ·
  <a href="#-build-from-source">Build</a> ·
  <a href="#-roadmap">Roadmap</a> ·
  <a href="AGENTS.md">For AI agents</a>
</p>

<p align="center">
  <img src="docs/assets/screenshots/lid.jpg" width="820" alt="Tesseract's Lid Effects settings page: the main switch, Wallpaper only or Whole desktop, and the effect picker with Duo selected and a Try it button">
</p>

---

A tesseract is a cube that unfolds into the fourth dimension. **Tesseract** does something
similar for your desktop: it adds a dimension your Mac didn't have. Drop in any video (or a
picture) and it becomes a living, looping wallpaper on every screen, then quietly powers down
the moment nobody can see it. Close your MacBook's lid slowly and the desktop folds away with
it.

It lives in the menu bar, has no Dock icon, asks for **no permissions** unless you choose the
whole-desktop lid effect, and is free and open source under the GPL.

## ◈ What it does

<table>
  <tr>
    <td width="33%" valign="top">
      <h3>▶ Live wallpapers</h3>
      <sub><b>AVAILABLE NOW · v0.1</b></sub>
      <p>Any video or picture becomes your desktop: the same one on every screen or a different one per screen.
      It pauses by itself when windows cover it, so the battery barely notices.</p>
    </td>
    <td width="33%" valign="top">
      <h3>◢ Lid effects</h3>
      <sub><b>AVAILABLE NOW · v0.2</b></sub>
      <p>Your desktop reacts as you close the MacBook lid, with 20 effects, from a gentle Duo
      fold to Matrix Rain and Shatter. Choose wallpaper-only (no permissions) or the whole
      desktop.</p>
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
  Drag it into the window or use **Add Videos or Pictures**.
- **Pictures too.** JPEG, PNG, HEIC, TIFF, WebP and more, each with its own options: fill, fit,
  stretch, centre or tile (with black or blurred bars), dim, blur, a tint, and an optional slow
  zoom and pan. The options are baked in once, so a still picture costs about 0 % CPU.
- **Every screen covered.** Show one wallpaper everywhere, or choose one for each screen.
- **Your way.** Fill or Fit, playback speed from 0.5× to 2×, and a slideshow that changes the
  wallpaper every 1 to 60 minutes: all items or the ones you choose, in order or shuffled, with a
  crossfade.
- **Battery-friendly copies.** By default each new video is re-encoded once, using your Mac's
  hardware encoder, to HEVC no bigger than your largest screen, at most 30 fps, with no audio.
  Your original file is never touched, and you can switch this off.
- **Smart pausing.** Playback stops when the desktop is covered (including full-screen apps),
  when the Mac sleeps or locks, and in Low Power Mode. Pausing on battery is there too, off by
  default. Every rule is a switch under **Advanced**.
- **Matching lock screen.** A still frame of the video (or the picture itself) becomes your
  macOS wallpaper, so the lock screen and Mission Control match. Your original wallpaper is
  saved first and put back when you switch the live wallpaper off or uninstall.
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
choices (the login item, Screen Recording for whole-desktop lid effects, and Accessibility when
a later feature asks for it) by signature, so they **survive updates** and you won't be asked again.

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
- Lid effects need a MacBook with the lid-angle sensor (see
  [Which Macs have the sensor?](#which-macs-have-the-sensor)).

## ◈ Lid effects

Close your MacBook's lid slowly and the desktop reacts: it folds back, fades, closes like a
camera or does one of 17 other things, following the lid as it moves and coming back as you
open it again. Lid effects are
**off until you switch them on**. The first-run guide offers them already switched on if your
Mac has the sensor.

### Try it in four steps

1. Click the cube in the menu bar and choose **Settings…** (or double-click Tesseract in
   Applications).
2. Click **Lid Effects** in the sidebar.
3. Turn on the **Lid effects** switch. Pick an effect, and press **Try it** to preview it right
   away.
4. Close the lid **slowly**. The effect starts as soon as the lid moves down from where it was
   resting, and it grows as the lid closes. Open the lid again and it reverses. Stop moving the
   lid for 2 seconds and the screen goes back to normal.

### The choices

| Setting | What it does |
|---|---|
| **Wallpaper only** (default) | Only your wallpaper moves; your windows stay put. No permission needed. |
| **Whole desktop** | Everything on the built-in screen folds away, windows too. Needs Screen Recording (see below). |
| **Effect** | One of 20, the same in both modes, grouped as **Classic** (Duo, Ghost, Roll, Shutter, Flex, Fade, Iris, Tilt, Curtain, Blinds), **Sci-fi** (Warp, Hologram, Event Horizon, Tesseract Fold, Glass Plane, Matrix Rain) and **Playful** (Pixel Dissolve, Melt, Ripple, Shatter). Each card says what it does in one line; **Try it** plays the chosen one for 3 seconds. Default: Duo. |
| **Fixed starting angle** | Off (default): the effect starts as soon as you begin closing the lid, from wherever it was resting. On: it starts at the **Starts at** angle instead. |
| **Starts at** | Shown with **Fixed starting angle** on: how far open the lid is when the effect begins, 60° to 140°, default 100°. |
| **Clear after holding still** | Stop moving the lid for this long and the screen goes back to normal: 1 to 5 seconds, default 2. |
| **Soft blur** | Softly blurs the picture as it folds away. |

<p align="center">
  <img src="docs/assets/screenshots/lid-effects.jpg" width="560" alt="The Lid Effects page's effect picker: 20 effects in Classic, Sci-fi and Playful groups, each card with a symbol and a one-line summary, and Try it for the selected one">
  <br><sub><b>The effect picker.</b> Pick a card, then <b>Try it</b>.</sub>
</p>

You can also switch lid effects on and off from the menu-bar cube (**Lid Effects**, checked
while they're on).
Only the **built-in screen** is animated. External screens are never touched.

### Whole desktop and Screen Recording

To fold your windows away too, Tesseract needs a live picture of the built-in screen, and macOS
only allows that with the **Screen Recording** permission. Tesseract asks for it only when you
pick **Whole desktop**, never before. The picture stays in memory, is never saved or sent
anywhere, and is only taken while the effect is showing: from when the lid starts closing (or
passes the **Starts at** angle, with **Fixed starting angle** on) until the effect has cleared
(you opened the lid back, or held it still for the **Clear after holding still** time).

1. Choose **Whole desktop** on the Lid Effects page. macOS shows a permission prompt, and an
   orange banner appears on the page.
2. Click **Open Settings** in the banner (or go to **System Settings → Privacy & Security →
   Screen & System Audio Recording**, called **Screen Recording** on older macOS) and turn on
   **Tesseract**.
3. Come back to Tesseract. If the banner still says it's using wallpaper only, **quit Tesseract
   and open it again** (menu-bar cube › Quit, then double-click it in Applications). macOS often
   applies this permission only after a restart.

Without the permission, Tesseract uses the wallpaper-only effect instead and says so on the
Lid Effects page. Nothing breaks.

While the whole-desktop effect is showing, macOS shows its screen-recording indicator in the
menu bar; it goes away when the effect clears. On macOS 15 and later, macOS may also ask you
from time to time to confirm again that Tesseract may keep recording the screen.

### Which Macs have the sensor?

Lid effects need the continuous lid-angle sensor found in newer Apple-silicon MacBooks.

- **Confirmed:** MacBook Air M3 (the sensor reads the real angle, about 132° when open).
- **Not yet confirmed:** other recent Apple-silicon MacBook Air and 14-inch or 16-inch MacBook
  Pro models probably have it too, but nobody has checked yet. If yours works (or doesn't), please
  [open an issue](https://github.com/Soumen-Developer/Tesseract/issues) so this list can grow.
- **No sensor:** Intel Macs, the M1 MacBook Air, and the 13-inch M1 and M2 MacBook Pro. On
  these, the Lid Effects page explains this instead of showing the controls, the menu item is
  hidden, and nothing runs.
- **No lid:** desktop Macs (like a Mac mini) have no built-in screen, so there is nothing to
  check and lid effects can't be used. The menu item is hidden and nothing runs.

Tesseract checks for the sensor with the built-in screen. When there isn't one (a desktop Mac,
or a MacBook started with its lid closed on an external display), the Lid Effects page says it
can't check yet: if this Mac has a lid, open it and the page updates. Macs without a lid (like
a Mac mini) can't use lid effects.

**Honest note:** the sensor reading is tested on hardware; the effects are unit-tested and
demo-tested. Closing a real lid with the effect on, and the whole-desktop mode with Screen
Recording granted, haven't been checked on a real Mac yet. If something looks wrong, please open
an issue.

## ◈ Permissions in plain words

Tesseract asks for a permission only at the moment you switch on a feature that needs it. Never
all at once, never "just in case".

| Permission | v0.2 (this release) | Why it would be needed |
|---|---|---|
| Screen Recording | Only if you pick **Whole desktop** lid effects | The whole-desktop effect animates a live picture of the built-in screen while the effect is showing. Wallpaper-only lid effects don't need it. See [Whole desktop and Screen Recording](#whole-desktop-and-screen-recording). |
| Accessibility | **Not asked** | The volume and brightness HUD (v0.3) listens for the media keys. |
| Calendars | **Not asked** | Calendar peek in the island (v0.3) shows your next events. |
| Login item | Only if you turn on **Open at login** | Starts Tesseract when you log in. macOS may show a notice that a login item was added. |
| Files and folders | **Not asked** | Videos you pick or drop in are copied into Tesseract's own folder, so it never needs access to the rest of your files. |

**With its default settings, v0.2 needs no permissions at all.**

## ◈ Resource use (measured, not promised)

Lightness is a hard rule here: nothing renders, decodes or polls while it can't be seen.

| State | CPU | Memory |
|---|---|---|
| Paused, lid effects off | **0.0 %** | 21 MB |
| Paused, lid effects on, lid open and at rest | **≈ 0.3 %** (0.2–0.3 %) | 21 MB |
| Playing, lid effects off | **≈ 2.7 %** (1.9–3.0 %) | 22 MB |
| Playing, lid effects on, lid open and at rest | **≈ 2.9 %** (2.3–3.3 %) | 22 MB |
| Covered by windows or a full-screen app | **≈ 0 %** for the wallpaper | unchanged |

Lid effects cost about **0.2–0.3 % CPU** at rest (the lid open and still, or the effect
cleared): the sensor is read 4 times a second, and no picture is drawn or captured. While the
lid moves, it's read 60 times a second and the effect is drawn. Only the polling drops back to
4 times a second after 1.5 s without movement: if you hold the lid still part-way closed, the
effect stays on screen (and Whole desktop keeps capturing) until the "clear after holding
still" time has passed.

With lid effects off, nothing polls the sensor. Tesseract only makes brief one-shot checks
that it exists (open, read once, close): once at launch and, while it hasn't been found, when
the screens change or the Lid Effects page opens, at most once a second. With the lid closed
on an external display, nothing reads or checks the sensor at all.

<sub>Measured for v0.2 on a MacBook Air M3, macOS 27.2, with an external 1080p display attached,
playing one 2560×1440 HEVC video, with `footprint` and `top -l 6 -s 2` (first sample ignored),
15 s after each launch, Settings closed. Playback cost depends on the video and on what's
visible; the v0.1 run measured ≈ 1.7 % (peak 3.1 %) while playing. The Settings window costs
more while it's open; close it and the numbers drop back.</sub>

How it stays this light:

- One video player per distinct video, shared by every screen that shows it.
- Hardware HEVC decoding, plus right-sized, 30 fps, silent copies of your videos.
- Pausing is event-driven (window occlusion, sleep, lock and power notifications), with no
  polling loops.
- Lid effects read the sensor 4 times a second while the lid is still and 60 times a second
  only while it moves. Whole-desktop capture runs only while the effect is showing, from when
  the lid starts closing until the effect has cleared. A sensor that stops answering is retried
  once every 5 seconds.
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
      <img src="docs/assets/screenshots/lid-finetune.jpg" alt="Lid Effects page, Fine-tune: Fixed starting angle on, Starts at 100 degrees, Clear after holding still 2 seconds, Soft blur">
      <p align="center"><sub><b>Lid Effects.</b> Wallpaper only or Whole desktop, 20 effects, Try it, and fine-tuning.</sub></p>
    </td>
    <td width="50%" valign="top">
      <img src="docs/assets/screenshots/advanced.jpg" alt="Advanced page: pause rules, the optimize switch and the resource monitor">
      <p align="center"><sub><b>Advanced.</b> Pause rules, video optimizing, a live CPU and memory readout.</sub></p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/assets/screenshots/onboarding-features.jpg" alt="The first-run guide's features step: Live wallpaper and Lid effects switches">
      <p align="center"><sub><b>First run, step 3.</b> Live wallpaper and lid effects switches.</sub></p>
    </td>
    <td width="50%" valign="top">
      <img src="docs/assets/screenshots/about.jpg" alt="About page: version, licence and credits">
      <p align="center"><sub><b>About.</b> Version, licence and credits.</sub></p>
    </td>
  </tr>
</table>

From the menu-bar cube you can also **Pause/Play**, skip to the **Next Wallpaper**, switch
**Lid Effects** on and off (a checkmark shows it's on; on Macs with the sensor), open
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
| `--render-lid-frames <effect> <dir> [image] [p,p,…]` | Draw a test picture (or `image`) through a lid effect (`duo`, `fade`, `iris`, `tilt`, …) at progress 0, 0.25, 0.5, 0.75 and 0.9 (or the comma-separated progress values given) into `<dir>/<effect>-<p>.png`, then quit. Frames are rendered as a lid closing from 130°. For checking an effect by eye; never touches your library or wallpaper. |
| `--lid-diagnostics` | Print the lid angle, how often the sensor is read, and the effect's progress for 10 seconds, then quit. Prints `lid sensor: not available` on Macs without the sensor. |
| `--lid-demo [effect]` | Start normally, then play a 3-second lid effect (`duo`, `fade`, `iris`, `tilt`, …; default `duo`) on the wallpaper without moving the lid. Saved settings are left alone. |
| `--lid-demo-mode desktop` | With `--lid-demo <effect>` (`duo`, `fade`, `iris`, `tilt`, …): play the demo on the whole desktop instead (needs Screen Recording already allowed; otherwise it falls back to the wallpaper). |

The demo writes what it did to the macOS log. Read it with
`log show --last 2m --style compact --predicate 'subsystem == "io.github.soumen-developer.tesseract"'`.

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
| **v0.1** ✓ | Live wallpapers | **Done.** Video wallpapers, per-screen choice, smart pausing, matching lock screen, one-command install. |
| **v0.2** ✓ | Lid effects | **Done, this release.** The desktop reacts as the lid closes. Wallpaper-only mode (no permissions) with Duo, Fade, Tilt and Iris, and whole-desktop mode with Duo, Fade and Iris. |
| v0.3 | Notch island | **Next.** Now Playing, volume and brightness HUD, battery and connection alerts, timer, calendar peek, file shelf with AirDrop, and a floating pill on screens without a notch. |

Lid effects need a MacBook with the lid-angle sensor; see
[Which Macs have the sensor?](#which-macs-have-the-sensor). See [CHANGELOG.md](CHANGELOG.md) for
what has shipped.

## ◈ Credits

Tesseract stands on the shoulders of some great open-source work: Mac Duo, Sam Henri Gold's
LidAngleSensor, Atoll, DynamicNotch and mediaremote-adapter. Each is credited, with its licence
and what it's used for, in **[ATTRIBUTION.md](ATTRIBUTION.md)**. The lid effects follow Mac Duo's
approach and LidAngleSensor's documentation of the sensor, but are written fresh: Tesseract
contains no code copied from any of these projects.

## ◈ Licence

Tesseract is free software, released under the
**[GNU General Public License v3.0 only](LICENSE)** (`GPL-3.0-only`). You may use, study, share
and change it. If you distribute a changed version, you share its source under the same licence.

<p align="center"><sub>Built with Swift, SwiftUI and AVFoundation. Made for desktops with depth.</sub></p>
