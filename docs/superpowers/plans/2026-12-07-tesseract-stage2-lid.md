# Tesseract Stage 2 (Lid Effects) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship Tesseract v0.2.0 with lid effects. As the MacBook lid closes, the desktop reacts. There are two modes, chosen in Settings:
- **Wallpaper-only:** no permission needed; only the wallpaper reacts.
- **Full-desktop:** needs Screen Recording.

**Architecture:**
- **TesseractCore** gets the pure, unit-tested lid logic:
  - angle decoding and the progress curve
  - stillness and clearing
  - polling-rate policy
  - preset transforms
  - settings
- **New `Lid` target:** owns the HID sensor, a `@MainActor LidController`, and the full-desktop overlay (ScreenCaptureKit plus Metal).
- **`Wallpaper` target:** learns to apply a lid transform to the built-in screen's window.
- **`AppState`** bridges `Lid` and `Wallpaper`. `Lid` never imports `Wallpaper`.

**Tech Stack:**
- IOKit HID
- Core Animation (`CATransform3D`, mask and filter layers)
- ScreenCaptureKit
- Metal, with the shader compiled at runtime from a Swift string, plus MetalPerformanceShaders for blur
- SwiftUI, XCTest

**Spec:** `docs/superpowers/specs/2026-12-07-tesseract-design.md` (Lid effects section, plus the Resource budget "Lid not moving" row). Stage 1 code is on `main` at v0.1.0.

## Global Constraints

- **macOS floor and architectures:** macOS 13. Anything newer goes behind `if #available`. Universal arm64 + x86_64. Swift 5 language mode. Build with no warnings.
- **Sensor:** HID usage page `0x20`, usage `0x8A`, feature report ID `1`. The angle is a two-byte little-endian value in `bytes[1...2]`, valid 0…180°. Credit Sam Henri Gold's LidAngleSensor (Apache-2.0) in `ATTRIBUTION.md`.
- **Polling:** **4 Hz while the angle is stable**. **60 Hz once it changes by more than 1°**, dropping back to 4 Hz after **1.5 s** without a >1° change. **No polling at all when lid effects are off.**
- **Threshold:** default **100°**, adjustable **60–140°**. Progress uses a smoothstep from the threshold down to **5°**.
- **Clearing:**
  - The screen clears when the lid holds still for **2 s** (adjustable **1–5 s**).
  - Stillness uses a **2°** hysteresis anchor, so slow motion builds up and doesn't count as stillness.
  - A gap of more than 1 s between readings resets stillness.
- **Behaviour:** the effect follows the angle continuously below the threshold and reverses as the lid reopens. After clearing, the screen stays clear until the lid moves again.
- **Wallpaper-only mode** (default):
  - Presets **Duo, Fade, Tilt, Iris**. No permission needed.
  - Affects only the **built-in** screen's wallpaper window.
  - Lid movement overrides the wallpaper pause rules.
  - If the live wallpaper is off or has no video, a snapshot of the system wallpaper (`NSWorkspace.desktopImageURL(for:)`) is shown on the built-in screen **only while the lid is moving**.
- **Full-desktop mode:**
  - Presets **Duo, Fade, Iris**.
  - ScreenCaptureKit stream of the **built-in display only**, excluding Tesseract's own app.
  - The stream starts only while the lid is moving below the threshold and stops once the lid is clear.
  - The overlay keeps the last frame while clearing, then is removed.
  - Screen Recording is requested **only when this mode is switched on**. Without permission, the effective mode falls back to wallpaper-only and the UI says so.
- **Resource budget:**
  - Lid not moving: no ScreenCaptureKit stream and no Metal drawing.
  - Lid effects enabled and the lid still: ≤ 0.5 % CPU over the stage 1 idle figure.
  - No timers when lid effects are off.
