# Tesseract Stage 3a: the notch island (design)

Date: 2026-12-16. Status: draft, waiting for the owner's approval.
Builds on: the main spec (`2026-12-07-tesseract-design.md`, section "Island") and the roadmap
(`2026-12-08-tesseract-roadmap.md`, "Stage 3"). Where this document and the main spec disagree, this
document wins for 3a.

## Intent

Tesseract 0.2 has the live wallpaper and the lid effects. 0.3 adds the notch island: a black shape that
grows out of the MacBook notch to show what's playing and short system alerts, the way the iPhone's
Dynamic Island does. The owner wants it **lean** (the low-resource rule still holds), **friendly to
beginners** (works with no setup, asks for nothing up front), and part of a larger music layer that
later stages build on (lyrics, Beat Glow and AirPods in 3b; HUDs, calendar, shelf, weather, diary and
the lock-screen player in 3c).

Stage 3 is split into three releases. **3a is this document**, and it ships as **v0.3.0**:

- the island window itself (notch and no-notch Macs);
- Now Playing;
- battery, Bluetooth and Wi-Fi alerts;
- a timer.

## Goals

1. With music playing in any app (Spotify, Music, a browser, a podcast app), the island shows the song
   at the notch within about a second of playback starting, and opens on hover to full controls.
2. Battery, Bluetooth and Wi-Fi changes show as a short pop-up from the notch that closes itself.
3. A timer can be started in two clicks and counts down at the notch.
4. Nothing new costs CPU while nothing is happening. Budgets are in "Resource budget" below.
5. No permission prompt appears unless the user switches on the one feature that needs it.

## Non-goals (3a)

- Lyrics, Beat Glow, AirPods battery (3b).
- Volume and brightness HUDs and edge sliders, calendar, file shelf and AirDrop, weather, the
  listening diary, and the lock-screen player (3c).
- Focus mode. There is no reliable way for a self-signed app to read it: the public API needs a
  restricted entitlement, and the file-based workaround needs Full Disk Access and broke on recent
  macOS. It's dropped from the island entirely, not just from 3a.
- The Wi-Fi network's name. Reading it needs Location Services, which is too much to ask for this.
- A real audio visualiser. 3a's little bars are decorative; real audio analysis arrives with Beat Glow
  in 3b.

## Anti-goals (would make 3a a failure even if it works)

- The island costs noticeable CPU or battery while idle, or the helper keeps running after Tesseract
  quits or crashes.
- A permission prompt appears at launch or for a feature the user didn't switch on.
- The island covers menu-bar items while it has nothing to show, covers more than a small margin
  beside the notch while compact (see "States"), or steals focus (typing goes to the island, or the
  frontmost app loses its active state) when the user didn't open it.
- The island looks broken on a Mac without a notch, on an external display, or in clamshell mode.
- Code, art, names or branding copied from Needle, boring.notch or Atoll. (Reading them for ideas is
  fine. Any code borrowed from a compatible licence follows AGENTS.md rule 8.)

## Constraints (from the project)

- macOS 13 floor, Swift 5 language mode, universal binary, no third-party Swift packages, GPL-3.0-only.
- AGENTS.md rules: low resources (event-driven, no polling loops, timers only while their result is
  visible), Liquid Glass only behind both guards, permissions only on demand, borrowed code keeps its
  licence and goes in `ATTRIBUTION.md`.
- AGENTS.md rule 6 ("no Island pages or toggles until v0.3") is retired by this stage. Update AGENTS.md
  in the same change that adds the Island page.
- Self-signed with `Tesseract Self-Signed`, hardened runtime (`codesign --options runtime`).

## Approaches considered for Now Playing (owner picked the first)

Apple has blocked ordinary apps from reading the system's Now Playing information since macOS 15.4.

1. **The music helper (mediaremote-adapter), with a fallback. Picked by the owner on 2026-12-16.**
   A small open-source helper (BSD-3, v0.9.1) that works around the block: Apple's own `/usr/bin/perl`
   is allowed to read Now Playing, and it loads the helper's framework, which streams changes as JSON
   lines. It covers every app that plays media. If a future macOS closes the gap, Tesseract falls back
   to Spotify and Music only (approach 2). Trade-off: it relies on a workaround Apple could close.
2. **Spotify and Music only**, through the song-change messages those two apps broadcast
   (`com.spotify.client.PlaybackStateChanged`, `com.apple.Music.playerInfo`). Nothing to break, but no
   browsers or podcasts, and controls need a per-app Automation permission.
