# Tesseract Stage 2.1 (Smooth Lid Effects, Corrected Duo, 12 New Effects) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** finish v0.2.0, now also with static picture wallpapers and picture options (Task 6b), with lid effects that are smooth in both modes (20 effects in total, including four ports of Mac Duo's Ghost, Roll, Shutter and Flex). That covers four things:
- the stutter fix (display-link rendering plus an angle estimate that removes the whole-degree steps);
- the corrected Duo (zooms out toward the hinge, screen stays in place);
- 16 effects in total, each working in Wallpaper-only and Whole-desktop modes;
- one shared Metal renderer.

**Architecture:**
- **New `LidRender` target** (it depends on TesseractCore). It owns the Metal effect library, the per-effect pipelines, the display clock, and a `LidFrameSource` protocol.
- **`Lid`** keeps the sensor, the controller and the ScreenCaptureKit source, and uses `LidRender` for its overlay.
- **`Wallpaper`** uses `LidRender` to draw the effect inside the built-in screen's wallpaper window, fed by an `AVPlayerItemVideoOutput` source (or a still-image source when no video is playing).
- **Controller:** it no longer runs a 60 Hz timer. It publishes a thread-safe motion snapshot, and the renderer evaluates progress at each frame's presentation time.
- **`AppState`** bridges the modules, as before.

**Tech Stack:**
- Metal: function-constant pipelines, `CAMetalLayer`, MPS blur.
- Display clock: `CAMetalDisplayLink` on macOS 14+, `CVDisplayLink` on macOS 13.
- ScreenCaptureKit; `AVPlayerItemVideoOutput`.
- IOKit HID, SwiftUI, XCTest.

**Spec:** `docs/superpowers/specs/2026-12-07-tesseract-design.md`, covering the Lid effects section and the **Addendum: stage 2.1**.

**Evidence:**
- `.superpowers/sdd/2026-12-07-tesseract-stage2-lid/stutter-investigation.md`, with its measurements, the experiment patch (`stutter-perf.patch`) and the analyser (`stutter-perf-analyze.py`).
- The ledger `progress.md` in the same folder, with every earlier ruling.

## Global Constraints

- **Platform:** macOS 13 floor, with `#available` guards (including SF Symbols, via `SymbolCompat`). Universal binary. Swift 5 language mode. No warnings.
- **Resources:**
  - No display link, timer, stream, video output or Metal drawing while lid effects are off or the lid is at rest.
  - The display link runs only during a lid session: from the begin to the end of the clear animation.
  - The video output is attached only during a session.
  - Polling stays at 0, 4 or 60 Hz, with the existing backoff.
- **Smoothness acceptance** (measured with `--lid-perf`, Task 8): velocity CV < 0.15 while moving, main thread blocked < 5 %, ≥ 99 % of frames evenly spaced, and ≤ 4 ms GPU per effect at 60 Hz on the M3 Air, in both modes.
- **Duo: a port of Mac Duo's Duo (MIT), exactly as in the spec addendum's second correction.**
  - The mapping: `expansion = 1 + p·(0.12 + mix(0.30, 0.66, 0.5)·height)`.
  - Height-weighted blur from a mip pyramid; feathered edges with top width `p·(0.075 + 0.15·soft) + 1.5·σ`, side width `(p·(0.055 + 0.12·soft) + 1.5·σ)·h/w` and bottom width `p·(0.012 + 0.025·soft) + 0.5·σ`.
  - Shade `1 − 0.12·p²·height`; disappear `1 − smoothstep(0.86, 1, p)`.
  - Credit Mac Duo's MIT notice in `ATTRIBUTION.md` and in a header comment on the ported function.
- **Progress reference:**
  - Default: the resting angle (the last angle the lid held still, capped at 140°), with span `max(20, rest − 5)` and smoothstep easing.
  - Optional: a fixed threshold (the existing 60–140° slider), shown only when "Fixed starting angle" is on.
  - New field `LidSettings.useFixedStart: Bool = false`, decoded tolerantly.
- **Blur:** use a mip pyramid (blit `generateMipmaps` on a downscaled copy) with LOD sampling for every blurred effect; it is cheaper than MPS and allows height-dependent blur. Use MPS only if an effect needs it.
- **Effect index contract:** do not renumber the existing values; new effects are appended.

  | Effect | Index |
  |---|---|
  | duo | 0 |
  | fade | 1 |
  | iris | 2 |
  | tilt | 3 |
  | warp | 4 |
  | hologram | 5 |
  | blinds | 6 |
  | eventHorizon | 7 |
  | tesseractFold | 8 |
  | glassPlane | 9 |
  | matrixRain | 10 |
  | pixelDissolve | 11 |
  | melt | 12 |
  | ripple | 13 |
  | shatter | 14 |
  | curtain | 15 |
  | ghost | 16 |
  | roll | 17 |
  | shutter | 18 |
  | flex | 19 |

- **Iris:** keep the earlier ruling: centre (0.5, 0.6) in top-left UV, radius to the farthest corner.
- **Settings:**
  - One `LidSettings.effect: LidEffect`, default `.duo`, shared by both modes.
  - When decoding older JSON, migrate from `wallpaperPreset`; if it is missing or unknown, use `desktopPreset`; failing both, use `.duo`.
  - Decoding is field by field.
