<p align="center">
  <img src="docs/assets/logo.png" width="128" height="128" alt="The Tesseract logo: a glowing cube inside a cube">
</p>

<h1 align="center">Tesseract</h1>

<p align="center">
  <b>A hyper-dimensional desktop for your Mac.</b><br>
  <sub>Live video and picture wallpapers, lid effects and a notch island. One tiny menu-bar app.</sub>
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
  <a href="#-notch-island">Island</a> ·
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
it. And a black island grows from the notch to show what's playing, short alerts and a timer.

It lives in the menu bar, has no Dock icon, asks for **no permissions** unless you switch on a
feature that needs one, and is free and open source under the GPL.

## ◈ What it does

<table>
  <tr>
    <td width="33%" valign="top">
      <h3>▶ Live wallpapers</h3>
      <sub><b>AVAILABLE NOW · pictures since v0.2</b></sub>
      <p>Any video or picture becomes your desktop: the same one on every screen or a different one per screen.
      It pauses by itself when windows cover it, so the battery barely notices.</p>
    </td>
    <td width="33%" valign="top">
      <h3>◢ Lid effects</h3>
      <sub><b>AVAILABLE NOW · v0.2</b></sub>
      <p>Your desktop reacts as you close the MacBook lid, with 20 effects, from a gentle Duo
      fold to Matrix Rain and Shatter, drawn smoothly once per display refresh. Choose
      wallpaper-only (no permissions) or the whole desktop.</p>
    </td>
    <td width="33%" valign="top">
      <h3>⬭ Notch island</h3>
      <sub><b>NEW · v0.3</b></sub>
      <p>A lean island in the notch: what's playing in any app, with controls, pop-ups for
      battery, Bluetooth and Wi-Fi, and a timer. Macs without a notch get a floating pill.</p>
    </td>
  </tr>
</table>

### Live wallpapers, in detail

- **Any video you like.** MOV, MP4, M4V and anything else macOS can play (HEVC, H.264, ProRes).
  Drag it into the window or use **Add Videos or Pictures**.
- **Pictures too.** JPEG, PNG, HEIC, TIFF, WebP and more. Right-click a picture and choose
  **Picture Options…** for fill, fit, stretch, centre or tile (with black or blurred bars), dim,
  blur, a tint, and an optional slow zoom and pan, with a live preview. The options are baked in
  once, so a still picture costs about 0 % CPU.
- **Every screen covered.** Show one wallpaper everywhere, or choose one for each screen.
- **Your way.** Fill or Fit, playback speed from 0.5× to 2×, and a **slideshow** that changes
  the wallpaper every 1 to 60 minutes: all items or the ones you choose (**Choose Items…**), in
  order or shuffled (every item once per round, never twice in a row), with a crossfade or a cut.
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

<p align="center">
  <img src="docs/assets/screenshots/picture-options.jpg" width="420" alt="The Picture Options sheet: a live preview, then Placement (Fill, Fit, Stretch, Centre, Tile), Around the picture (Blurred or Black), Dim, Blur, Tint and Gentle motion, with Reset to Defaults, Cancel and Done">
  <br><sub><b>Picture Options.</b> Placement, bars, dim, blur, tint and gentle motion, previewed live.</sub>
</p>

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
- The island works on every Mac: in the notch where there is one, as a floating pill below the
  menu bar where there isn't.

## ◈ Lid effects

Close your MacBook's lid slowly and the desktop reacts: it folds back, fades, closes like a
camera or does one of 17 other things, following the lid as it moves and coming back as you
open it again. Lid effects are **off until you switch them on**. The first-run guide offers
them already switched on if your Mac has the sensor.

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
| **Fixed starting angle** | Off (default): the effect begins as soon as you start closing the lid, from wherever it was resting. On: you pick the angle (**Starts at**) instead. |
| **Starts at** | Shown with **Fixed starting angle** on: how far open the lid is when the effect begins, 60° to 140°, default 100°. |
| **Clear after holding still** | Stop moving the lid for this long and the screen goes back to normal: 1 to 5 seconds, default 2. |
| **Soft blur** | Softly blurs the picture as it folds away. |

<p align="center">
  <img src="docs/assets/screenshots/lid-effects.jpg" width="560" alt="The Lid Effects page's effect picker: 20 effects in Classic, Sci-fi and Playful groups, each card with a symbol and a one-line summary, and Try it for the selected one">
  <br><sub><b>The effect picker.</b> Pick a card, then <b>Try it</b>.</sub>