3. **Reading Now Playing inside Tesseract** (what older notch apps did). Ruled out: blocked since 15.4.

What the spike on the owner's Mac (macOS 27.2.1, 2026-12-15/16) showed:

- The helper's self-test passes; reading works.
- It streams the title, artist, album, length, elapsed time, playback rate, supported commands and the
  player's bundle ID the moment playback starts, and nothing more until something changes.
- Idle: 0.00 s of CPU over 10 s, about 17 MB. Playing: 0.00 s over 10 s, about 24 MB (without artwork).
- With Spotify playing, macOS listed Play, Pause, Toggle, Next, Previous and others as supported.
- **Not proven:** that sending play, pause, next or seek through the helper actually controls Spotify.
  The owner skipped that check. The design below copes if controls fail (see "Controls").
- The helper does not exit when its parent dies; it only dies on its next write to a closed pipe. So
  Tesseract has to clean it up (see "Helper lifecycle").
- How it was run: the framework was built with `clang` directly (no CMake), **arm64 only**, ad-hoc
  signed, and started from a shell as `/usr/bin/perl mediaremote-adapter.pl <framework> <cmd>`. On
  Apple silicon `/usr/bin/perl` runs as arm64e and loaded the plain arm64 framework without trouble.
  Upstream's CMake builds `x86_64;arm64`, so ship that pair (not arm64e).
- **Recheck on 2026-12-16, in the shipped form**, with Spotify playing:
  - The framework was built universal (`x86_64 arm64`) with `clang`, and the test client too.
  - Both were put in a small app's `Contents/Resources/MediaRemoteAdapter/` and signed with
    `Tesseract Self-Signed` and the hardened runtime. `codesign --verify --strict` passed.
  - The app was launched with `open`, and started the helper as its child.
  - `get` and `test` both worked; `test` passed twice in a row.
  - Spotify kept playing through the self-test.
  - The Intel half also read the song, run under Rosetta.
  - Streaming with artwork for 30 s used 0.06 s of CPU (about 0.2 %) and 20 MB. There were two
    artwork events, about 125 and 160 KB each (base64), far below the 0.5–1 MB that upstream warns
    about.
- **Still not tried:** a download that carries the quarantine flag (the owner's checklist covers it),
  and the real `build.sh` and installed-app path. The plan's **first task is still the packaging
  check** with the real build script, before any island UI. If it fails, stop and bring it back to
  the owner.

## The design

### Code layout (builder's call within these lines)

- **`Sources/TesseractCore/Island/`**: pure logic with XCTest coverage. Island state machine, activity
  priority, notch geometry maths, the Now Playing model (merging the helper's diff lines into a full
  state, extrapolating elapsed time from `timestamp` and `playbackRate`), battery change detection,
  the timer model, and settings.
- **`Sources/Island/`**: a new target (depends on `TesseractCore`), mirroring `Lid`. The panel, the
  SwiftUI views, the helper process, and the system sources (power, Bluetooth, network).
- **`ThirdParty/mediaremote-adapter/`**: the helper's source, vendored at v0.9.1 with its `LICENSE`,
  and an entry in `ATTRIBUTION.md`. Only the files needed to build the framework and run the `.pl`
  script. Any change to it is noted at the top of the changed file.
- **`scripts/build.sh`** builds the framework from that source with `clang` for both architectures
  (no CMake: it isn't installed and isn't needed), puts it and the `.pl` script in
  `Tesseract.app/Contents/Resources/MediaRemoteAdapter/`, and signs the framework before the app.
  It also builds and ships the helper's **test client** (`MediaRemoteAdapterTestClient`, used by
  `test`), signed the same way. The `test` command takes the client's path as the argument after the
  framework: `perl mediaremote-adapter.pl <framework> <test-client> test`. The recheck showed
  `Contents/Resources/` passes `codesign --verify --strict`; `Contents/Helpers/` is fine too if the
  builder prefers it. `swift build` alone doesn't build the framework; for development, a small
  script (or a `build.sh` flag) builds it into `.build/`, and the app finds it there when not running
  from a bundle.
- **Entitlements:** 3a adds an entitlements file to `build.sh`'s `codesign` call (for Apple Events;
  see the fallback).
- **Debug runs have no `Info.plist`** (`build.sh` writes it). So the Bluetooth and Automation
  permission flows can only be tested in a `build.sh` build, not from `.build/debug`.

### The island window