- **Permissions:** Wallpaper-only needs no permission; Screen Recording is requested only on an explicit Whole-desktop choice (as before).
- **Commits and release:** no AI attribution lines. Release only after the owner's hands-on check (ledger ruling).

## Review Focus

1. **Switching effect or mode mid-session.** The next session uses the new choice, and nothing is left on screen. Tested in Task 3 (`testSettingsChangeDuringSessionAppliesNextSession`).
2. **The video changes, ends, loops, or the wallpaper turns off during a session.** The source keeps the last frame and nothing freezes on screen. Tested in Task 4 (`testSourceSurvivesItemReplacement`, with a fake player item).
3. **The display link must never keep running.** Disable, sleep, clamshell and quit must all stop it. Tested in Task 2 (`testClockStopsOnEnd`) and Task 3 (`testNoClockAfterDisable`).
4. **A sensor reading that jumps more than 10° at once** (a dropped run of reads). The estimator snaps to it without overshooting. Tested in Task 1 (`testLargeJumpSnapsWithoutOvershoot`).
5. **Every effect at p = 0 must look identical to the plain desktop.** No visible pop when a session begins. Tested in Task 2/5/6 (`testEveryEffectIsIdentityAtZero`, which renders a 64×64 texture per effect and compares it to the source within 1/255).

---

## File Structure

```
Sources/TesseractCore/Lid/
  LidAngleEstimator.swift   de-quantizing estimator (pure, time-injected)
  LidEffect.swift           16-case enum: index, title, symbol, summary, group (classic/sciFi/playful)
  LidPresets.swift          keep LidMode; WallpaperLidPreset/DesktopLidPreset become decode-only legacy
  Settings.swift            LidSettings.effect + migration
Sources/LidRender/            NEW target (deps: TesseractCore)
  LidDisplayClock.swift     CAMetalDisplayLink (14+) / CVDisplayLink (13) behind one protocol
  LidFrameSource.swift      protocol LidFrameSource { func texture(at hostTime: CFTimeInterval, cache:) -> MTLTexture? }
  LidRenderer.swift         device, texture cache, per-effect pipelines (function constant `effectIndex`), async warm-up, blur, draw
  LidShaders.swift          Metal source string: common helpers + 16 effects
  LidSurface.swift          a CAMetalLayer host view + session driver (clock → progress → draw)
Sources/Lid/
  LidController.swift       motion snapshot API, no 60 Hz timer
  DesktopCapture.swift      conforms to LidFrameSource (mailbox)
  DesktopFoldOverlay.swift  uses LidSurface
  (FoldRenderer.swift, FoldShader.swift removed → LidRender)
Sources/Wallpaper/
  VideoFrameSource.swift    AVPlayerItemVideoOutput source
  StillFrameSource.swift    still-image source (system wallpaper snapshot)
  WallpaperWindow.swift     hosts a LidSurface on the built-in screen during a session; CA transform path removed
  WallpaperController.swift setLid(state) uses the surface
Sources/TesseractApp/
  AppState.swift, AppDelegate.swift (--lid-perf), UI/LidPage.swift (16-effect grid), UI/OnboardingView.swift
Tests/TesseractCoreTests/  LidAngleEstimatorTests, LidEffectTests, SettingsTests (+migration)
Tests/LidTests/            controller, clock, renderer (Metal-guarded) tests
```

---

### Task 1: Angle estimator, effect catalog, settings migration (Core, pure)

**Files:**
- Create: `Sources/TesseractCore/Lid/LidAngleEstimator.swift`, `LidEffect.swift`
- Modify: `Settings.swift`, `LidPresets.swift`
- Test: `LidAngleEstimatorTests.swift`, `LidEffectTests.swift`, `SettingsTests.swift`

**Interfaces:**
- Produces: `public struct LidRestingReference` (the last still angle, capped at 140, which updates when `LidStillness` reports still above the current progress). Also `LidMath.restProgress(angle:rest:) = smoothstep(clamp((rest − angle)/max(20, rest − 5), 0, 1))`, with tests: `testRestingReferenceStartsImmediately` (rest 132, angle 130 gives progress > 0) and `testFixedStartStillWorks`.
- Produces: `public struct LidAngleEstimator`.
  - `mutating func observe(_ angle: Double, at t: TimeInterval)`
  - `func estimate(at t: TimeInterval) -> Double?`
  - `mutating func reset()`
  - **Model:**
    - An alpha-beta tracker with α = 0.5 and β = 0.1, applied at each *change* of the integer reading.
    - Velocity comes from the timing of those changes, clamped to ±200°/s.
    - The estimate is extrapolated linearly from the last update and clamped to the window `[reading − 0.5, reading + 0.5]` of the latest reading.
    - It reverts toward the raw reading when there's no change for over 0.25 s.
    - A jump over 10° snaps the estimate to the new reading and resets velocity.