- **Sensor missing** (Intel, M1 Air, 13" M1/M2 Pro, clamshell): the Lid Effects settings show a short explanation instead of the controls, the menu item is hidden, and nothing polls.
- **Settings defaults:** `LidSettings` decodes field by field, like stage 1 (`(try? c.decodeIfPresent) ?? default`), with ranges clamped. Default `enabled = false`, so existing users aren't surprised. Onboarding offers the toggle, **pre-switched on** when the sensor is present.
- **Credits:** the shader and effects are written fresh, with Mac Duo (MIT) as the reference. Credit it in `ATTRIBUTION.md`, with no copied code.
- **Commits:** no Claude or AI attribution lines. Use the owner's git identity.
- **Release:** version `0.2.0`, released by pushing the tag `v0.2.0`. `gh` is switched to `Soumen-Developer` only for the push/tag step, then switched back to the previously active account.

## Review Focus

1. **The sensor stops reporting mid-session** (sleep, a lid fully closed into clamshell, a driver hiccup). Expected: the effect drops to clear, polling slows, no crash, no stuck overlay. Tested in Task 2 (`testNilReadingClears`, `testGapResetsStillness`) and Task 5 (`end()` on `screensDidSleep`).
2. **Slow, steady closing at about 1°/s.** Expected: the effect keeps following and does not clear mid-motion. Tested in Task 1 (`testSlowMotionAccumulates`).
3. **Screen Recording is denied or revoked while full-desktop mode is selected.** Expected: it falls back to wallpaper-only with an inline explanation, no repeated prompts, no crash. Tested in Task 2 (`LidModeResolver` tests); the UI is in Task 6.
4. **Clamshell with an external monitor** (no built-in screen). Expected: no effect anywhere, external screens untouched. Tested in Task 2 (`testNoBuiltInScreenMeansNoTarget`).
5. **The threshold slider moves while the effect is showing.** Expected: progress is recomputed on the next reading, with no jump past 1 and no stuck overlay. Tested in Task 2 (`testProgressClampedForAnyThreshold`).

---

## File Structure

```
Sources/TesseractCore/Lid/
  LidMath.swift            decodeReport, progress(angle:threshold:), smooth(current:target:dt:)
  LidStillness.swift       dwell + 2° hysteresis
  LidPollingPolicy.swift   0 / 4 / 60 Hz decision
  LidPresets.swift         LidMode, WallpaperLidPreset, DesktopLidPreset, LidTransform, DesktopFoldUniforms
  LidEngine.swift          LidFrame + engine combining progress and stillness; LidModeResolver; LidTargets
Sources/TesseractCore/Settings.swift   + LidSettings, TesseractSettings.lid
Sources/Lid/
  LidSensor.swift          IOKit HID reader on its own queue
  LidController.swift      @MainActor orchestration: polling, engine, 60 Hz animation tick only while needed, demo sweep
  DesktopCapture.swift     ScreenCaptureKit stream of the built-in display, excluding own app
  FoldOverlayWindow.swift  borderless overlay above everything, ignores mouse
  FoldRenderer.swift       MTKView drawing; MPS blur
  FoldShader.swift         Metal source string (duo, fade, iris)
Sources/Wallpaper/
  WallpaperWindow.swift    + applyLid(_:), image-content initializer
  WallpaperController.swift + setLid(_ state: WallpaperLidState?)
Sources/TesseractApp/
  AppState.swift           + lid wiring and Screen Recording permission flow
  AppDelegate.swift        + "Lid Effects On/Off" menu item, launch args --lid-diagnostics, --lid-demo
  UI/LidPage.swift         new settings page
  UI/SettingsWindow.swift  + sidebar entry, screenshot page
  UI/OnboardingView.swift  + lid toggle on step 3
Tests/TesseractCoreTests/
  LidMathTests.swift  LidStillnessTests.swift  LidPollingPolicyTests.swift  LidPresetsTests.swift  LidEngineTests.swift
  SettingsTests.swift (+ lid cases)
```

---

### Task 1: Lid math, stillness, polling policy (Core, pure)

**Files:**
- Create: `Sources/TesseractCore/Lid/LidMath.swift`, `LidStillness.swift`, `LidPollingPolicy.swift`
- Test: `Tests/TesseractCoreTests/LidMathTests.swift`, `LidStillnessTests.swift`, `LidPollingPolicyTests.swift`

**Interfaces:**
- Produces:
  - `public enum LidMath`
    - `static func decodeReport(_ bytes: [UInt8]) -> Double?`: needs at least 3 bytes with `bytes[0] == 1`. The angle is `bytes[1] | bytes[2] << 8`, valid 0…180; anything else returns nil.
    - `static func progress(angle: Double, threshold: Double) -> Double`: clamp `threshold` to 60…140, compute `t = clamp((threshold − angle) / (threshold − 5), 0, 1)`, return `t*t*(3−2t)`. Non-finite input returns 0.
    - `static func smooth(current: Double, target: Double, dt: Double) -> Double`: exponential approach with time constant 0.045 s; snaps when within 0.0001. Non-finite input returns 0.
  - `public struct LidStillness`
    - `isStill: Bool`
    - `mutating func observe(angle: Double?, at now: TimeInterval, delay: TimeInterval) -> Bool`:
      - The delay is clamped to 1…5.
      - The anchor moves only on a change of 2° or more.
      - A nil or out-of-range angle resets it. So does time going backwards or a gap of more than 1 s.
  - `public struct LidPollingPolicy`
    - `mutating func rate(angle: Double?, at now: TimeInterval, enabled: Bool) -> Int`:
      - Returns 0 when disabled. Returns 4 when stable.
      - Returns 60 from the reading where |angle − last reference| > 1°, until 1.5 s pass with no >1° change.
      - A nil angle gives 4 when enabled.

- [ ] **Step 1: Write the failing tests.**
  - `LidMathTests`:
    - `testDecodeValid()`: `[1, 0x6E, 0x00]` gives 110.
    - `testDecodeRejects()`: `[2,10,0]`, `[1,0xB5,0]` (181) and `[1,5]` all give nil.
    - `testProgressEndpoints()`: (120, threshold 100) gives 0; (100,100) gives 0; (5,100) gives 1; (50,100) is within 0.001 of the smoothstep of 50/95.
    - `testThresholdClamped()`: `progress(angle: 50, threshold: 200) == progress(angle: 50, threshold: 140)`.
    - `testSmoothApproachesAndSnaps()`: from 0 toward 1 with dt 0.045, the result is within 0.01 of 1 − e⁻¹. Repeated steps reach exactly 1.
  - `LidStillnessTests`:
    - `testBecomesStillAfterDelay()`: 50° readings every 0.1 s for 2.1 s with delay 2 give `isStill`.
    - `testSlowMotionAccumulates()`: 1° per 0.5 s for 6 s is never still.
    - `testGapResets()`: a 1.2 s gap means not still afterwards until the full delay passes again.
    - `testDelayClamped()`: delay 10 behaves like 5.
  - `LidPollingPolicyTests`:
    - `testDisabledIsZero()`
    - `testStableIsFour()`
    - `testMoveIsSixty()`: a 2° jump gives 60.
    - `testDropsBackAfter1500ms()`: 60 at t+1.4 s with no change; 4 at t+1.6 s.
    - `testSubDegreeJitterStaysFour()`
- [ ] **Step 2:** Run `swift test --filter 'LidMathTests|LidStillnessTests|LidPollingPolicyTests'`. Expected: compile failure.
- [ ] **Step 3:** Implement the three types as specified.
- [ ] **Step 4:** Run the same command. Expected: PASS. Then the full `swift test` is green.
- [ ] **Step 5:** Commit: `feat(core): lid angle math, stillness and polling policy`.

### Task 2: Presets, transforms, engine, settings (Core, pure)

**Files:**
- Create: `Sources/TesseractCore/Lid/LidPresets.swift`, `LidEngine.swift`
- Modify: `Sources/TesseractCore/Settings.swift`
- Test: `LidPresetsTests.swift`, `LidEngineTests.swift`, `SettingsTests.swift`

**Interfaces:**
- Consumes: Task 1 types.
- Produces:
  - **Enums** (each `public enum …: String, Codable, CaseIterable`, with `title` and `symbol`):
    - `LidMode`: `.wallpaperOnly`, `.fullDesktop`
    - `WallpaperLidPreset`: `.duo`, `.fade`, `.tilt`, `.iris`
    - `DesktopLidPreset`: `.duo`, `.fade`, `.iris`
  - **`public struct LidTransform: Equatable`**
    - Fields: `rotationXDegrees: Double`, `scale: Double`, `opacity: Double`, `blurRadius: Double`, `irisFraction: Double` (1 = fully open).
    - `static let identity`: (0, 1, 1, 0, 1).
    - `static func make(_ preset: WallpaperLidPreset, progress: Double, blur: Bool) -> LidTransform`. Progress is clamped 0…1, and blur is zeroed when `blur == false`.

      | Preset | rotationX | scale | opacity | blurRadius | irisFraction |
      |---|---|---|---|---|---|
      | duo | −60·p | 1+0.15·p | 1−0.6·p | 12·p | 1 |
      | fade | 0 | 1 | 1−p | 0 | 1 |
      | tilt | −75·p | 1 | 1−0.3·p | 6·p | 1 |
      | iris | 0 | 1 | 1 | 0 | 1−p |

  - **`public struct DesktopFoldUniforms: Equatable`**
    - Fields: `effect: UInt32` (duo=0, fade=1, iris=2; never renumber), `progress: Float`, `blur: Float`.
    - `static func make(_ preset: DesktopLidPreset, progress: Double, blur: Bool) -> DesktopFoldUniforms`. `blur` is 1 when on, else 0.
  - **`public struct LidSettings: Codable, Equatable`**

    | Field | Default |
    |---|---|
    | `enabled` | `false` |
    | `mode` | `.wallpaperOnly` |
    | `wallpaperPreset` | `.duo` |
    | `desktopPreset` | `.duo` |
    | `thresholdDegrees` | `100`, clamped 60…140 |
    | `clearSeconds` | `2`, clamped 1…5 |
    | `blur` | `true` |

    - It decodes field by field.
  - **`TesseractSettings`** gains `public var lid = LidSettings()`, decoded tolerantly.
  - **`public struct LidFrame: Equatable { var target: Double; var isMoving: Bool; var isCleared: Bool }`**
  - **`public struct LidEngine`**
    - `mutating func observe(angle: Double?, at now: TimeInterval, settings: LidSettings) -> LidFrame`
    - A nil angle resets the engine and gives `(0, false, false)`.
    - Otherwise it feeds `LidStillness` with `clearSeconds`. When still, it returns `target 0, isCleared true, isMoving false`. Otherwise it returns `target = LidMath.progress(angle, thresholdDegrees), isMoving true, isCleared false`.
  - **`public enum LidModeResolver`**
    - `static func effectiveMode(requested: LidMode, screenCaptureAllowed: Bool) -> LidMode`. Full-desktop without permission becomes `.wallpaperOnly`.
  - **`public enum LidTargets`**
    - `static func builtInKey(_ screens: [(key: String, isBuiltIn: Bool)]) -> String?`. Returns the first built-in screen's key, or nil.

- [ ] **Step 1: Write the failing tests.**
  - `LidPresetsTests`:
    - `testIdentityAtZero()`: every wallpaper preset at p=0 gives `.identity`.
    - `testDuoAtOne()`: gives (−60, 1.15, 0.4, 12, 1).
    - `testFadeTiltIrisAtOne()`: matches the table.
    - `testBlurOffZeroesBlur()`
    - `testProgressClamped()`: p=2 equals p=1.
    - `testDesktopUniformsIndices()`: duo 0, fade 1, iris 2.
  - `LidEngineTests`:
    - `testOpenLidIsClearTarget()`: 120° gives target 0.
    - `testClosingRaisesTarget()`: 50° with threshold 100 gives the same value as `LidMath.progress(50,100)`.
    - `testHoldClears()`: 50° every 0.1 s for 2.1 s gives `isCleared`.
    - `testMoveAfterClearResumes()`: a 3° change gives `!isCleared` and a target above 0.
    - `testNilReadingClears()`
    - `testGapResetsStillness()`
    - `testProgressClampedForAnyThreshold()`: changing the threshold from 100 to 140 mid-stream gives a target in 0…1.
  - `LidModeResolverTests` (in `LidEngineTests.swift`): all four combinations.
  - `testNoBuiltInScreenMeansNoTarget()`: `builtInKey([("ext", false)]) == nil`.
  - `SettingsTests`:
    - `testLidDefaults()`
    - `testLidClampAndTolerance()`: `{"lid":{"thresholdDegrees":300,"clearSeconds":0,"mode":"warp"}}` gives 140, 1, `.wallpaperOnly`.
- [ ] **Step 2:** Run `swift test --filter 'LidPresetsTests|LidEngineTests|SettingsTests'`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run it again. Expected: PASS. The full suite is green.
- [ ] **Step 5:** Commit: `feat(core): lid presets, engine, settings`.

### Task 3: Lid target, HID sensor, controller, diagnostics

**Files:**
- Modify: `Package.swift` adds `.target(name: "Lid", dependencies: ["TesseractCore"], swiftSettings: v5)`. `TesseractApp` depends on it.
- Create: `Sources/Lid/LidSensor.swift`, `Sources/Lid/LidController.swift`
- Modify: `Sources/TesseractApp/AppDelegate.swift` adds the `--lid-diagnostics` launch argument.

**Interfaces:**
- Consumes: `LidMath`, `LidPollingPolicy`, `LidEngine`, `LidSettings`, `LidModeResolver`.
- Produces:
  - **`public final class LidSensor`**
    - `static func isAvailable() -> Bool`: opens the matching device once, reads one report, then closes it. The result is cached.
    - `var onReading: ((Double?) -> Void)?`: delivered on main.
    - `func start(hz: Int)`, `func setRate(_ hz: Int)`, `func stop()`.
    - Reads happen on a private serial queue with a `DispatchSourceTimer`. After 15 consecutive failures it delivers nil once.
    - `stop()` closes the device and manager.
  - **`public struct LidOutput: Equatable { var progress: Double; var mode: LidMode; var active: Bool }`**. `active` is true while progress > 0 or the lid is moving below the threshold.
  - **`@MainActor public final class LidController`**
    - `init()`
    - `var isSensorAvailable: Bool`
    - `var onOutput: ((LidOutput) -> Void)?`
    - `func apply(_ settings: LidSettings, screenCaptureAllowed: Bool)`
    - `func stop()`
    - `func runDemo(duration: TimeInterval = 3)`: a simulated sweep 120° → 20° → 120° that ignores the sensor and the enabled flag.
    - **Behaviour:**
      - Each reading goes through `LidPollingPolicy`, which sets the sensor rate, and `LidEngine`, which sets the target.
      - A **60 Hz main-thread animation timer runs only while `progress != target` or `frame.isMoving && target > 0`**. Each tick applies `LidMath.smooth` and emits `onOutput`.
      - The timer stops when progress equals the target and nothing is moving.
      - Disabled means the sensor is stopped, no timers run, and one final `onOutput(progress 0, active false)` is emitted.
  - **`--lid-diagnostics`** (handled before `AppState.start`):
    - Prints `angle=…° rate=…Hz target=… progress=…` lines, from a controller with `enabled = true`, for 10 s, then quits.
    - If the sensor is missing, it prints `lid sensor: not available` and exits 0.

- [ ] **Step 1:** Add the target and both files.
- [ ] **Step 2:** Run `swift build`. Expected: no warnings.
- [ ] **Step 3:** Run `.build/debug/Tesseract --lid-diagnostics` on this Mac (MacBook Air M3) while moving the lid slightly. Expected:
  - real angles appear;
  - the rate switches to 60 Hz while moving and back to 4 Hz;
  - the target goes above 0 below 100°.

  Paste the output into the report. An agent can't move the lid, so here a real, steady angle plus `rate=4Hz` counts as a pass. The owner verifies real motion in Task 7.
- [ ] **Step 4:** Commit: `feat(lid): HID lid sensor, controller with adaptive polling, diagnostics`.

### Task 4: Wallpaper-only effect

**Files:**
- Modify: `Sources/Wallpaper/WallpaperWindow.swift`, `Sources/Wallpaper/WallpaperController.swift`
- Modify: `Sources/TesseractApp/AppDelegate.swift`, `AppState.swift` (wiring plus the `--lid-demo` argument)

**Interfaces:**
- Consumes: `LidTransform`, `WallpaperLidPreset`, `LidTargets`, and `LidController.onOutput` / `runDemo`.
- Produces:
  - **`public struct WallpaperLidState: Equatable { var progress: Double; var preset: WallpaperLidPreset; var blur: Bool }`** (in Wallpaper).
  - **`WallpaperController.setLid(_ state: WallpaperLidState?)`**
    - **Target:** the built-in screen (`CGDisplayIsBuiltin`) only.
    - **non-nil:**
      - Marks the lid as active, which overrides the automatic pause rules in `evaluatePlayback`. An explicit user pause is still respected; the spec's "pause rules" are the automatic ones.
      - Ensures the built-in screen has a window. If none exists (wallpaper off or no video), it creates a snapshot window from `NSWorkspace.shared.desktopImageURL(for:)`.
      - Applies `LidTransform.make(preset, progress, blur)` to that window.
    - **nil:** restores the identity transform, removes any snapshot window, and re-evaluates playback.
  - **`WallpaperWindow.applyLid(_ t: LidTransform)`**
    - The content layer gets `anchorPoint` (0.5, 0) at the bottom hinge and `sublayerTransform` with perspective `m34 = −1/1200`.
    - The content layer's `transform` is `rotate(rotationX°, x-axis) · scale(scale)`, and its `opacity` comes from the transform.
    - **Blur:** a `CIGaussianBlur` in `layer.filters`, present only while `blurRadius > 0`; the filters are set to nil at 0.
    - **Iris:** a `CAShapeLayer` mask, a circle centred at (0.5 w, 0.4 h) with radius `irisFraction × hypot(w,h)/2`; the mask is removed at 1.
    - All changes go inside `CATransaction` with implicit animations disabled.
    - Identity removes every filter and mask, so there is zero GPU cost at rest.
  - **`WallpaperWindow(screen:image:)`**: an image-content variant for the snapshot.
  - **AppState:** `lid.onOutput` → `wallpaper.setLid(output.active && output.mode == .wallpaperOnly ? WallpaperLidState(...) : nil)`.
  - **`--lid-demo [preset]`:** after the normal start, forces wallpaper-only with the given preset (default duo) and calls `runDemo()`. It does not change saved settings.
    - When the demo first crosses progress 0.5 and 1.0, and once more after it returns to 0, it logs `lid-demo p=<p> rotX=<°> scale=<s> opacity=<o> blur=<r> iris=<f> filters=<n> mask=<bool>` with `NSLog`. These values are read back from the built-in window's layer.

- [ ] **Step 1:** Implement.
- [ ] **Step 2:** Run `swift build` (no warnings) and `swift test` (green).
- [ ] **Step 3:** Run `open -a "$PWD/.build/debug/Tesseract" --args --lid-demo duo`, or the built bundle via `scripts/build.sh` and `open -a dist/Tesseract.app --args --lid-demo duo`. Read the `lid-demo` lines with `log show --last 1m --predicate 'eventMessage BEGINSWITH "lid-demo"'`. Expected: the p=1.0 line matches the Task 2 table for the preset, and the final line shows the identity transform, `filters=0` and `mask=false`.
- [ ] **Step 4:** Commit: `feat(wallpaper): wallpaper-only lid effects (duo, fade, tilt, iris)`.

### Task 5: Full-desktop effect

**Files:**
- Create: `Sources/Lid/DesktopCapture.swift`, `FoldOverlayWindow.swift`, `FoldRenderer.swift`, `FoldShader.swift`
- Modify: `Sources/Lid/LidController.swift`

**Interfaces:**
- Consumes: `DesktopFoldUniforms`, `DesktopLidPreset`, `LidOutput`.
- Produces:
  - **`@MainActor final class DesktopFoldOverlay`** (internal to Lid), driven by `LidController` when the effective mode is `.fullDesktop`:
    - `func begin(preset: DesktopLidPreset, blur: Bool) async throws`
    - `func update(progress: Double)`
    - `func end()`
  - **`begin`:**
    - Finds the built-in `SCDisplay`.
    - Starts an `SCStream` using `SCContentFilter(display:excludingApplications:[own app]…)`, half-resolution, BGRA, `minimumFrameInterval` 1/60, `queueDepth` 3, no cursor, no audio.
    - Shows a `FoldOverlayWindow`: borderless, level `.screenSaver`, `ignoresMouseEvents`, `collectionBehavior [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]`, frame = built-in screen.
    - Hosts an `MTKView` with `isPaused = true` and `enableSetNeedsDisplay = true`. The view redraws only on `update` or on a new frame.
  - **`update`:** sets the uniforms and requests a redraw.
  - **`end`:**
    - Stops the stream.
    - Animates progress to 0 using the last frame, then orders the window out and releases the textures.
    - Is also called on `NSWorkspace.screensDidSleepNotification` and when the lid settings are disabled.
  - **`FoldShader.source`** (a Swift string, compiled once and lazily with `device.makeLibrary(source:options:)`): a full-screen triangle sampling the captured texture.
    - **duo (0):** a bottom-anchored expansion. UV is scaled toward the hinge by `1 + 0.25p`, with darkening `1 − 0.5p`.
    - **fade (1):** mix toward black by `p`.
    - **iris (2):** a circle mask at (0.5, 0.4) with radius `(1−p)` × half the diagonal, and a 1.5 px soft edge.
    - **Blur:** an `MPSImageGaussianBlur` with sigma `8·p` is applied to the source first when `blur == 1` and `p > 0.01`.
  - **Permission:** `LidController.apply` uses `LidModeResolver` with the `screenCaptureAllowed` passed in, which AppState fills from `CGPreflightScreenCaptureAccess()`. A `begin` that throws, for example after permission was revoked, logs once, falls back to wallpaper-only output for that session, and calls back `onCaptureFailure`.
  - **`LidController.onCaptureFailure: ((String) -> Void)?`**

- [ ] **Step 1:** Implement.
- [ ] **Step 2:** Run `swift build` (no warnings) and `swift test` (green).
- [ ] **Step 3:** Run `--lid-demo` with `--lid-demo-mode desktop` (add this argument). If `CGPreflightScreenCaptureAccess()` is false, verify the fallback path: wallpaper-only demo runs, and the `onCaptureFailure` message is logged. Report that the owner must grant Screen Recording to see the full-desktop path, and do NOT call `CGRequestScreenCaptureAccess()` from the agent run. If permission is present, verify:
  - the overlay window appears at level `.screenSaver` during the demo;
  - after the demo no Tesseract window above level 0 remains;
  - no SCStream is running (no `com.apple.screencapturekit` indicator in the logs after `end`).
- [ ] **Step 4:** Commit: `feat(lid): full-desktop fold overlay with ScreenCaptureKit and Metal`.

### Task 6: Settings page, menu, onboarding

**Files:**
- Create: `Sources/TesseractApp/UI/LidPage.swift`
- Modify: `UI/SettingsWindow.swift` (sidebar "Lid Effects" with symbol `macbook`, between Wallpaper and Advanced; screenshot page `lid`), `UI/OnboardingView.swift`, `AppDelegate.swift`, `AppState.swift`

**Interfaces:**
- Consumes: `LidSettings`, `LidController.isSensorAvailable`, `onCaptureFailure`, `LidModeResolver`.
- Produces:
  - **`LidPage`.** The header: symbol `macbook`, title "Lid Effects", and the sentence "Your desktop reacts as you close your MacBook's lid." Then:
    - **No sensor:** a glass card explaining "This Mac doesn't have the lid-angle sensor lid effects need. They work on most recent Apple-silicon MacBooks." Nothing else is shown.
    - **Main switch** "Lid effects", bound to `settings.lid.enabled`.
    - **Mode picker** with two big cards:
      - "Wallpaper only — no permission needed"
      - "Whole desktop — needs Screen Recording"

      Choosing Whole desktop calls `AppState.requestScreenCapture()`. It calls `CGRequestScreenCaptureAccess()` only on that explicit choice; if access is still false afterwards, it shows an inline banner with the System Settings path, "Privacy & Security → Screen Recording", and keeps `mode = .fullDesktop` so it takes effect once allowed. The page shows "Using wallpaper only until Screen Recording is allowed." whenever the effective mode differs.
    - **Preset grid** for the current mode (each preset with its title, symbol and a one-line summary) and a **"Try it" button** that calls `lid.runDemo()`.
    - **Sliders:** "Starts at" 60–140° in steps of 5 (default 100), and "Clear after holding still" 1–5 s in steps of 0.5 (default 2). Both write on release.
    - **Toggle** "Soft blur".
  - **Menu:** "Lid Effects On/Off" sits after Next Wallpaper. It is hidden when there's no sensor, and its title reflects the current state.
  - **Onboarding step 3:**
    - Adds a "Lid effects" toggle with the subtitle "Your wallpaper reacts as you close the lid". It's pre-on when the sensor is available, and absent otherwise.
    - The stage 1 note becomes "The notch island arrives in the next update."
  - **AppState:**
    - `lid.apply(settings.lid, screenCaptureAllowed: CGPreflightScreenCaptureAccess())` runs in `start()` and on every `settings.lid` change.
    - The preflight is re-checked on `NSApplication.didBecomeActiveNotification`.
    - `onCaptureFailure` goes to `lastError`.
  - **Screenshots:** `--render-screenshots` also writes `lid.png`, rendered with the sensor treated as present, so the page shows its controls.

- [ ] **Step 1:** Implement the page, menu, onboarding and wiring.
- [ ] **Step 2:** Run `swift build` (no warnings) and `swift test` (green).
- [ ] **Step 3:** Run `.build/debug/Tesseract --render-screenshots /private/tmp/claude-501/s/691324673326/scratchpad/shots2` and view `lid.png` and `onboarding.png`. Iterate on spacing and copy until they're clear to a beginner.
- [ ] **Step 4:** Commit: `feat(ui): lid effects page, menu toggle, onboarding option`.

### Task 7: Docs, version, end-to-end and resource check

**Files:**
- Modify: `README.md` (the Lid effects feature moves from "coming soon" to available; how to use it; Screen Recording explained in plain words; sensor compatibility wording), `CHANGELOG.md` (`## [0.2.0] - <date>`), `AGENTS.md` (Lid module, `--lid-diagnostics`, `--lid-demo`, `--lid-demo-mode`), `ATTRIBUTION.md` (Mac Duo and LidAngleSensor are now used as references for shipped code; still no copied code), `scripts/build.sh` (default version 0.2.0), `docs/assets/screenshots/*` (regenerated, JPEG q85, plus `lid.jpg`).

- [ ] **Step 1:** Update the docs and the version. Regenerate the screenshots, converting them with the `sips` loop in AGENTS.md.
- [ ] **Step 2:** Run `scripts/install.sh --from-source`, then the resource check:
  - Lid effects ON, lid still: `top -l 6 -s 2 -pid <pid> -stats cpu,mem` shows ≤ 0.5 % CPU above the paused baseline.
  - `--lid-diagnostics` shows `rate=4Hz` while still.
  - Lid effects OFF: no `LidSensor` timer, confirmed by diagnostics showing the controller stopped, or by a `sample <pid> 3` call graph with no HID read frames.
  - Record the numbers in the README.
- [ ] **Step 3:** Leave Tesseract running with Settings open on the Lid Effects page, so the owner can try a real lid close. Report the exact steps for the owner.
- [ ] **Step 4:** Commit: `docs: v0.2.0 lid effects`.

### Task 8: Publish v0.2.0 (after the final whole-branch review)

- [ ] **Step 1:** Merge into `main` and push. Use `gh auth switch -u Soumen-Developer`, then check that `gh api user --jq .login` prints `Soumen-Developer`.
- [ ] **Step 2:** Run `git tag -a v0.2.0 -m "Tesseract 0.2.0 — lid effects" && git push origin v0.2.0`. Then watch the Release run with `gh run watch <id> --exit-status`. Expected: success, with assets `Tesseract.zip` and `Tesseract-0.2.0.zip`.
- [ ] **Step 3:** Install with the README one-liner. Expected: `/Applications/Tesseract.app` reports version 0.2.0 and `Authority=Tesseract Self-Signed`, and it is running.
- [ ] **Step 4:** Switch `gh` back to the previously active account.