- One borderless, non-activating `NSPanel` per island, at a level just above the menu bar
  (`.mainMenu + 3` or similar), clear background, no shadow from the window itself, never key or main,
  joins all spaces, stays put in Mission Control, and is ignored by window cycling. It never takes
  focus: clicks on its buttons act without activating Tesseract.
- **Size and position:** on a screen with a notch, the notch is the gap between
  `auxiliaryTopLeftArea` and `auxiliaryTopRightArea` (both `CGRect?`, macOS 12+; nil means no notch),
  and its height is `safeAreaInsets.top`. On the owner's Mac the notch is 179 × 32 pt on a
  1470 × 956 pt screen.
- **Clicks must reach the menu bar** wherever the island isn't drawn. There's no per-pixel API for
  this: a clear, non-opaque window usually lets clicks through fully transparent pixels, but that
  isn't documented for SwiftUI-hosted content. The builder's first island task checks it on the
  owner's Mac. If it doesn't hold, **resize the panel to each state's shape** (animating the window
  frame along with the shape) instead of keeping one big panel.
- **No notch:** a floating pill of the same style, centred just below the menu bar (or at the top
  edge on a screen with no menu bar, which the owner's external display has), visible only while it
  has something to show (it doesn't sit there empty).
- **Which screen:** a setting with three choices:
  - **Automatic** (default): the built-in screen if it has a notch; otherwise the main screen as a
    pill. In clamshell mode the built-in screen is gone, so the island moves to the main external
    screen as a pill.
  - **Main screen**: always the main screen (notch or pill).
  - **All screens**: one island per screen, all showing the same activity.
  Rebuild on `NSApplication.didChangeScreenParametersNotification`, never by polling.
- **Full-screen apps:** on a screen showing a full-screen app (no menu bar), compact Now Playing and the
  timer hide; pop-up alerts still show. There's no notification that says a screen went full-screen,
  so on `NSWorkspace.activeSpaceDidChangeNotification`, app activation and screen changes, do one
  `CGWindowListCopyWindowInfo` check of window bounds (bounds need no Screen Recording permission).
  No polling. *(If this proves unreliable, keep the island visible.)*
- **Look:** pure black, blending into the notch, with rounded lower corners. On a pill (no notch) the
  same black shape with a subtle border so it reads on a dark wallpaper. No glass on the island
  itself; glass is for the Settings page.

### States

| State | What it looks like | When |
|---|---|---|
| Hidden | Exactly the notch (invisible). No-notch: not shown. | Nothing to show. |
| Compact | The notch widened a little, with something small on each side. | Music is playing, or a timer is running. |
| Expanded | A panel dropping down from the notch with full controls. | Mouse rests on the island for about 0.3 s (adjustable), or a click. Closes about 0.3 s after the mouse leaves. |
| Pop-up | Compact-sized or a bit wider, shows one alert, closes itself after about 3 s. | Battery, Bluetooth, Wi-Fi, timer finished. |

- Pop-ups queue: one at a time, newest wins if more than three are waiting, and a pop-up never
  interrupts an open (expanded) island; it waits until it closes.
- Animations are SwiftUI springs. Nothing animates in Hidden or Compact, except the timer ring
  (below).
- Hover uses a tracking area on the panel, never a global mouse monitor (it would wake Tesseract on
  every mouse move anywhere). Only an `NSTrackingArea` with `.activeAlways` is documented to work while
  Tesseract isn't the active app. SwiftUI's `.onHover` doesn't document its options, so if it doesn't
  fire while another app is frontmost, use an `NSTrackingArea` directly. Buttons and the seek bar must
  work on the first click even though the panel never becomes key (`acceptsFirstMouse` returning
  true where needed). Both are runtime checks in the first island task.
- **Width while compact:** the compact island adds at most about 40 pt on each side of the notch
  (artwork on one side, a glyph or ring on the other). That space beside the notch can hold the end
  of the app's menus or the first status items; covering it is accepted while something is playing,
  as other notch apps do. The expanded island covers more, but only while the user has opened it.

### Activities and what wins

Compact shows one thing at a time. Priority: a pop-up, then Now Playing (while playing), then the timer.
If music is paused, compact Now Playing stays for 10 s and then hides. Expanded shows Now Playing on
top and, when a timer is running, a timer row below it. With nothing playing and no timer, the expanded
island shows the timer presets and a short "Nothing playing" line. If the timer is switched off too,
hovering the notch with nothing playing does nothing.

### Now Playing

- **Compact:** the album art (small, rounded) on the left of the notch; on the right, a still
  "playing" glyph. The glyph doesn't animate in compact (it would redraw every frame forever).
- **Expanded:** artwork, title, artist, previous / play-pause / next, and a seek bar with the elapsed
  and total time. The seek bar can be dragged when the player supports seeking. Decorative bars next
  to the title animate only while expanded and playing. Clicking the artwork brings the player app to
  the front (`NSRunningApplication` from the bundle ID).
- **Elapsed time** is computed from the last `elapsedTime`, `timestamp` and `playbackRate`, and the
  view updates it about once a second, only while expanded.
- **Artwork:** decoded once per track, scaled down to the size the expanded island draws (about
  128 × 128 px at 2×), and the raw bytes dropped. Only the current track's image is kept.
  *(Builder's call: whether to start the helper with `--no-artwork` and fetch the art with a one-shot
  `get` per track change, or keep it in the stream with the helper's debounce. Pick whichever keeps
  memory in budget. Upstream warns of 0.5–1 MB of artwork per event; the recheck saw 125–160 KB from
  Spotify.)*

#### Controls

- Buttons appear only for commands in the player's `supportedCommands` with `enabled: true`.
- Commands go through the helper: `send <id>` (0 play, 1 pause, 2 toggle, 4 next, 5 previous) and
  `seek <microseconds>`. Each is a short one-shot run of the helper.
- **If a command fails** (non-zero exit, or no state change within about 1 s), that button is hidden
  for the current player until the player changes or Tesseract restarts, and the Island page shows a
  one-line note: "This player can't be controlled from the island." Nothing breaks or nags.
- The first real-player check of controls is an item in the owner's hands-on checklist for 3a
  (see "Verification").

#### Helper lifecycle

- The helper runs only while the island is on **and** Now Playing is on. Switching either off stops it.
- On start, Tesseract runs the helper's `test` once. If it passes, it starts `stream` (with
  `--micros` if that makes the maths simpler). If `test` fails twice in a row, Tesseract uses the
  fallback (below) until the next launch.
- If the stream exits unexpectedly, restart it after 1 s, then 5 s, then 30 s; after three failures in
  ten minutes, switch to the fallback until next launch.
- **No orphans:**
  - On quit and when the feature is switched off: terminate the helper, then kill it if it hasn't
    gone within 1 s.
  - Because the helper doesn't notice its parent dying, Tesseract must make sure a crash (or `kill -9`)
    doesn't leave it running. *(Builder's call how: for example, a few lines added to the vendored
    `.pl` script that exit when the parent process is gone, checked without polling if possible and
    otherwise at most every few seconds, or a pipe on stdin whose closing ends it.)*
  - At launch, kill any leftover helper whose command line points into this app's own bundle.
