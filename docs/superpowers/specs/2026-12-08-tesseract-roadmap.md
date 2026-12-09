# Tesseract roadmap: stages 3–7 (island and music, desktop music visuals, Face Unlock, storage, keyboard sounds)

Date: 2026-12-08 · Status: roadmap approved by the owner. Each stage gets its own design check and plan before it is built.

## Why

The owner wants Tesseract to be one lightweight, beginner-friendly app that brings together three things that would otherwise need separate tools:
- The music-in-the-notch experience of Needle (a commercial app).
- Face unlock, as in Glance (MIT).
- A storage cleaner, as in Mole (GPL-3.0).

These should be better optimised and better at protecting privacy and security than the originals. The resource rule from the main spec still applies everywhere: nothing renders, decodes, polls or listens while it isn't needed.

## Sources studied (2026-12-08)

- **Glance** (github.com/jonnyoo/glance, MIT, macOS 15+).
  - Recognises faces with Vision and an ArcFace Core ML model, using a 512-number embedding per frame.
  - Liveness has deny cues (screen glare, device bezel) and confirm cues (3D landmark geometry, nose parallax, blinks).
  - Embeddings are encrypted with AES-GCM, and the password is encrypted with a Keychain key that requires user presence.
  - It unlocks by **typing the stored password** with Accessibility.
  - Other features: trusted places, multiple identities, a notch UI that draws on the lock screen with a private SkyLight API, and an edge light for dark rooms.
  - Its own warning: it cannot reliably beat a video of the user.
  - **Its ArcFace weights come from InsightFace, whose pretrained models are licensed for non-commercial research only.**
- **Mole** (github.com/tw93/Mole, GPL-3.0, a shell CLI).
  - clean (caches, logs, leftovers), uninstall (the app plus its launch agents and preferences), analyze (disk explorer), optimize (DNS, QuickLook, databases; admin), purge (build artifacts), installer (old installers), slim (strip Intel code; admin), status (live stats).
  - It previews with a dry run.
- **Needle** (needlemac.com, a commercial app, macOS 14+).
  - The notch island player with weather and AirPods.
  - A lock-screen player with full-size art under a glass clock.
  - A desktop turntable, sleeve or aura behind windows.
  - Beat-reactive live wallpapers.
  - Word-by-word lyrics in a dozen styles, plus "Stars" constellation lyrics.
  - Beat Glow, a ring of light around the screen.
  - Volume and brightness sliders at the screen edge.
  - A listening diary, painted wallpapers, keyboard sounds with a typing-speed counter, and Face Unlock in beta.
  - **We build similar features in Tesseract's own design. We copy none of Needle's code, artwork, names or branding.**

## Owner decisions (2026-12-08)

1. **Face model:** not bundled. When Face Unlock is first turned on, Tesseract shows the model's licence, downloads the model once, and verifies its checksum.
2. **Lock screen drawing:** allowed through the private API (as Atoll and Glance do), with **auto-fallback**. If a macOS update breaks it, those parts switch off quietly and the app doesn't crash.
3. **Storage cleaner:** the **safe set only**. No admin password, a preview first, and everything goes to the Trash.
4. **Order:** island and music, then desktop music visuals, then Face Unlock, then storage, then keyboard sounds.

## Stage 3: Notch island and music

This extends the island already designed in the main spec with Needle-class music features:

- **Now Playing**
  - Spotify and Apple Music are picked up automatically through mediaremote-adapter (BSD-3), as planned.
  - Controls, artwork, and a scrubber.
- **Lyrics**
  - Word by word, in several styles: line, karaoke, wave, "Stars" constellation, big centred.
  - Fetched from LRCLIB (a free public API) when a song starts, and cached on disk.
  - The UI says plainly that this is the only network use. It can be turned off.
- **Beat Glow**
  - A thin light around the screen edges, drawn in a click-through overlay at the top level, pulsing with the music.
  - Beat detection runs on-device on system audio through a Core Audio process tap of the music app (macOS 14.2+). This needs the "System Audio Recording" permission, asked for only when Beat Glow is switched on.
  - On older macOS, or without permission, Beat Glow falls back to a gentle pulse driven by the song's tempo.
- **Lock-screen player**
  - Play, pause and skip, plus full-size artwork in its own colours, under a glass clock.
  - Uses the private lock-screen window API with auto-fallback (decision 2).
- **AirPods**
  - Shown in the island when they connect, with battery levels where the system exposes them.
- **Volume and brightness**
  - Sliders at the screen edge, in addition to the island HUDs already in the spec.
- **Weather**
  - The next 6 hours, one swipe from the song.
  - Uses Open-Meteo (free, no key). Location is asked for only when weather is turned on; city-level location is enough.
- **Listening diary**
  - What was played, kept only on this Mac in a local SQLite file, with export and delete.