- Produces: `public enum LidEffect: Int, CaseIterable, Codable`. The raw values are the index contract and the Codable form is a String name (keep it stable).
  - `title`, `symbol`, `summary`, and `group: LidEffectGroup` (`.classic`, `.sciFi`, `.playful`).
  - **classic:** duo, ghost, roll, shutter, flex, fade, iris, tilt, glassPlane, curtain, blinds
  - **sciFi:** warp, hologram, eventHorizon, tesseractFold, matrixRain
  - **playful:** pixelDissolve, melt, ripple, shatter
  - Summaries are one beginner sentence each. Duo's is "Your desktop shrinks into the hinge as the lid closes."
- Produces: `LidSettings.effect: LidEffect = .duo`, with the migration rule in Global Constraints.
  - `wallpaperPreset` and `desktopPreset` are still decoded but no longer encoded.
  - `LidModeResolver` is unchanged.

- [ ] **Step 1: Write the failing tests.**
  - `testSteadyMotionIsSmooth()`: a lid closing at 12.5°/s, reported as whole degrees at 60 Hz. Estimates at 60 Hz presentation times have a per-frame delta CV under 0.15, and each stays within ±0.5° of the true angle after 0.3 s.
  - `testStillLidSettlesToReading()`
  - `testLargeJumpSnapsWithoutOvershoot()`: 120 → 90 at once gives an estimate in 89.5…90.5 on the next frame, with no value below 89.5.
  - `testReversalDoesNotOvershootPastWindow()`
  - `LidEffectTests`: there are 20 cases; the indices are 0…19 in contract order; every case has a non-empty title, summary and symbol; each group has the listed members.
  - `SettingsTests.testLidEffectMigration()`:
    - `{"lid":{"wallpaperPreset":"iris"}}` gives `.iris`;
    - `{"lid":{"desktopPreset":"fade"}}` gives `.fade`;
    - `{"lid":{"effect":"warp","wallpaperPreset":"iris"}}` gives `.warp`;
    - garbage gives `.duo`.
- [ ] **Step 2:** Run `swift test --filter 'LidAngleEstimatorTests|LidEffectTests|SettingsTests'`. It should FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the same tests (PASS) and the full suite (green).
- [ ] **Step 5:** Commit: `feat(core): lid angle estimator, 16-effect catalog, single effect setting`.

### Task 2: LidRender target: display clock, renderer, Duo/Fade/Iris/Tilt

**Files:**
- Create: the `Sources/LidRender/*` files listed above.
- Modify: `Package.swift`. Add the target, `.target(name: "LidRender", dependencies: ["TesseractCore"])` with v5 settings. Lid, Wallpaper and TesseractApp depend on it. Add a test target `LidRenderTests`.
- Remove: `Sources/Lid/FoldRenderer.swift`, `FoldShader.swift`. Their logic moves here, rewritten for the effect contract.

**Interfaces:**
- Produces:
  - `public protocol LidFrameSource: AnyObject { func texture(forHostTime t: CFTimeInterval, cache: CVMetalTextureCache) -> (MTLTexture, keepAlive: AnyObject)?; var hasNewFrame: Bool { get } }`
  - `public protocol LidDisplayClock: AnyObject { func start(on display: CGDirectDisplayID, _ tick: @escaping (_ targetPresentationTime: CFTimeInterval) -> Void); func stop() }`, with `static func make() -> LidDisplayClock`. The factory returns `CAMetalDisplayLink` on 14+ and `CVDisplayLink` on 13.
    - Callbacks run on the clock's own thread, never main.
    - `stop()` is synchronous and idempotent.
  - `public struct LidMotionSnapshot: Sendable { var effect: LidEffect; var progressAt: @Sendable (CFTimeInterval) -> Double; var blur: Bool; var active: Bool }`
  - `public final class LidSurface`:
    - `init(device:)`
    - `let layer: CAMetalLayer`, configured with `bgra8Unorm`, sRGB colorspace, `maximumDrawableCount` 3, `displaySyncEnabled = true` and `allowsNextDrawableTimeout = false` on the clock thread. Use `presentsWithTransaction = false`.
    - `func begin(source: LidFrameSource, display: CGDirectDisplayID, motion: @escaping () -> LidMotionSnapshot)`
    - `func end(completion: @escaping () -> Void)`, which completes after the last frame at p = 0.
  - **Drawing:**
    - Each tick draws ONLY when progress changed by more than 0.0005 or `source.hasNewFrame` is true.
    - `nextDrawable` is acquired on the clock thread only.
    - The first-frame-presented callback exists so the host can hide the underlying content only after the first frame is on screen.
  - `public final class LidRenderer`:
    - One library is compiled from `LidShaders.source` in the background (`warmUp()`).
    - There is one pipeline per effect, built with function constant `effectIndex` (`MTLFunctionConstantValues`); all of them are built during warm-up.
    - Blur uses `MPSImageGaussianBlur`, with continuous sigma `8·p` via a small LRU cache keyed by sigma rounded to 0.1, or recreated per session if allocation is cheap. Measure it, and record the choice.
    - Sources larger than 1600 px on the long side are downscaled with `MPSImageBilinearScale` into a session-allocated intermediate before blur or multi-pass effects.
  - **Shaders:** common helpers (hash, value noise, luminance, perspective sample) plus `duo`, `fade`, `iris` and `tilt`.
    - `duo`: the Mac Duo port, exactly as in Global Constraints.
    - `fade`: mix toward black by `p`.
    - `iris`: per the ruling, with a 1.5 px soft edge.
    - `tilt`: a perspective lean back about the hinge by `75·p°` (an inverse-projected UV), darkening `0.3·p`, black outside.
  - **Uniforms:** `struct LidUniforms { float progress; float blur; float time; float pad; float2 resolution; float2 sourceSize; }`. `time` is seconds since session begin and drives animated effects. Match the Swift and MSL layouts, and add a stride test.

