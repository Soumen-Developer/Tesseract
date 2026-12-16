# Attribution

Tesseract is licensed under the [GNU General Public License v3.0 only](LICENSE)
(`GPL-3.0-only`). It learns from, and in later stages may build on, the open-source projects
below. Thank you to their authors.

> **Tesseract contains no code copied from these projects, except the Mac Duo ports named in
> its row below** (MIT; each ported file keeps Mac Duo's notice in its header) **and the
> vendored mediaremote-adapter music helper** (BSD-3-Clause, in `ThirdParty/`, with its licence
> and headers). Mac Duo and
> LidAngleSensor are the references for the lid effects that ship in v0.2, and gl-transitions
> inspired some of their looks (ideas only); Atoll, DynamicNotch
> and mediaremote-adapter are listed because they shape the notch island planned for v0.3. When
> code from one of them is brought in, the copied files keep their original copyright and
> licence headers, and the entry below is updated to name those files.

| Project | Author | Licence | How Tesseract uses it | Stage |
|---|---|---|---|---|
| [Mac Duo](https://github.com/DhananjayBhosale/MacDuo) | Dhananjay Bhosale | MIT | **Reference for the shipped lid effects** (v0.2): the approach of capturing the screen and animating it as the lid closes, a progress curve driven by the lid angle, clearing the screen once the lid holds still (with hysteresis so slow motion doesn't count as still), and a Metal shader compiled at runtime. Tesseract's lid code (`Sources/Lid/`, `Sources/TesseractCore/Lid/`, `Sources/LidRender/`, and the wallpaper's lid session in `Sources/Wallpaper/WallpaperLidSession.swift` with its `LidSurface`) and its other shaders (Fade, Iris, Tilt and the other non-Mac Duo effects in `Sources/LidRender/LidShaders.swift`) are written fresh, except the files and functions named under **Ported** below. **Ported (stage 2.1):** `Sources/TesseractCore/Lid/LidRestingReference.swift` (`LidRestingReference` and `LidMath.restProgress`) adapts `LidMotionReference.swift` and the span rule of `FoldVisualState.at(angle:reference:)` in `FoldVisualAnimation.swift`: the effect starts from the angle the lid last rested at. `Sources/TesseractCore/Lid/LidVisualState.swift` (`LidVisualState`) ports `FoldVisualState.at(angle:reference:)` (the separate progress and defocus curves, the tilt and the reference angle) and the clear of `FoldVisualAnimation.sample` (the 0.6 s eased return) from the same file. `Sources/LidRender/LidShaders.swift` ports Mac Duo's Duo effect (the default branch of `foldEffectPixel` in `Shader.swift`: the hinge-anchored expansion, the height-weighted pyramid blur, the feathered edges, the shade and the disappear term), its `foldSample` helper and its `foldDownsample` kernel, with Perspective fixed at 0.5 and Shadow at 1; it also ports Mac Duo's Ghost, Roll, Shutter and Flex (`foldGhost`, `foldRoll`, `foldShutter`, `foldFlex` in `Shader.swift`, as `lid_ghost`, `lid_roll`, `lid_shutter`, `lid_flex`) and the 4 % seam onset of `foldEffectPixel` (`lid_seam_onset`), with Perspective 0.7 (1.0 for Ghost) and Shadow 0.6 (matched against Mac Duo's own recordings of those effects), Mac Duo's MIT notice in a header comment above them and the changes listed there; `LidRenderScratch` in `Sources/LidRender/LidRenderer.swift` follows the blur-pyramid approach of Mac Duo's `Renderer.prepareBlur` (written for Tesseract, no code copied). | 2 (lid effects, shipped) |
| [gl-transitions](https://github.com/gl-transitions/gl-transitions) | Gaëtan Renaudeau and contributors | MIT | **Idea inspiration only** for some of the shipped lid effects (v0.2): its gallery of GLSL transitions showed which transition looks read well (window blinds, pixelation, ripples, a swirl into a point, zoom streaks, a circle closing). **No code was taken**: Blinds, Pixel Dissolve, Ripple, Event Horizon, Warp, Iris and the other non-Mac Duo effects in `Sources/LidRender/LidShaders.swift` are written for Tesseract, driven by the lid's progress rather than a transition's. | 2 (lid effects, shipped) |
| [LidAngleSensor](https://github.com/samhenrigold/LidAngleSensor) | Sam Henri Gold | Apache-2.0 | **Reference for the shipped sensor reader** (v0.2): his documentation of the MacBook lid-angle HID sensor (usage page `0x20`, usage `0x8A`, feature report 1, the angle as a little-endian value in bytes 1–2). `LidSensor` (`Sources/Lid/LidSensor.swift`) and `LidMath.decodeReport` are written for Tesseract from that documented layout; no code was copied. | 2 (lid effects, shipped) |
| [Atoll](https://github.com/Ebullioscopic/Atoll) | Ebullioscopic | GPL-3.0 | Reference for the notch island: window placement, states and activities. Pieces may be borrowed, with credit. | 3 (notch island, planned) |
| [DynamicNotch](https://github.com/jackson-storm/DynamicNotch) | jackson-storm | GPL-3.0 | Reference for the notch island's shape and animation. Pieces may be borrowed, with credit. | 3 (notch island, planned) |
| [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) | ungive (Jonas van den Berg) and contributors; Alexander5015 | BSD-3-Clause | Now Playing: reads what's playing on macOS 15.4 and later. Vendored at v0.9.1 in `ThirdParty/mediaremote-adapter/` (its `LICENSE` travels with it, and every file keeps its copyright header) and built by `scripts/build-helper.sh` into the app's `Contents/Resources/MediaRemoteAdapter/`. Copyright (c) 2025 and 2026 Jonas van den Berg (the adapter framework and `mediaremote-adapter.pl`); copyright (c) 2025 Alexander5015 (the self-test, `src/adapter/test.m`, and its test client, `src/test/`). **Three Tesseract changes:** (1) a parent watch (`src/adapter/parent_watch.m` and `.h`, new, plus a call at the top of `adapter_stream` in `src/adapter/stream.m`) makes the helper exit when Tesseract exits; (2) the self-test (`src/adapter/test.m`) retries its read while MediaRemote warms up; (3) it is built without upstream's CMake (`CMakeLists.txt` isn't vendored): `scripts/build-helper.sh` compiles the same sources with `clang`. Each changed or added file says so at its top. | 3 (notch island) |

## Licence compatibility

- **GPL-3.0** (Atoll, DynamicNotch): the same licence as Tesseract.
- **MIT** (Mac Duo, gl-transitions) and **BSD-3-Clause** (mediaremote-adapter): permissive licences that are
  compatible with GPL-3.0. Their copyright notice and licence text must travel with any code
  taken from them.
- **Apache-2.0** (LidAngleSensor): compatible with GPL-3.0. Its notice must be kept with any code
  taken from it.

## Also built with

Apple's Swift, SwiftUI, AppKit, AVFoundation, IOKit, ScreenCaptureKit, Metal, Core Video and
SF Symbols. Badges in the README come from
[shields.io](https://shields.io).

## Adding an entry

If you bring code into Tesseract from another project:

1. Keep the original copyright and licence header at the top of every copied file, and add a
   line saying what was changed.
2. Add a row to the table above: project, author, licence, what was taken (name the files), and
   the stage.
3. Make sure the licence is compatible with GPL-3.0-only before merging.