- **Quarantine:** `install.sh` already clears it, and the README's manual install already has the
  `xattr -dr com.apple.quarantine` step; keep both. If the helper still won't load
  (quarantine or anything else), Tesseract falls back quietly and the Island page's status line says
  "Spotify and Music only". *(Call made here; see the list at the end.)*
- The helper's stderr is logged to the unified log (category `island`), not shown.

#### Fallback (Spotify and Music only)

- Listens for `com.spotify.client.PlaybackStateChanged` and `com.apple.Music.playerInfo` distributed
  notifications. No permission is needed for this.
- What each message carries:
  - **Spotify** (seen on the owner's Mac on 2026-12-16): `Name`, `Artist`, `Album`, `Album Artist`,
    `Duration`, `Playback Position`, `Player State`, `Track ID`, `Track Number`, `Disc Number`,
    `Play Count` and `Has Artwork`. `Has Artwork` is only a flag; there's no artwork URL.
  - **Music** (from public reports, not seen here): `Name`, `Artist`, `Album`, `Total Time` and
    `Player State`. There's no position.
- So the fallback shows title, artist and state for both. It shows a seek position for Spotify only;
  Music gets no seek bar, unless Automation has already been granted, in which case one AppleScript
  query per track gives the position. Both show placeholder artwork. The builder logs one real
  `userInfo` from each app before writing the parser.
- Controls use AppleScript to that one app. macOS asks "Tesseract wants to control Spotify" the first
  time the user presses a button, which is on demand. This needs `NSAppleEventsUsageDescription` in
  `Info.plist` **and**, because the app is signed with the hardened runtime, the
  `com.apple.security.automation.apple-events` entitlement. `build.sh` signs with no entitlements file
  today, so 3a adds one (without it macOS shows no prompt and the controls silently do nothing).
- The Island page says which source is in use: "All music apps" or "Spotify and Music only".

### Battery alerts

- `IOPSNotificationCreateRunLoopSource` on the main run loop; on each callback read the power-source
  description and compare with the last state.
- Pop-ups: plugged in (with the percentage and a charging symbol), unplugged, fully charged, low at
  20 % and at 10 % (each once per discharge).
- The callback fires on every percent and time-remaining change, so compare with the last state and
  stay silent unless one of the alerts above applies.
- macOS's "Is Charged" means at least 95 % and not charging. With optimised or limited charging the
  Mac may stop below that, so "Fully charged" may never show; that's acceptable.
- No permission. On a Mac without a battery, the battery switch is hidden.

### Bluetooth alerts

- `IOBluetoothDevice.register(forConnectNotifications:selector:)`, and a disconnect notification per
  connected device.
- Pop-up: device name and a symbol chosen from its device class (headphones, keyboard, mouse,
  trackpad, speaker, game controller, generic).
- **Off by default.** macOS 14+ asks for Bluetooth permission the first time; switching the alert on
  is what triggers that. A denial gives no error and simply no events, so Tesseract checks
  `CBManager.authorization` and, **only if it's `.denied` or `.restricted`**, shows on the Island
  page: "Bluetooth access is off. Open System Settings" (a button that opens Privacy & Security ›
  Bluetooth). Needs `NSBluetoothAlwaysUsageDescription` in `Info.plist` (without it, the system can
  stop the app). No entitlement is needed: the Bluetooth one is for sandboxed apps.
- On macOS 13, IOBluetooth isn't expected to ask; `CBManager.authorization` may read
  `.notDetermined` there while alerts work, which is why only a denial shows the warning. Untested on
  13 (no 13 machine); note it as a known gap.
- Keep the returned notification objects alive, and unregister them all when the alert is switched
  off.
- Suppress the burst of "connected" alerts at launch and after wake (devices that were already
  connected).

### Wi-Fi alerts

- `NWPathMonitor` limited to Wi-Fi: pop-ups for "Wi-Fi connected" and "Wi-Fi disconnected", with no
  network name. No permission.
- Ignore the first update after starting (it reports the current state), flaps shorter than about
  3 s, and the changes caused by sleep and wake.

### Timer

- Presets 1, 5, 10 and 25 minutes, in the expanded island and in a **Timer** submenu of the menu-bar
  menu (plus **Cancel Timer** while one runs). One timer at a time; starting another replaces it.
  No typed custom time in 3a (the island can't take typing); the main spec's custom time is deferred.
- Compact: a countdown ring on the right of the notch. The ring is a `CAShapeLayer` whose
  `strokeEnd` runs one `CABasicAnimation` for the whole duration, inside an `NSViewRepresentable`.
  Not SwiftUI's `.trim` with a long `withAnimation`: on macOS 13 that recomputes in the app every
  frame. The window server still redraws that small area each frame, which is cheap; measure it
  against the budget. On wake, restart the animation from the wall-clock end date (Core Animation's
  clock may stop during sleep). The remaining minutes as text update once a minute.
- Finished: a pop-up "Timer done" that stays until clicked or 30 s, with the system alert sound
  (respecting the user's alert volume and mute).
- The end time is a wall-clock date, so sleep doesn't stall it; a timer that ends during sleep pops up
  on wake. It does not survive quitting Tesseract.
- The timer is part of the island. When the island is off, or "Timer in the island" is off, the Timer
  submenu isn't in the menu, and switching either off cancels a running timer. There is no
  "Timer done" outside the island (a system notification would need the notification permission).

### Settings and UI

- New `IslandSettings` in `TesseractSettings`. `TesseractSettings` lists its fields by hand, so
  `island` goes into its `CodingKeys`, `init(from:)` and `encode(to:)`. `IslandSettings` gets its own
  per-field `try?` decoder, like `LidSettings`, so one bad field doesn't reset the rest. Defaults:

  | Setting | Default |
  |---|---|
  | Island on | **On** |
  | Which screen | Automatic |
  | Open on hover (otherwise on click) | On; delay 0.3 s (0.1–1 s) |
  | Now Playing | On |
  | Battery alerts | On (hidden without a battery) |
  | Bluetooth alerts | **Off** (asks permission when switched on) |
  | Wi-Fi alerts | On |
  | Timer in the island | On |

  The island is on by default because hidden it's invisible, and it asks for nothing. *(Owner may
  overrule.)*
- **Settings › Island** page, between Lid Effects and Advanced, built like the others: a short
  sentence, the main switch on top, then groups: "Show on" (screen choice, hover), "Activities"
  (the switches above, each with one line of explanation), and a status line for Now Playing's source.
- **Menu:** an **Island** item with a checkmark (like Lid Effects), and the **Timer** submenu.
- **First-run guide:** replace "The notch island arrives in the next update." with an Island row and
  switch, like the Lid Effects row.
- **Advanced page:** the resource dashboard adds the helper's memory when it's running.
- README, CHANGELOG (`[Unreleased]`), AGENTS.md (layout, rules 5 and 6, verify steps) and screenshots
  are updated in the same change set. AGENTS.md rule 10 requires this only for commands, flags and
  launch arguments; doing it for the rest is this design's call.

### Resource budget (M3 Air, same method as AGENTS.md "Resource use")

| Situation | Tesseract (app) | Helper |
|---|---|---|
| Island on, nothing playing, hidden | ≈ 0 % CPU, ≤ +5 MB over 0.2's figure | ≈ 0 % CPU, ≤ 25 MB |
| Music playing, compact | ≤ +0.5 % CPU over the same state without the island | ≈ 0 % |
| Expanded, playing | ≤ 5 % CPU while open | ≈ 0 % |
| Island off | Exactly 0.2's figures; no helper process | none |

No timers or display links run in Hidden or Compact, except what the timer ring needs. Battery,
Bluetooth and Wi-Fi are event callbacks only.

## Verification

- **Unit tests** (TesseractCore): the diff-merge of helper lines (fixtures written by hand, not
  recorded from the owner's listening), elapsed-time extrapolation, the state machine and priorities,
  pop-up queueing, notch geometry for a notch screen, a no-notch screen and clamshell, battery
  transitions (plug, unplug, full, 20 %, 10 %, no re-fire), Wi-Fi flap filtering, timer end across
  sleep, settings decoding from 0.2's stored JSON (island defaults appear).
- **Helper tests:** CI builds and signs the framework and the test client, and checks both
  architectures. The live tests (`test`, a short `stream`, and killing the parent to check no helper
  is left) run on a real Mac and skip themselves when the framework isn't built or the helper's
  `test` fails there (a CI virtual Mac may have no Now Playing service).
- **Owner's hands-on checklist** (written with the plan):
  1. Play in Spotify: the island shows the song; hover opens it; play/pause, next, previous and
     seeking work (**the first real check of controls**).
  2. Play in a browser and in Music.
  3. Plug and unplug power; connect and disconnect a Bluetooth device (with the permission flow);
     toggle Wi-Fi.
  4. Start and cancel a timer; let one finish.
  5. External display, clamshell, full-screen video. Clicking menu-bar items right beside the
     notch while the island is hidden and while it's compact.
  6. Install once from the downloaded zip by hand, without clearing the quarantine flag, and check
     whether Now Playing works or falls back (and that no Gatekeeper warning appears for the helper).
  7. Quit, then `kill -9` Tesseract: no helper left.
  8. Resource numbers for each row of the budget, including a running timer ring.

## Release

- v0.3.0 when 3a passes its review and the owner's checklist. Same release process as 0.2
  (AGENTS.md "Releases"), publishing as Soumen-Developer.

## Left to the builder

Everything marked *(builder's call)* above, plus: exact sizes, corner radii, spring values and
typography of the island (matching the notch's look); file and type names; how the island's state is
shared across several screens; how the dev build finds the helper; and the unified-log messages.

## Calls made in this document (owner to check)

1. The island is **on by default** after updating to 0.3 (it's invisible until something plays).
2. Bluetooth alerts are **off by default**, because they need a permission.
3. Wi-Fi alerts show **no network name**.
4. **Focus is dropped** from the island, not just postponed.
5. The timer has **presets only** in 3a (1, 5, 10, 25 minutes), no typed time.
6. In the fallback, **controls ask for Automation permission** on first use; the fallback shows no
   real artwork, and Music gets no seek bar until Automation is granted.
7. Compact Now Playing has **no moving visualiser**; the bars move only in the expanded island.
8. On a full-screen app's screen, compact activities hide; alerts still show.
9. If the helper can't load (for example a quarantined manual install), Tesseract **falls back
   quietly** to Spotify and Music and says so on the Island page.
10. The timer **exists only with the island**: no Timer menu and no alert when the island or the
    timer switch is off.