- [ ] **Step 1: Write the failing tests** (in `LidRenderTests`; Metal tests skip without a device):
  - `testUniformLayoutMatchesShader()`
  - `testAllPipelinesBuild()`: every implemented effect compiles. In this task, duo/fade/iris/tilt build, and effects not yet implemented fall back to fade (logged).
  - `testEveryEffectIsIdentityAtZero()`: for the implemented effects, render a 64×64 gradient source at p = 0, and the output equals the source within 1/255.
  - `testDuoKeepsHingeAndStretchesTop()`: at p = 0.5, sample the bottom-centre pixel. It equals the source within a 2 % position shift. The top-centre pixel samples the source at `1 − 1/expansion(top)` within one pixel.
  - `testClockStopsOnEnd()`: a fake clock, begin then end; no ticks after the completion fires.
- [ ] **Step 2:** Run the tests. They should FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the tests (PASS), plus `swift build` with no warnings.
- [ ] **Step 5:** Commit: `feat(render): display-linked Metal lid renderer with corrected Duo`.

### Task 3: Controller without a timer; Whole-desktop on LidRender

**Files:**
- Modify: `Sources/Lid/LidController.swift`, `DesktopFoldOverlay.swift`, `DesktopCapture.swift`, and `Tests/LidTests/*`.