</p>

### The 20 effects

| Group | Effect | What it does |
|---|---|---|
| Classic | **Duo** (default) | Your desktop shrinks into the hinge as the lid closes: a faithful port of Mac Duo's Duo. The Dock stays put while upper content drifts up and out, blurring toward the top inside a dark feathered border. |
| Classic | **Ghost** | Your desktop tilts away behind the lid and softly blurs (ported from Mac Duo). |
| Classic | **Roll** | Your desktop rolls up like a poster, down to the hinge (ported from Mac Duo). |
| Classic | **Shutter** | Panels slide down and stack up like a roller shutter (ported from Mac Duo). |
| Classic | **Flex** | Your screen bends and squashes down onto the hinge (ported from Mac Duo). |
| Classic | **Fade** | Your desktop gently fades to black. |
| Classic | **Iris** | A circle closes in on your desktop, like a camera lens. |
| Classic | **Tilt** | Your desktop tips backwards and dims as the lid closes. |
| Classic | **Curtain** | Your desktop draws to the middle like a pair of curtains. |
| Classic | **Blinds** | Slats close one by one, like window blinds. |
| Sci-fi | **Warp** | Your desktop streaks away like a jump to light speed. |
| Sci-fi | **Hologram** | Your desktop flickers into a cyan hologram and fades out. |
| Sci-fi | **Event Horizon** | Your desktop swirls into a black hole. |
| Sci-fi | **Tesseract Fold** | Your desktop shrinks and turns inside a glowing tesseract. |
| Sci-fi | **Glass Plane** | A frosted glass pane covers your desktop and darkens it. |
| Sci-fi | **Matrix Rain** | Green code rains down the screen and covers your desktop. |
| Playful | **Pixel Dissolve** | Your desktop breaks into big pixels that fall away. |
| Playful | **Melt** | Your desktop drips down the screen like melting wax. |
| Playful | **Ripple** | Waves ripple out from the hinge and wash your desktop away. |
| Playful | **Shatter** | Your desktop cracks like glass and the pieces fall away. |

Every effect works in both modes and starts from exactly what is on screen: at rest it is
invisible, and it fades in over the first few degrees, so nothing pops.

### Smooth by design

The lid sensor reports whole degrees, a few times per hand movement, which used to make the
effect move in visible steps. Since v0.2 the effect is drawn **once per display refresh, off the
main thread**, by one shared Metal renderer synced to the display (`CAMetalDisplayLink` on macOS
14 and later, `CVDisplayLink` on 13). The lid angle is de-quantized (the whole-degree steps become
a continuous estimate) and evaluated at each frame's own time, so the motion stays even, and the
blur comes from a mip pyramid, so it grows continuously too. Nothing of this runs at rest: the
display link exists only while an effect is on screen.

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
- **No lid:** a Mac mini, Mac Studio or Mac Pro has no built-in screen, so there is nothing to
  check and lid effects can't be used; the Lid Effects page says it can't check for the sensor.
  An iMac has a built-in screen but no lid sensor, so its page says **Not available on this
  Mac**. Either way the menu item is hidden and nothing runs.

Tesseract checks for the sensor with the built-in screen. When there isn't one (a Mac mini,
Mac Studio or Mac Pro, or a MacBook started with its lid closed on an external display), the
Lid Effects page says it can't check yet: if this Mac has a lid, open it and the page updates.