Resource rules: the visualiser and Beat Glow analyse audio only while music is playing and the feature is visible. The lyrics fetch happens once per song.

## Stage 4: Desktop music visuals

- **Turntable, sleeve or aura** behind the windows, built on the existing wallpaper layer.
  - The record spins in step with play and pause; its speed is set by the GPU, with no CPU timers.
- **Beat-reactive live wallpapers**
  - Built-in procedural scenes (aurora, particles, waves) drawn with the LidRender Metal stack, driven by the stage 3 beat signal.
  - They pause by the same rules as video wallpapers.
- **Painted wallpapers**
  - A downloadable pack of public-domain paintings from open-access museum collections, such as the Art Institute of Chicago (CC0) and The Met (Open Access CC0), sized for the Mac.
  - Credits are listed in the app.

## Stage 5: Face Unlock, hardened (macOS 15+ only; hidden on older systems)

The base follows Glance's approach: Vision face detection, an embedding model, liveness cues, and typing the stored password through Accessibility.

**Hardening beyond Glance:**
- **Secure Enclave key protection**
  - The password and the face embeddings are encrypted with an AES key that is wrapped by a Secure Enclave P-256 key.
  - The Secure Enclave key has access control `biometryCurrentSet` with `devicePasscode` as fallback. Enrolling a new fingerprint invalidates it, so the user has to re-authorise.
- **Face ID-style limits**
  - The password is always required after a restart, after 48 hours without a password unlock, and after 5 failed face attempts in a row.
  - After a failure, the next attempt waits longer: 1 s, 2 s, 5 s, then 30 s.
- **Active liveness challenge on by default**
  - The user is asked to make a small, randomly chosen head movement (for example, turn slightly left or up), checked against the change in landmark geometry.
  - This sits on top of Glance's passive cues and defeats a replayed video in most cases.
  - It can be set to "Strict", "Balanced" or "Off (not recommended)".
- **Context gates**
  - Optional trusted places and trusted Wi-Fi.
  - Only the built-in camera by default.
  - No unlock while the lid is closed in clamshell mode, unless the user picks an external camera.
  - Never while a screen-sharing session or Remote Login is active.
- **Credential handling**
  - The password is decrypted only into `mlock`ed memory and zeroed after use.
  - It is typed only after checking that the session is really on the loginwindow lock screen (`CGSessionCopyCurrentDictionary`).
  - Nothing is ever logged.
- **Local audit log** (no images) of the last 100 attempts, showing success or failure and the reason, viewable and deletable.
- **Face model:** downloaded on first use with its licence shown (decision 1). The model is checksum-pinned, and the download is verified before it loads.
- **Honest UI:** a clear warning that it is a convenience, not a security upgrade, and is weaker than Touch ID. Shown at first enable and in Settings.

Resource rules: the camera runs only from the wake or lock event until an unlock or a 10 s timeout. Nothing runs otherwise.

## Stage 6: Storage cleaner (safe set, native Swift)

A native reimplementation of Mole's safe features. Mole is GPL-3.0, the same licence as Tesseract; any logic that is ported carries Mole's notice in `ATTRIBUTION.md`.

- **Analyse:** a visual disk map (sunburst and list), large-file finder, scanning external drives.
- **Clean:** user caches, logs, old installers (`.dmg`/`.pkg` in Downloads), and developer build artifacts (`node_modules`, `DerivedData`, `target`, and so on, under chosen folders).
- **Uninstall:** the app plus its leftovers (Application Support, Caches, Preferences, LaunchAgents, Containers).
- **Safety:**
  - Every action shows a **preview** with sizes first.
  - Everything goes to the **Trash**; nothing is deleted outright.
  - There is a protected list, and Apple, system and running-app files are never touched.
  - No admin password (decision 3).
- **Status:** a live system panel showing CPU, memory, disk and network, sampled only while it is visible.

## Stage 7: Keyboard sounds and typing counter

- Realistic key sounds (Office, Retro, Off), from Tesseract's own recorded or synthesised samples.
- A small keycap character that shows words per minute.
- A listen-only key monitor, which needs the Input Monitoring permission, asked for only when the feature is switched on.
- Key contents are never stored: only timing, used for WPM.

## Permissions by feature (asked only when the feature is switched on)

| Feature | Permission |
|---|---|
| Whole-desktop lid effects | Screen Recording |
| Volume and brightness HUD | Accessibility |
| Beat Glow and beat wallpapers | System Audio Recording (Core Audio tap) |
| Weather | Location (city level) |
| Calendar peek | Calendar |
| Face Unlock | Camera, Accessibility, Touch ID or password |
| Keyboard sounds | Input Monitoring |
| Lyrics and weather | Network (only these two) |

## Not doing

- No copies of Needle's assets or branding.
- No account, analytics or tracking.
- No admin-level storage operations.
- No bundled ArcFace weights.