**Interfaces:**
- Consumes: `LidAngleEstimator`, `LidEffect`, `LidSurface`, `LidMotionSnapshot`.
- **Controller:**
  - Remove the 60 Hz animation `DispatchSourceTimer`.
  - On each sensor reading, feed `LidAngleEstimator` and `LidEngine` (the engine is given the estimate).
  - Keep the *target* as before.
  - Publish `func motionSnapshot() -> LidMotionSnapshot`, whose `progressAt(t)` does three things:
    - evaluates `LidMath.progress(estimate(at: t), threshold)`;
    - gates it by clearing state; when cleared, it decays with `LidMath.smooth` using real `dt`;
    - is lock-protected for reads from the clock thread.
  - `onOutput` now fires only on active/inactive transitions and on mode changes, for begin/end routing; it no longer fires per frame.
  - `currentOutput.progress` stays available for UI and tests.
  - Keep: the polling policy, wake/clamshell handling, the watchdog semantics (the watchdog now checks that the clock is ticking and the snapshot is active), the demo (synthetic angles go through the same estimator path), `--lid-diagnostics`, and keep-alive (no longer needed; delete it if it's redundant and explain why).
- **Whole desktop:**
  - `DesktopCapture` conforms to `LidFrameSource`; its mailbox marks `hasNewFrame`.
  - `DesktopFoldOverlay` hosts a `LidSurface` in its overlay window. The overlay's `alphaValue` stays 1, and the fade-in now lives in the shader as `smoothstep(0, 0.05, p)` applied to the effect strength. Every effect at p ≈ 0 is the plain capture, and the capture is identical to the desktop.
  - The begin/end, timeout, sleep, clamshell and failure paths are unchanged in behaviour.

- [ ] **Step 1: Write the failing tests:**
  - `testNoClockAfterDisable()`
  - `testOutputFiresOnlyOnTransitions()`: a demo sweep produces exactly 1 active output and 1 inactive output.
  - `testSettingsChangeDuringSessionAppliesNextSession()`
  - `testSnapshotProgressMatchesEngineTarget()`: with a still lid at 50° and threshold 100, `progressAt(now)` converges to `LidMath.progress(50,100)`.
  - Update or replace the tests that relied on the 60 Hz timer.
- [ ] **Step 2:** Run the tests. They should FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the full suite (green) and `LidTests` 3×.
- [ ] **Step 5:** Commit: `refactor(lid): presentation-time progress, display-linked Whole-desktop`.

### Task 4: Wallpaper-only on LidRender

**Files:**
- Create: `Sources/Wallpaper/VideoFrameSource.swift`, `StillFrameSource.swift`.
- Modify: `WallpaperWindow.swift`, `WallpaperController.swift`, `AppState.swift`, `AppDelegate.swift` (demo logging).
- Remove: the Core Animation lid-transform path (`applyLid`, `LidTransform` use, the blur and mask code). Keep `LidTransform` only if a test or a consumer still needs it; otherwise delete it with its tests.

**Interfaces:**
- **`VideoFrameSource(item: AVPlayerItem)`:**
  - Attaches an `AVPlayerItemVideoOutput` with Metal-compatible, IOSurface BGRA attributes at `begin` and detaches it at `end`.
  - `texture(forHostTime:)` uses `itemTime(forHostTime:)` → `hasNewPixelBuffer` → `copyPixelBuffer`, and keeps the last buffer when there's no new one.
  - It survives the item being replaced or looped (`AVPlayerLooper`): it re-attaches to the player's current item when the item changes.
- **`StillFrameSource(image: CGImage)`:** a still image, used when the wallpaper is off or has no video. This replaces the snapshot window.
- **`WallpaperController.setLid(_ state: WallpaperLidState?)`:**
  - `WallpaperLidState` now carries `motion: () -> LidMotionSnapshot` instead of a transform.
  - Non-nil: the built-in screen's window hosts a `LidSurface` above its player layer.
  - The player layer is hidden only after the first frame has been presented, and shown again before the surface is removed at `end`.
  - The automatic pause-rule override for the built-in player is kept, as before.
- **`--lid-demo` logging:** the existing `lid-demo` lines now report `effect=`, `p=`, `drawn=` and `presentedFrames=`, read from the surface instead of CA layers.

- [ ] **Step 1: Write the failing tests** (in LidTests or a new WallpaperTests target with Metal/AVFoundation guards):
  - `testSourceSurvivesItemReplacement()`: a fake item swap gives the last frame, and the next texture comes from the new item.
  - `testStillSourceAlwaysHasFrame()`
  - `testPlayerLayerHiddenOnlyAfterFirstFrame()`: through an injected surface.
- [ ] **Step 2:** Run the tests. They should FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run the full suite. Then do a live demo with rule R3 (quit the installed copy first): `--lid-demo duo` and `--lid-demo iris`. The logs show the frames presented and the return to normal playback. Relaunch the installed copy with `--background`.
- [ ] **Step 5:** Commit: `feat(wallpaper): Metal lid effects from the playing video`.

### Task 5: Effects A: Warp, Hologram, Blinds, Event Horizon, Tesseract Fold, Glass Plane

**Files:** modify `Sources/LidRender/LidShaders.swift` (and `LidRenderer.swift` only if an effect needs an extra pass).

**Effect specifications.** These are the visual contract. Constants are starting values, which may be tuned with a note in the report. Notation: `p` is progress 0…1; `uv` is top-left; the hinge `H = (0.5, 1.0)`; the iris centre `C = (0.5, 0.6)`. Every effect is the identity at p = 0 and black or fully gone at p = 1, unless stated.
- **warp:**
  - 12-tap radial streak sampling along the direction toward `H`, with streak length `0.5·p²` of the distance to `H`.
  - Brightness `1 + 0.6·p`, fading to black over p 0.8–1.
- **hologram:**
  - Scan-lines: period 3 px, depth `0.5·p`.
  - RGB split: R and B offset horizontally by ±`8·p` px.
  - Flicker: `1 − 0.25·p·noise(time·12)`.
  - Cyan tint mixed in by `0.6·p`; alpha `1 − smoothstep(0.7, 1, p)`.
- **blinds:**
  - 12 horizontal slats.
  - Slat `i` (counting from the bottom) closes with delay `0.04·i`. Its local progress is `q = clamp((p − 0.04·i) / (1 − 0.44), 0, 1)`.
  - The slat's content scales vertically toward its own centre line by `1 − q`, shaded by `1 − 0.5·q`. Gaps are black.
- **eventHorizon:**
  - Swirl around `C` by angle `7·p·(1 − r/R)²`, where `R` is the farthest-corner distance.
  - Radial pull: sample at `r·(1 + 3·p)`.
  - Black disc of radius `0.35·p·R`, ringed by a glow of width 6 px, colour cyan→violet.
- **tesseractFold:**
  - The desktop scales toward `C` by `1 − 0.6·p` and rotates in-plane by `20·p°`. Background black.
  - Overlay a wireframe tesseract (16 vertices of a 4D hypercube, rotated in the x–w plane by `π/2·p`, perspective-projected) centred at `C`, with size `0.45·R·p`.
  - Edges glow 2 px with a cyan→violet gradient (the app's brand colours).
  - The edges come from a 32-edge list in the shader; precompute the projection per frame on the CPU, and pass up to 32 line segments in a small buffer.
- **glassPlane:**
  - The desktop stays fixed and unchanged.
  - A glass pane covers it: frosted blur sigma `10·p`, darkening `0.6·p`, and a specular band (a soft diagonal highlight) whose position moves from top to bottom with `p`.
  - Edge vignette `0.4·p`.
  - At p = 1 the result is a dark frosted pane, not black.

- [ ] **Step 1:** Extend the tests:
  - `testAllPipelinesBuild()` covers these six.
  - `testEveryEffectIsIdentityAtZero()` includes them.
  - `testEffectsChangeOutputAtHalf()`: for each effect, the output at p = 0.5 differs from the source by more than 2 % of its pixels.
- [ ] **Step 2:** Implement. Measure the GPU time per effect at 2940×1912 on this Mac with a one-off benchmark test (Metal-guarded, reporting rather than asserting). Each must be ≤ 4 ms; simplify any that isn't.
- [ ] **Step 3:** Run a live demo of each of the six in both modes (R3). Read back the `lid-demo` lines.
- [ ] **Step 4:** Commit: `feat(render): warp, hologram, blinds, event horizon, tesseract fold, glass plane`.

### Task 5b: Mac Duo ports: Ghost, Roll, Shutter, Flex

**Reference (MIT):** the copies of Mac Duo's sources in `.superpowers/sdd/2026-12-08-tesseract-stage2_1-smooth-effects/macduo-ref/`:
- `Shader.swift`: `foldGhost`, `foldRoll`, `foldShutter`, `foldFlex`, `foldSample`, and the 4 % seam onset;
- `FoldVisualAnimation.swift`: the defocus curve, plus tilt and `referenceAngle` for Ghost;
- `LICENSE`.

Port these four functions faithfully into `LidShaders.swift`, adapting only:
- the uniform names, to `LidUniforms`, adding the fields they need (`defocus`, `tilt`, `referenceAngle`, `perspective`, `shadow`, `soft`);
- the sampler and mip-pyramid helper, to the LidRender pyramid.

Also port the `FoldVisualState.at(angle:reference:)` defocus and tilt curves into Core (`LidVisualState`), with tests copied from the behaviour in the reference. Put Mac Duo's MIT notice in a header comment on the ported code and in `ATTRIBUTION.md`.

The owner checked these against Mac Duo's site videos (`https://macduo.dhananjaytech.app/assets/{ghost,roll,shutter,flex}.mp4`):
- **Ghost:** the desktop becomes a plane tilting away behind the lid. It narrows at the top, forming a trapezoid, and defocuses.
- **Roll:** the sheet curls into a cylinder that travels down to the hinge, with black above.
- **Shutter:** horizontal panels slide and stack into the hinge.
- **Flex:** the display bows, with its top edge curving, and squashes down onto the hinge.

- [ ] **Step 1:** Extend `testAllPipelinesBuild`, `testEveryEffectIsIdentityAtZero` and `testEffectsChangeOutputAtHalf` to cover the four ports.
- [ ] **Step 2:** Port, build, run the GPU benchmark (≤ 4 ms each), and run a live demo of each in both modes (R3).
- [ ] **Step 3:** Use the browser to capture frames from the reference videos at 0 %, 15 %, 30 %, 40 % and 50 % of their duration. Compare them side by side with `--lid-demo <effect>` frames rendered offscreen (the `--render-lid-frames <effect> <dir>` debug flag writes PNGs at p = 0, 0.25, 0.5, 0.75 and 0.9 from a still test image). Note any visible mismatch and fix it.
- [ ] **Step 4:** Commit: `feat(render): ghost, roll, shutter, flex (ported from Mac Duo, MIT)`.

### Task 6: Effects B: Matrix Rain, Pixel Dissolve, Melt, Ripple, Shatter, Curtain

**Files:** `Sources/LidRender/LidShaders.swift`.

**Specifications:**
- **matrixRain:**
  - Cell grid of 14 px. Each column has a front `f(col) = 1.3·p − 0.3·hash(col)`, measured from the top.
  - Above the front, the pixel is a procedural glyph in green (`#3BFF8A`):
    - a hash-based 5×7 dot pattern per cell, changing over time at 8 Hz per cell;
    - with a brighter head at the front.
  - Below the front, the desktop is darkened by `0.5·p`.
  - At p = 1 the screen is all rain, fading to black over p 0.9–1.
- **pixelDissolve:**
  - Cell size `mix(1, 48, p)` px; the colour is sampled at the cell centre.
  - Cells with `hash(cell) < p^1.5` fall toward the hinge by `0.3·p` of the screen height and fade out.
- **melt:**
  - Columns 10 px wide. Column offset down `p·(1 + 0.8·hash(col))·height`, with uneven drips (`0.05·noise`).
  - Uncovered area is black.
- **ripple:**
  - Displacement along the radius from `H` by `28·p·sin(dist·0.045 − p·18)` px, amplitude fading with distance.
  - Fade to black by `smoothstep(0.6, 1, p)`.
- **shatter:**
  - Voronoi with 36 hash-seeded cells.
  - Each shard translates toward the hinge by `p²·(0.5 + hash)·height`, rotates by `hash·40·p°` about its seed, and darkens by `0.5·p`.
  - Black gaps along cell edges, widening with `p` up to 3 px.
- **curtain:**
  - The desktop splits at x = 0.5. Each half compresses horizontally toward the centre line by `1 − p`.
  - Fabric folds: the shade is multiplied by `0.85 + 0.15·cos(x·40)`, weighted by `p`.
  - Outer areas black.

- [ ] **Step 1:** Extend the same three tests to cover all 20 effects.
- [ ] **Step 2:** Implement. Run the GPU benchmark: every effect ≤ 4 ms.
- [ ] **Step 3:** Run a live demo of each of the six in both modes (R3).
- [ ] **Step 4:** Commit: `feat(render): matrix rain, pixel dissolve, melt, ripple, shatter, curtain`.

### Task 6b: Static pictures as wallpapers, with picture options (owner request, 2026-12-10)

**Files:**
- Core: `VideoItem.swift` becomes a general library item with `kind: .video | .image`. The type name `VideoItem` stays, with tolerant decoding: an old `library.json` decodes as `.video`.
- Core: `VideoLibrary.swift` (image import), `Settings.swift` (`PictureOptions`, slideshow).
- `Sources/Wallpaper/WallpaperWindow.swift` (image content and gentle motion), `WallpaperController.swift`, `SystemWallpaper.swift`.
- `Sources/TesseractApp/AppState.swift`, `UI/WallpaperPage.swift`, plus a new `UI/PictureOptionsSheet.swift`.
- Tests: `LibraryTests`, `SettingsTests`, `WallpaperTests`.

**Interfaces:**
- **Import.** Accept `public.image` files: JPEG, PNG, HEIC, TIFF, WebP and BMP; GIF and APNG use their first frame. Use ImageIO with `kCGImageSourceCreateThumbnailFromImageAlways` and `kCGImageSourceThumbnailMaxPixelSize` set to the largest screen's long side in pixels.
  - With "Optimize new items" on, store the result as HEIC at quality 0.9, falling back to JPEG if HEIC encoding is unavailable. With it off, copy the original.
  - Apply the EXIF orientation.
  - Make a thumbnail the same way videos get one. Its duration is 0.
  - Errors: `LibraryError.notAnImage(String)`, with the message "“x” isn't a picture Tesseract can open."
- **`PictureOptions: Codable, Equatable`** is stored per item in `TesseractSettings.pictureOptions: [UUID: PictureOptions]` and decoded tolerantly.

  | Option | Type and values | Default |
  |---|---|---|
  | `placement` | `fill`, `fit`, `stretch`, `center`, `tile` | `fill` |
  | `dim` | 0…0.6 | 0 |
  | `blur` | 0…30 pt | 0 |
  | `tint` | `RGBColor?` | nil |
  | `tintStrength` | 0…0.5 | 0.2 |
  | `motion` | `off`, `subtle`, `medium` | `off` |

  `fit` and `center` use `backdrop: .black | .blurredFill`, defaulting to `.blurredFill`, which fills the bars with a blurred copy of the picture.
- **Gentle motion** ("Ken Burns"): a slow zoom and pan done as a Core Animation `CABasicAnimation` on the image layer.
  - **Subtle:** scale 1.00 → 1.05 with a pan of 2 % over 45 s, autoreversing.
  - **Medium:** scale 1.00 → 1.10 with a pan of 4 % over 30 s, autoreversing.
  - The render server runs it on the GPU, with no app timers.
  - It pauses (layer `speed = 0`) under the same pause rules as videos (covered, asleep, Low Power Mode, battery) and resumes from where it stopped.
- **Static pictures with motion off cost ~0 % CPU and no animations.** Dim, tint and blur are applied once, when the window is built: a CIFilter render into a cached `CGImage` per screen size. They are not live filters.
- **Slideshow.** `TesseractSettings.slideshow`:
  - `items: [UUID]` (an empty list means the whole library);
  - `shuffle` (default false);
  - `transition`: `.none | .crossfade` (default `.crossfade`, 0.8 s);
  - an interval taken from the existing `rotateMinutes`, plus new options 1 and 3 min.

  A picture can be mixed with videos.
- **Lock-screen match.** For a picture, set the stored picture itself as the system wallpaper. The existing save/restore of the user's original applies.
- **Lid effects.** For a picture, use `StillFrameSource` with the picture after its options (dim, tint, blur) are applied, so the effect matches what is shown. Placement comes from `LidSourceFitter` (fill and fit, plus center, stretch and tile, added to the fitter).
- **UI (Wallpaper page).**
  - "+ Add videos or pictures", using `NSOpenPanel` with `[.movie, .image]`; drag-and-drop accepts both.
  - A filter segmented control: All / Videos / Pictures.
  - Picture cards show a small photo badge.
  - The context menu gets "Picture options…". It opens a glass sheet with a live preview of the current screen's aspect, the six options above, and "Reset to defaults". Changes apply on close, not on every slider tick.
  - Slideshow controls sit under "Change wallpaper every": the interval, Shuffle, Transition, and "Choose items…", which opens a multi-select of library items.

- [ ] **Step 1: Write the failing tests:**
  - `testImportPictureMakesItemAndThumbnail` (PNG and HEIC fixtures generated in the test with ImageIO);
  - `testImportPictureAppliesExifOrientation`;
  - `testImportRejectsNonImageAsPicture`;
  - `testOldLibraryJSONDecodesAsVideo`;
  - `testPictureOptionsDefaultsAndClamp` (dim 0.9 → 0.6, blur 50 → 30, unknown placement → fill);
  - `testSlideshowShuffleCoversAllItemsBeforeRepeating`;
  - `testPicturePreparedImageAppliesDimAndTint` (a pixel check);
  - `testMotionPausesWithPauseRules` (layer speed 0 when paused).
- [ ] **Step 2:** Run them. They should FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Full suite, plus a live check with R3:
  - Import one picture from `/System/Library/Desktop Pictures`, with read-only access to that folder. Set it on all screens, try Subtle motion, and check CPU with `top` (≤ 0.3 % static, ≤ 1 % with motion).
  - Restore the owner's previous video selection afterwards, and leave exactly one /Applications copy running with `--background`.
- [ ] **Step 5:** Commit with the message `feat(wallpaper): static pictures with placement, dim, blur, tint, gentle motion and slideshow`.

### Task 7: UI for 20 effects, plus earlier carry-overs

**Files:** `UI/LidPage.swift`, `UI/OnboardingView.swift` (only if it shows effects), `UI/SettingsWindow.swift` (screenshots), `AppState.swift`, `AppDelegate.swift`, `README.md`, and the test for carry-over C3.

**Interfaces:**
- **Effect grid:** one grid, shared by both modes, bound to `settings.lid.effect`.
  - It's grouped under the headers "Classic", "Sci-fi" and "Playful", with cards in the existing style, 4 per row.
  - Each card has an SF Symbol (with a `SymbolCompat` fallback) and its one-line summary.
  - The per-mode preset pickers are removed.
- **"Try it":** previews the selected effect in the current effective mode, keeping the stepping-aside behaviour.
- **Carry-overs from the ledger:**
  - **C1:** the "unknown sensor" copy must work for Macs without a lid: "If this Mac has a lid, open it and this page updates. Macs without a lid (like a Mac mini) can't use lid effects." The README sentence must match.
  - **C2:** the README wording about brief one-shot sensor checks while effects are off.
  - **C3:** inject a clock into `testReprobesAreLimitedToOnePerSecond`, so it isn't flaky.
  - **C4:** re-wrap README lines ~106 and ~125.
- **Screenshots:** `--render-screenshots` also writes `lid-effects.png`, showing the whole grid. View it.

- [ ] **Step 1:** Implement, build, and run the full suite.
- [ ] **Step 2:** Render the screenshots and view `lid.png`, `lid-effects.png` and `lid-finetune.png`. Iterate on clarity.
- [ ] **Step 3:** Commit: `feat(ui): 20 lid effects grid; lidless-Mac copy; test clock`.

### Task 8: `--lid-perf`, smoothness acceptance, docs

**Files:**
- Modify: `AppDelegate.swift`, `LidSurface.swift`.
- Docs: `README.md`, `CHANGELOG.md` (0.2.0 notes for the smooth renderer, the corrected Duo and 16 effects), `AGENTS.md`, `ATTRIBUTION.md` (gl-transitions, MIT, credited as idea inspiration only, if no code is taken).
- Screenshots: `docs/assets/screenshots/*` (JPEG q85).

**Interfaces:**
- **`--lid-perf`** (off by default): while a session runs, it logs one summary line per second under subsystem `…tesseract`, category `perf`, with these fields:
  - `frames=`
  - `p50ms=`
  - `p95ms=`
  - `stalls=` (intervals over 1.5 refresh periods)
  - `velCV=`
  - `gpuMs=`
  - `mainBlockedPct=` (from a main-thread heartbeat)

  It combines with `--lid-demo` (with an optional `--lid-demo-duration <s>`, 1…20) and works for a real lid too.
- **Owner capture script:** `scripts/lid-perf.sh` runs the installed app with `--lid-perf` for 10 s while the user moves the lid, then prints the summary. It replaces the scratch `stutter-perf-capture.sh`.

- [ ] **Step 1:** Implement `--lid-perf` and the script.
- [ ] **Step 2: Acceptance.**
  - Install with `scripts/install.sh --from-source` (R3).
  - For each mode, run `--lid-demo duo --lid-demo-duration 10 --lid-perf`, then the same for ghost, warp, matrixRain and shatter.
  - Every run: velCV < 0.15, stalls ≤ 1 % of frames, mainBlockedPct < 5, gpuMs p95 ≤ 4.
  - Record the table in the report and the README.
  - Then measure idle CPU with lid effects ON and the lid still: ≤ 0.5 % above paused, as before.
- [ ] **Step 3:** Update the docs (including static pictures and picture options) and regenerate the screenshots (add `picture-options.png`).
- [ ] **Step 4:** Leave one copy running (/Applications, `--background`, lid effects ON).
- [ ] **Step 5:** Commit: `docs: v0.2.0 smooth lid effects, 16 effects`.

### Task 9: Owner hands-on check, then publish v0.2.0

- [ ] **Step 1:** Ask the owner to try each mode with a few effects. Have them run `scripts/lid-perf.sh` once while closing the lid slowly, and paste the summary.
- [ ] **Step 2:** If the real-lid velCV is ≥ 0.15, tune the estimator constants (Task 1 model), re-measure, and repeat.
- [ ] **Step 3:** After the owner's OK:
  - merge into `main`;
  - `gh auth switch -u Soumen-Developer`, push, then tag and push `v0.2.0`;
  - watch the Release run;
  - install with the README one-liner, and check that the version is 0.2.0 and the Authority is "Tesseract Self-Signed";
  - switch `gh` back to the previously active account.