**Honest note:** the sensor reading is tested on hardware, every effect is unit-tested, and the
smoothness was measured with the built-in demo in Whole desktop mode (see
[Smoothness](#smoothness-measured)). Closing a real lid through every effect, Wallpaper only
on an uncovered desktop, and lid effects on macOS 13 and 14 (only macOS 27 has been tried on
hardware) still need a hands-on check. If something looks wrong, please open an
issue.

## ◈ Notch island

A black island grows from the notch to show what's playing, short alerts and a timer. While
there's nothing to show it stays out of sight, blended into the notch. It's **on by default**
and asks for nothing until you switch on a feature that needs it.

- **Now Playing.** Play something in Spotify, Music, a browser or a podcast app and the island
  shows it beside the notch. Rest the pointer on it (or click it, if you turn hover off) to open
  it: artwork, title and artist, play/pause, next, previous and a seek bar. Click the artwork to
  bring the player forward.
- **Pop-ups.** A short message from the notch when you plug in or unplug, when the battery is
  full or down to 20 % and 10 %, when Wi-Fi connects or drops, and (if you switch them on) when
  Bluetooth headphones, keyboards and other devices connect or disconnect. They close by
  themselves. Devices and Wi-Fi that reconnect within about 5 seconds of waking stay quiet;
  one that takes longer (Wi-Fi often does) gets its usual pop-up, such as "Wi-Fi connected".
- **Timer.** 1, 5, 10 or 25 minutes, started from the open island or from **Timer** in the
  menu-bar menu. A ring beside the notch counts down, and the island pops up when it ends, even
  if the Mac slept through it.

On a screen without a notch (an older Mac, an external display, a MacBook closed on a display)
the island is a floating pill just below the menu bar, shown only while it has something to show.
Over a full-screen app the compact island hides; pop-ups still show. Tesseract tells a screen
is showing a full-screen app by its window filling the screen (on a notched screen, the screen
below the notch while no menu bar shows there), checked when you switch spaces or apps and when
screens change. With the menu bar set to hide automatically **Always**, a window zoomed to fill
the screen below the notch looks the same, so the compact island hides over it too. While hidden
over the notch the island draws nothing, so it doesn't show in screenshots, recordings or
screen sharing.

### The choices

All of these are on the **Island** page in Settings.

| Setting | What it does |
|---|---|
| **Island** | The main switch (on by default). Off, nothing of the island runs. Also in the menu-bar menu, checked while on. |
| **Screen** | **Automatic** (default): the built-in screen's notch, or a pill on the main screen when there's no notch. **Main screen**: the screen with the menu bar. **All screens**: one island on every screen. |
| **Open on hover** | On (default): rest the pointer on the island to open it, after the **Hover delay** (0.1 to 1 second, default 0.3). Off: click it. |
| **Now Playing** | What's playing, with controls. On by default. |
| **Battery** | Plugged in, unplugged, fully charged, 20 % and 10 %. On by default; shown only on Macs with a battery. |
| **Bluetooth** | Devices connecting and disconnecting. **Off by default**, because it needs a permission. |
| **Wi-Fi** | Wi-Fi connecting or dropping (no network name: reading it needs Location Services). On by default. |
| **Timer** | The island's timer and the menu's **Timer** submenu. On by default. |

<p align="center">
  <img src="docs/assets/screenshots/island.jpg" width="560" alt="The Island settings page: the main switch, Show on with Automatic, Main screen and All screens, Open on hover with a 0.3 second delay, and the Activities switches">
  <br><sub><b>The Island page.</b> One switch for the island, then where it shows and what it shows.</sub>
</p>

### What it asks for, and when

- **Nothing at launch**, and nothing for Now Playing, battery, Wi-Fi or the timer.
- **Bluetooth**, only when you switch on **Bluetooth** alerts: macOS asks once. If you say no,
  the Island page shows "Bluetooth access is off." with an **Open System Settings** button
  (Privacy & Security › Bluetooth).
- **Automation** ("Tesseract wants to control Spotify"), only if Now Playing is using the
  Spotify and Music fallback (below), and only the first time you press a control there.

### How Now Playing works, and the fallback

Since macOS 15.4, Apple lets only its own tools read what's playing system-wide. Tesseract
bundles a small open-source music helper ([mediaremote-adapter](ATTRIBUTION.md), BSD-3) that
runs through Apple's own `perl` and streams changes to Tesseract. That is how it sees every app
that plays media. The helper runs only while the island and Now Playing are both on, uses next
to no CPU, and quits with Tesseract, even after a crash. The Advanced page shows its memory while it
runs.

If the helper can't run on your Mac (a future macOS closes the gap, or a manual install kept
its quarantine flag), Tesseract quietly falls back to **Spotify and Music only**, through the
song-change messages those two apps send anyway. The Island page says which source is in use:
"Source: All music apps" or "Source: Spotify and Music only". In the fallback there's no real
artwork, and Music has no seek bar until Automation is allowed.

Some players don't accept every command. When one ignores a button twice in a row, that
button hides (until the player changes) and the Island page says "This player can't be
controlled from the island." Previous restarting the current song counts as working. Nothing
breaks.

To check the helper on your Mac, run
`/Applications/Tesseract.app/Contents/MacOS/Tesseract --now-playing-check` (see
[For AI agents](#-for-ai-agents)).

**Honest note:** the island is unit-tested, and the music helper was checked live, on a MacBook
Air M3 with macOS 27.2. It hasn't been tried yet on macOS 13 or 14, on a real Intel Mac (the
helper's Intel half was only checked under Rosetta), or with every music app. If something
looks wrong, please [open an issue](https://github.com/Soumen-Developer/Tesseract/issues).

## ◈ Permissions in plain words

Tesseract asks for a permission only at the moment you switch on a feature that needs it. Never
all at once, never "just in case".

| Permission | v0.3 (this release) | Why it would be needed |
|---|---|---|
| Screen Recording | Only if you pick **Whole desktop** lid effects | The whole-desktop effect animates a live picture of the built-in screen while the effect is showing. Wallpaper-only lid effects don't need it. See [Whole desktop and Screen Recording](#whole-desktop-and-screen-recording). |
| Bluetooth | Only if you switch on **Bluetooth** alerts on the Island page | To notice devices connecting and disconnecting. Off by default. |
| Automation (Spotify, Music) | Only the first time you press a control while Now Playing uses the **Spotify and Music** fallback | To send play, pause, next, previous and seek to that app. Not needed while the music helper works. See [the fallback](#how-now-playing-works-and-the-fallback). |
| Accessibility | **Not asked** | A later volume and brightness HUD would listen for the media keys. |
| Calendars | **Not asked** | A later calendar peek in the island would show your next events. |
| Login item | Only if you turn on **Open at login** | Starts Tesseract when you log in. macOS may show a notice that a login item was added. |
| Files and folders | **Not asked** | Videos you pick or drop in are copied into Tesseract's own folder, so it never needs access to the rest of your files. |

**With its default settings, v0.3 needs no permissions at all**, island included.

## ◈ Resource use (measured, not promised)

Lightness is a hard rule here: nothing renders, decodes or polls while it can't be seen.

| State | CPU | Memory |
|---|---|---|
| Paused, lid effects off | **0.0 %** | 21 MB |
| Paused, lid effects on, lid open and at rest | **≈ 0.1 %** (0.0–0.2 %) | 22 MB |
| Playing, lid effects off | **≈ 2.7 %** (1.9–3.0 %) | 22 MB |
| Playing, lid effects on, lid open and at rest | **≈ 2.9 %** (2.3–3.3 %) | 22 MB |
| Covered by windows or a full-screen app | **≈ 0 %** for the wallpaper | unchanged |

Lid effects cost about **0.1–0.3 % CPU** at rest (the lid open and still, or the effect
cleared): the sensor is read 4 times a second, and no picture is drawn or captured. While the
lid moves, it's read 60 times a second and the effect is drawn. Only the polling drops back to
4 times a second after 1.5 s without movement: if you hold the lid still part-way closed, the
effect stays on screen (and Whole desktop keeps capturing) until the "clear after holding
still" time has passed. In Wallpaper only, when the built-in screen shows a picture without
motion or no Tesseract wallpaper, the picture the effect starts from is kept ready on the GPU
(about 22 MB at 2940×1912), so closing the lid never waits for it.

With lid effects off, nothing polls the sensor. Tesseract only makes brief one-shot checks
that it exists (open, read once, close): once at launch and, while it hasn't been found, when
the screens change or the Lid Effects page opens, at most once a second. With the lid closed
on an external display, nothing reads or checks the sensor at all.

<sub>Measured for v0.2 on a MacBook Air M3, macOS 27.2, with an external 1080p display attached,
playing one 2560×1440 HEVC video, with `footprint` and `top -l 6 -s 2` (first sample ignored),
15 s after each launch, Settings closed. The paused rows were measured again for the final v0.2
build (`top -l 9 -s 2`, 8 samples): lid effects off 0.0 %, on about 0.1 %. Playback cost depends on the video and on what's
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

### Smoothness (measured)

Each lid effect played as the built-in 10-second demo sweep (whole-degree angles, like the real
sensor, at 25°/s) with `--lid-perf`, on the MacBook Air M3 at 60 Hz, Whole desktop mode. Targets:
velocity CV under 0.15 (even motion), at most 1 % of frames late, main thread blocked under 5 %,
and 4 ms of GPU time per frame at the 95th percentile.

| Effect | Velocity CV | Late frames | Main thread blocked | GPU p50 / p95 | Load average |
|---|---|---|---|---|---|
| Duo | 0.103 / 0.108 | 0 % / 0 % | 2.7 %* / 0.4 % | 0.8 / 2.2 ms | 8 |
| Ghost | 0.105 / 0.114 | 0 % / 0 % | 1.5 % / 0.4 % | 0.8 / 2.2 ms | 9 |
| Warp | 0.113 / 0.113 | 1.6 % / 0.2 % | 1.6 % / 0.4 % | 1.4–1.5 / 4.2–6.0 ms | 60 / 145 |
| Matrix Rain | 0.110 / 0.102 | 0 % / 0.4 % | 0.3 % / 0.3 % | 0.9 / 2.4 ms | 9–11 |
| Shatter | 0.110 / 0.112 | 0 % / 0 % | 0.7 % / 0.6 % | 0.3 / 1.8–1.9 ms | 69 / 125 |
| Pixel Dissolve | 0.109 / 0.103 | 1.3 % / 0 % | 3.0 %† / 0.6 % | 1.0–1.1 / 5.1–7.9 ms | 175 / 129 |

<sub>Two runs each (first / second); Warp, Shatter and Pixel Dissolve were measured again after
they were made cheaper. Frames came one refresh apart (16.67 ms at the median and the 95th
percentile) in every run. \* Includes the app's own launch, which the demo overlaps. † One
163 ms main-thread hiccup at load average 175. The Mac was busy with other apps throughout (load
averages above, three cores pegged), so the GPU tails, and the late frames of the busiest runs,
include other apps' work. Drawn on their own, back to back, at the panel's full 2940×1912 with
the blur rebuilt every frame (`LidEffectBenchmarkTests`, median of three runs at load average
about 8), Shatter takes 0.6 ms at the 95th percentile, Warp 2.2 ms and Pixel Dissolve 2.2 ms, and
no effect more than 3.3 ms. Wallpaper only mode draws the same frames from the video, at the
video's own resolution (2214×1440 for a 1440p video on this panel), but these runs had windows
covering the desktop, so nothing reached the screen there; a run on a clear desktop is still to
do. Measure your own Mac with `scripts/lid-perf.sh`.</sub>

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
      <img src="docs/assets/screenshots/wallpaper.jpg" alt="Wallpaper page: the library with four videos and one picture, and an All, Videos and Pictures filter">
      <p align="center"><sub><b>Wallpaper.</b> Videos and pictures, per-screen choice, Fill/Fit, speed, slideshow, lock screen.</sub></p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/assets/screenshots/lid-finetune.jpg" alt="Lid Effects page, Fine-tune: Fixed starting angle on, Starts at 100 degrees, Clear after holding still 2 seconds, Soft blur">
      <p align="center"><sub><b>Lid Effects.</b> Wallpaper only or Whole desktop, 20 effects, Try it, and fine-tuning.</sub></p>
    </td>
    <td width="50%" valign="top">
      <img src="docs/assets/screenshots/island.jpg" alt="Island page: the main switch, the screen choice, Open on hover with its delay, and the Activities switches">
      <p align="center"><sub><b>Island.</b> Which screen, hover, and a switch for each activity.</sub></p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/assets/screenshots/advanced.jpg" alt="Advanced page: pause rules, the optimize switch and the resource monitor">
      <p align="center"><sub><b>Advanced.</b> Pause rules, video optimizing, a live CPU and memory readout (and the music helper's memory while it runs).</sub></p>
    </td>
    <td width="50%" valign="top">
      <img src="docs/assets/screenshots/onboarding-features.jpg" alt="The first-run guide's features step: Live wallpaper, Lid effects and Island switches">
      <p align="center"><sub><b>First run, step 3.</b> Live wallpaper, lid effects and island switches.</sub></p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/assets/screenshots/about.jpg" alt="About page: version, licence and credits">
      <p align="center"><sub><b>About.</b> Version, licence and credits.</sub></p>
    </td>
    <td width="50%" valign="top"></td>
  </tr>
</table>

From the menu-bar cube you can also **Pause/Play**, skip to the **Next Wallpaper**, switch
**Lid Effects** on and off (a checkmark shows it's on; on Macs with the sensor), switch the
**Island** on and off (checked while on), start or cancel a **Timer** (while the island and its
timer are on), open **Settings…** (<kbd>⌘</kbd> <kbd>,</kbd>) or **Quit**. On macOS 26 and later the panels use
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
| `--render-screenshots <dir>` | Draw every settings page, the Picture Options sheet and the guide into `<dir>/*.png` with demo data, then quit. Never touches your library or wallpaper. |
| `--render-lid-frames <effect> <dir> [image] [p,p,…]` | Draw a test picture (or `image`) through a lid effect (`duo`, `fade`, `iris`, `tilt`, …) at progress 0, 0.25, 0.5, 0.75 and 0.9 (or the comma-separated progress values given) into `<dir>/<effect>-<p>.png`, then quit. Frames are rendered as a lid closing from 130°. For checking an effect by eye; never touches your library or wallpaper. |
| `--lid-diagnostics` | Print the lid angle, how often the sensor is read, and the effect's progress for 10 seconds, then quit. Prints `lid sensor: not available` on Macs without the sensor. |
| `--now-playing-check` | Check the bundled music helper and quit: prints whether it was found, whether its self-test passes, and whether something is playing, the player's bundle id and the controls it offers (never a title). Exits 0 when the self-test passes, 1 otherwise. Never touches your library or wallpaper. |
| `--lid-demo [effect]` | Start normally, then play a 3-second lid effect (any effect by its stored name: `duo`, `ghost`, `warp`, `matrixRain`, `shatter`, …; default `duo`) on the wallpaper without moving the lid. Saved settings are left alone. |
| `--lid-demo-mode desktop` | With `--lid-demo <effect>`: play the demo on the whole desktop instead (needs Screen Recording already allowed; otherwise it falls back to the wallpaper). |
| `--lid-demo-duration <s>` | With `--lid-demo`: how long the demo sweep lasts, 1 to 20 seconds (default 3). |
| `-h`, `--help` | Print these arguments and quit. An unknown `--` argument prints an error and exits with status 2, and a second copy started while Tesseract runs quits at once (the one-shot `--render-…`, `--lid-diagnostics`, `--now-playing-check` and `--restore-wallpaper-and-quit` runs excepted). |
| `--lid-perf` | Log smoothness numbers for every lid effect session (demo or real lid): one `perf …` line per second and a `perf session …` summary at the end (frames, frame-interval p50/p95, stalls, velocity CV, GPU time, main-thread blocking). Off by default, and costs nothing when off. |

To measure smoothness yourself, run `scripts/lid-perf.sh` from a clone and move the lid when it
says so (or `scripts/lid-perf.sh --demo ghost [--desktop]` for the built-in sweep). It relaunches
the installed app with `--lid-perf`, prints the lines and relaunches it normally (if it was running before).

The demo (and `--lid-perf`) write what they did to the macOS log. Read it with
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
scripts/build-helper.sh .build/mediaremote-adapter   # the music helper, for debug runs and its tests
swift test                        # unit tests
scripts/build.sh                  # universal, signed dist/Tesseract.app + zips
scripts/install.sh --from-source  # build, install into /Applications and launch
```

`scripts/build.sh` builds the music helper itself and bundles it. It signs with the *Tesseract Self-Signed* identity if your keychain has it, and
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
| **v0.2** ✓ | Lid effects | **Done.** The desktop reacts as the lid closes, with 20 effects in both wallpaper-only (no permissions) and whole-desktop mode, drawn smoothly once per display refresh. Also picture wallpapers with picture options and a slideshow. |
| **v0.3** | Notch island | **This release.** The island in the notch (a floating pill on screens without one): Now Playing from any app with controls, battery, Bluetooth and Wi-Fi pop-ups, and a preset timer. |
| Later | More island | Lyrics, a beat-synced glow and AirPods battery; then volume and brightness HUDs, a calendar peek, a file shelf with AirDrop, and more. |

Lid effects need a MacBook with the lid-angle sensor; see
[Which Macs have the sensor?](#which-macs-have-the-sensor). See [CHANGELOG.md](CHANGELOG.md) for
what has shipped.

## ◈ Credits

Tesseract stands on the shoulders of some great open-source work: Mac Duo, Sam Henri Gold's
LidAngleSensor, gl-transitions, Atoll, DynamicNotch and mediaremote-adapter. Each is credited,
with its licence and what it's used for, in **[ATTRIBUTION.md](ATTRIBUTION.md)**. Duo, Ghost,
Roll, Shutter and Flex, the blur pyramid and the resting-angle start are ported from Mac Duo
(MIT, its notice kept in the ported files). The other effects are written for Tesseract; some
of their looks were inspired by gl-transitions (ideas only, no code). The sensor reader follows
LidAngleSensor's documentation of the sensor, with no code copied.

## ◈ Licence

Tesseract is free software, released under the
**[GNU General Public License v3.0 only](LICENSE)** (`GPL-3.0-only`). You may use, study, share
and change it. If you distribute a changed version, you share its source under the same licence.

<p align="center"><sub>Built with Swift, SwiftUI and AVFoundation. Made for desktops with depth.</sub></p>
