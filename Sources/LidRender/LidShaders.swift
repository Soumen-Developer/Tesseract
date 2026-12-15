// The Duo effect (`lid_duo`), the blur-pyramid sampler (`lid_sample`) and the pyramid downsample
// kernel (`lid_downsample`) below are ported from Mac Duo's `Sources/MacDuo/Shader.swift`: the
// default (Duo) branch of `foldEffectPixel`, `foldSample` and `foldDownsample`. Ghost, Roll,
// Shutter and Flex (`lid_ghost`, `lid_roll`, `lid_shutter`, `lid_flex`) and the seam onset are
// ported from the same file; their changes are listed in the comment above them in the source.
// Changes for Tesseract: renamed; Duo's Perspective is fixed at 0.5 and its Shadow at 1 (the
// owner's spec: `mix(0.30, 0.66, 0.5)` and shade `1 - 0.12 p^2 height`); the defocus comes from
// the host (Mac Duo's separate curve, `LidVisualState` in TesseractCore) and, when the host gives
// none (a negative uniform), falls back to `pow(p, 0.7)` as in Mac Duo; `lid_sample` also handles a pyramid whose level 0 is smaller
// than the source (Tesseract downscales to at most 1600 px first), blending from the sharp source
// into level 0; the uniforms are Tesseract's `LidUniforms`. The rest of this file (the vertex
// stage, the helpers, the transparent fade-in in `lid_fragment` and every other effect) is
// Tesseract's own.
//
// MIT License
//
// Copyright (c) 2026 Mac Duo contributors
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import Foundation

/// The Metal source of every lid effect, compiled once at run time
/// (`device.makeLibrary(source:options:)`), then specialised per effect with the function
/// constant `effectIndex` (`LidEffect.rawValue`), so each pipeline contains one effect only.
///
/// Conventions:
/// - One full-screen triangle; `uv` has a top-left origin, so `height = 1 - uv.y` is the distance
///   from the hinge (the bottom edge).
/// - `texture(0)` is the source frame, `texture(1)` the blur pyramid:
///   a mipmapped copy downscaled to at most `LidRenderer.maxPyramidDimension` px, or the source
///   itself when the effect needs no blur.
/// - The output is premultiplied colour with alpha `smoothstep(0, 0.05, p)`: fully transparent at
///   p = 0, so whatever lies under the surface (the real desktop, for the Whole-desktop overlay)
///   shows through, and the effect fades in over the first 5 % of progress. A small nudge past
///   the start never swaps the crisp Retina desktop for the half-resolution, sRGB capture, and the
///   last moments of a clear hand back to the real desktop. Each effect itself draws opaque.
///   The fade's start is the uniform `fadeStart` (the ramp is `[fadeStart, fadeStart + 0.05]`):
///   0, unless a session's first picture came late, when `LidSurface` starts it at that frame's
///   progress so the effect still fades in from alpha 0.
/// - `lid_fit` turns and scales a source picture (display transform, non-square pixels) into the
///   surface's canvas before the effect reads it (`LidSourceFitter`).
/// - Colour math happens on the gamma-encoded values (bgra8Unorm, sRGB layer), as Mac Duo does.
///
/// Effects (index → function): 0 duo (`lid_duo`, the Mac Duo port), 1 fade, 2 iris, 3 tilt,
/// 4 warp, 5 hologram, 6 blinds, 7 event horizon, 8 tesseract fold (its wireframe comes from
/// `LidTesseract`, `buffer(1)`), 9 glass plane, and the Mac Duo ports 16 ghost (`lid_ghost`,
/// which also reads the tilt and reference angle), 17 roll, 18 shutter, 19 flex, and 10 matrix
/// rain, 11 pixel dissolve (its block table in `buffer(2)`, `LidDissolve`), 12 melt, 13 ripple,
/// 15 curtain; an unknown index draws fade. 14 shatter has its own vertex and fragment stages
/// (`lid_shatter_vertex`, `lid_shatter_fragment`) and draws its shards as triangles. Every effect
/// is the source itself at p = 0 and depends only on the uniforms.
public enum LidShaders {
    public static let vertexFunction = "lid_vertex"
    public static let fragmentFunction = "lid_fragment"
    public static let downsampleFunction = "lid_downsample"
    /// Turns and scales a source picture into the surface's canvas (`LidSourceFitter`).
    public static let fitFunction = "lid_fit"
    /// Shatter's own stages: it draws its shards as triangles (`LidShatter`), not one full-screen
    /// triangle through `lid_fragment`.
    public static let shatterVertexFunction = "lid_shatter_vertex"
    public static let shatterFragmentFunction = "lid_shatter_fragment"
    /// Fills Pixel Dissolve's per-block fall table for a frame (`LidDissolve`).
    public static let dissolveTableFunction = "lid_dissolve_table"
    /// The index of the `effectIndex` function constant.
    public static let effectIndexConstant = 0

    public static let source = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct LidUniforms {
        float progress;     // 0...1
        float blur;         // softness 0...1 (0: blur off)
        float time;         // seconds since the session began
        float defocus;      // blur strength 0...1; negative: derive it from the progress
        float2 resolution;  // output size in pixels
        float2 sourceSize;  // source size in pixels
        float fadeStart;    // the fade-in runs over [fadeStart, fadeStart + 0.05]
        float tilt;         // rotation from the resting plane, radians; negative: derive p·pi/2
        float referenceAngle; // the resting lid angle, degrees
        float perspective;  // Mac Duo's Perspective, 0...1
        float shadow;       // Mac Duo's Shadow, 0...1
    };

    constant uint effectIndex [[function_constant(0)]];

    struct LidVertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex LidVertexOut lid_vertex(uint vid [[vertex_id]]) {
        // (0,0), (2,0), (0,2): one triangle covering the whole viewport.
        float2 pos = float2(float((vid << 1) & 2), float(vid & 2));
        LidVertexOut out;
        out.position = float4(pos * 2.0f - 1.0f, 0.0f, 1.0f);
        out.uv = float2(pos.x, 1.0f - pos.y);
        return out;
    }

    // ------------------------------------------------------------ Common helpers

    static inline float lid_hash(float2 p) {
        p = fract(p * float2(123.34f, 456.21f));
        p += dot(p, p + 45.32f);
        return fract(p.x * p.y);
    }

    static inline float lid_noise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float a = lid_hash(i);
        float b = lid_hash(i + float2(1, 0));
        float c = lid_hash(i + float2(0, 1));
        float d = lid_hash(i + float2(1, 1));
        float2 w = f * f * (3.0f - 2.0f * f);
        return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
    }

    static inline float lid_luminance(float3 c) {
        return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
    }

    // How much of this output pixel (`grad` wide in picture units) lies inside the picture: 1
    // inside, 0 outside, a one-pixel ramp across the edge. A pixel whose footprint is entirely
    // inside is exactly 1, so the border rows of an untouched picture stay untouched.
    static inline float lid_inside(float2 src, float2 grad) {
        float2 width = max(grad, float2(1e-6f));
        float2 edge = clamp(src / width + 0.5f, 0.0f, 1.0f) * clamp((1.0f - src) / width + 0.5f, 0.0f, 1.0f);
        return edge.x * edge.y;
    }

    /// The source position seen at `screenUV` when the panel leans back about the hinge by
    /// `angle` radians, for a viewer 1.6 screen heights in front of the screen's mid-height.
    /// `valid` is false where the ray misses the panel's plane in front of the viewer.
    static inline float2 lid_perspective_uv(float2 screenUV, float angle, float aspect, thread bool &valid) {
        const float distance = 1.6f;
        const float eyeHeight = 0.5f;
        float height = 1.0f - screenUV.y;
        float across = (screenUV.x - 0.5f) * aspect;
        float c = cos(angle);
        float s = sin(angle);
        float denominator = distance * c - (height - eyeHeight) * s;
        valid = denominator > 1e-4f;
        float along = distance * height / max(denominator, 1e-4f);
        float x = across * (distance + along * s) / distance;
        return float2(0.5f + x / aspect, 1.0f - along);
    }

    // ------------------------------------------------------- Ported from Mac Duo (MIT)
    // See the MIT notice at the top of LidShaders.swift. Changes are listed there.

    // Separable binomial filter [1,4,6,4,1]/16, evaluated with nine
    // bilinear reads while halving both dimensions. No random or time-based taps.
    kernel void lid_downsample(texture2d<float, access::sample> source [[texture(0)]],
                               texture2d<float, access::write> target [[texture(1)]],
                               uint2 pixel [[thread_position_in_grid]]) {
        if (pixel.x >= target.get_width() || pixel.y >= target.get_height()) return;
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = (float2(pixel) + 0.5f) / float2(target.get_width(), target.get_height());
        float2 texel = 1.0f / float2(source.get_width(), source.get_height());
        const float offset[3] = {-1.2f, 0, 1.2f};
        const float weight[3] = {0.3125f, 0.375f, 0.3125f};
        float4 color = 0;
        for (uint y = 0; y < 3; y++) for (uint x = 0; x < 3; x++)
            color += source.sample(s, uv + float2(offset[x], offset[y]) * texel) * weight[x] * weight[y];
        target.write(color, pixel);
    }

    // Sigma is a fraction of image height so every display size agrees. Zero sigma reads the
    // untouched source, keeping the open image exact.
    static float3 lid_sample(texture2d<float> source, texture2d<float> pyramid,
                             sampler s, float2 uv, float sigmaUV) {
        if (!(sigmaUV > 0.0f)) return source.sample(s, uv, level(0)).rgb;
        float sigma = sigmaUV * float(source.get_height());
        // Each 2x level contributes 1.25 source-pixel variance per axis.
        float lod = 0.5f * log2(1.0f + sigma * sigma * 2.4f);
        // Tesseract: the pyramid's level 0 may sit `base` levels below the source.
        float base = max(0.0f, log2(float(source.get_height()) / float(pyramid.get_height())));
        float top = float(pyramid.get_num_mip_levels() - 1);
        if (lod >= base) return pyramid.sample(s, uv, level(min(lod - base, top))).rgb;
        float3 sharp = source.sample(s, uv, level(0)).rgb;
        float3 soft = pyramid.sample(s, uv, level(0)).rgb;
        return mix(sharp, soft, lod / max(base, 1e-4f));
    }

    // The physical lid already supplies the camera's trapezoid. Expand the
    // image around its bottom-centre hinge so icons swell and upper content
    // leaves through the top. A bounded map avoids singularities at closure.
    static float4 lid_duo(float2 screenUV, texture2d<float> source, texture2d<float> pyramid,
                          sampler s, constant LidUniforms& u, float p) {
        if (p >= 1.0f) return float4(0, 0, 0, 1);
        const float perspective = 0.5f;
        const float shadow = 1.0f;
        float height = 1.0f - screenUV.y;
        float expansion = 1.0f + p * (0.12f + mix(0.30f, 0.66f, perspective) * height);
        float2 uv = float2(0.5f + (screenUV.x - 0.5f) / expansion, 1.0f - height / expansion);

        // Sigma is measured as a fraction of image height, matching every
        // display size. The hinge stays more focused, but not pin-sharp.
        float focus = u.defocus >= 0.0f ? min(u.defocus, 1.0f) : pow(p, 0.7f);
        float spread = 0.12f + 0.88f * pow(max(height, 0.0f), 1.15f);
        float softness = clamp(u.blur, 0.0f, 1.0f);
        float sigmaUV = softness * 0.052f * focus * spread;
        float3 color = lid_sample(source, pyramid, s, uv, sigmaUV);
        // Feather in display coordinates: zooming the source beyond its borders
        // must not remove the dark surround. Side widths use height units to keep
        // the same optical width on different display aspect ratios.
        float topWidth = p * (0.075f + 0.15f * softness) + 1.5f * sigmaUV;
        float sideWidth = (p * (0.055f + 0.12f * softness) + 1.5f * sigmaUV) * u.resolution.y / u.resolution.x;
        float bottomWidth = p * (0.012f + 0.025f * softness) + 0.5f * sigmaUV;
        float mask = smoothstep(0.0f, topWidth, screenUV.y) * smoothstep(0.0f, bottomWidth, height)
                   * smoothstep(0.0f, sideWidth, screenUV.x) * smoothstep(0.0f, sideWidth, 1.0f - screenUV.x);
        float shade = 1.0f - shadow * 0.12f * p * p * height;
        float disappear = 1.0f - smoothstep(0.86f, 1.0f, p);
        return float4(color * mask * shade * disappear, 1);
    }

    // --------------------------------------- Ported from Mac Duo (MIT): Ghost, Roll, Shutter, Flex
    // `foldGhost`, `foldRoll`, `foldShutter` and `foldFlex` from Mac Duo's `Sources/MacDuo/Shader.swift`,
    // and the 4 % seam onset of its `foldEffectPixel` (`lid_seam_onset`, applied to Roll, Shutter
    // and Flex in `lid_fragment`, as Mac Duo does).
    //
    // MIT License
    //
    // Copyright (c) 2026 Mac Duo contributors
    //
    // Permission is hereby granted, free of charge, to any person obtaining a copy
    // of this software and associated documentation files (the "Software"), to deal
    // in the Software without restriction, including without limitation the rights
    // to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    // copies of the Software, and to permit persons to whom the Software is
    // furnished to do so, subject to the following conditions:
    //
    // The above copyright notice and this permission notice shall be included in all
    // copies or substantial portions of the Software.
    //
    // THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    // IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    // FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    // AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    // LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    // OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    // SOFTWARE.
    //
    // Changes for Tesseract: renamed (`lid_ghost`, `lid_roll`, `lid_shutter`, `lid_flex`); Mac Duo's
    // `Uniforms` read as `LidUniforms` (`size` is `resolution`, `blur` is the softness); `foldSample`
    // is `lid_sample` and the desktop's own reads take `level(0)`; each returns black at p >= 1 itself
    // (Mac Duo's `foldEffectPixel` does it for all); the output is premultiplied by the shared
    // fade-in in `lid_fragment`; `pow` with a constant integer exponent or a possibly negative base
    // is written out as products (undefined under fast math for a negative base), and Ghost's
    // `pow(height, 1.65)` reads `max(height, 0)`; Mac Duo's Perspective and Shadow settings come in
    // as `perspective` and `shadow` (`LidRenderer.perspective` 0.7, Ghost's own
    // `LidRenderer.ghostPerspective` 1.0, and `.shadow` 0.6, matched against Mac Duo's own
    // recordings of these effects). The maths is otherwise Mac Duo's, line by line.

    // ---------------------------------------------------------------- Ghost
    // Intersect a stationary viewer's ray through the moving panel with the
    // original desktop plane. The hinge stays fixed; panel pixels compensate
    // for tilt so the desktop appears anchored behind the physical display.
    // Fix the viewer relative to the keyboard, not to each new resting screen.
    static float4 lid_ghost(float2 uv, texture2d<float> source, texture2d<float> pyramid,
                            sampler s, constant LidUniforms& u, float p) {
        if (p >= 1.0f) return float4(0, 0, 0, 1);
        float height = 1.0f - uv.y;
        float perspective = clamp(u.perspective, 0.0f, 1.0f);
        float viewerDistance = mix(2.6f, 1.6f, perspective);
        // Shallow resting angles use an upright virtual plane: a real viewer
        // may otherwise lie behind it. This continuous fallback keeps eyeZ >= 1.6.
        float reference = clamp(u.referenceAngle, 90.0f, 140.0f) * M_PI_F / 180.0f;
        float eyeY = 1.6f * sin(reference) + viewerDistance * cos(reference);
        float eyeZ = viewerDistance * sin(reference) - 1.6f * cos(reference);
        float angle = clamp(u.tilt >= 0.0f ? u.tilt : p * M_PI_F * 0.5f, 0.0f, 85.0f * M_PI_F / 180.0f);
        float depth = height * sin(angle);
        float rayScale = eyeZ / (eyeZ - depth);
        float2 sourceUV = float2(0.5f + (uv.x - 0.5f) * rayScale,
                                 1.0f - (eyeY + (height * cos(angle) - eyeY) * rayScale));
        // Ease the first 1.7 degrees without a pixel jump from exact passthrough.
        float onset = clamp(angle / 0.03f, 0.0f, 1.0f);
        onset = onset * onset * onset * (onset * (onset * 6.0f - 15.0f) + 10.0f);
        sourceUV = mix(uv, sourceUV, onset);
        float focus = u.defocus >= 0.0f ? pow(clamp(u.defocus, 0.0f, 1.0f), 1.25f) : p * p;
        // Defocus measures distance from the hinge, while the onset remains
        // gentle for the first few degrees, independent of the resting angle.
        float separation = pow(max(height, 0.0f), 1.65f);
        float sigmaUV = clamp(u.blur, 0.0f, 1.0f) * 0.045f * focus * separation;
        // Tilt slightly minifies fine content even with user defocus off.
        sigmaUV = max(sigmaUV, 0.5f * max(0.0f, rayScale - 1.0f) / float(source.get_height()));
        float3 color = lid_sample(source, pyramid, s, sourceUV, sigmaUV);
        // Soften the exposed sides along with the content, instead of cutting
        // a sharp trapezoid out of an already blurred image. At zero tilt the
        // exact-passthrough branch retains every original edge pixel.
        float aspect = max(u.resolution.x, 1.0f) / max(u.resolution.y, 1.0f);
        float2 feather = max(float2(3.0f * sigmaUV / aspect, 3.0f * sigmaUV), fwidth(sourceUV));
        float2 border = smoothstep(-feather, feather, sourceUV)
                       * (1.0f - smoothstep(1.0f - feather, 1.0f + feather, sourceUV));
        float edgeCoverage = mix(1.0f, border.x * border.y, smoothstep(0.0f, 0.025f, angle));
        float shade = 1.0f - clamp(u.shadow, 0.0f, 1.0f) * 0.10f * focus * height;
        float disappear = 1.0f - smoothstep(0.86f, 1.0f, p);
        return float4(color * shade * edgeCoverage * disappear, 1);
    }

    // ---------------------------------------------------------------- Roll
    // The sheet stays flat from the hinge up to a tangent height that descends
    // with the angle. Above it the material wraps a cylinder whose radius grows
    // like a spiral roll, so arc length is the inverse map: one asin per pixel.
    static float4 lid_roll(float2 uv, texture2d<float> source, texture2d<float> pyramid,
                           sampler s, constant LidUniforms& u, float p) {
        if (p >= 1.0f) return float4(0, 0, 0, 1);
        float persp = clamp(u.perspective, 0.0f, 1.0f);
        float soft = clamp(u.blur, 0.0f, 1.0f);
        float shad = clamp(u.shadow, 0.0f, 1.0f);
        float h = 1.0f - uv.y;
        float thickness = 0.028f + 0.055f * persp;
        float tangent = 1.0f - p;
        float radius = sqrt(0.0001f + thickness * p / M_PI_F);
        float feather = 0.0022f + 0.004f * soft;

        // The lowest material on the roll: the loose edge stops before the
        // underside once the whole image has been taken up.
        float edgeAngle = clamp((1.0f - tangent) / max(radius, 1e-5f), M_PI_F * 0.5f, M_PI_F * 1.5f);
        float lowest = min(tangent, tangent + radius * sin(edgeAngle));

        float3 plane = source.sample(s, uv, level(0)).rgb;
        plane *= 1.0f - shad * 0.5f * exp(-max(0.0f, lowest - h) / (0.05f + 0.05f * soft));
        float3 color = plane * smoothstep(0.0f, feather, tangent - h);

        float k = clamp((h - tangent) / max(radius, 1e-5f), -1.0f, 1.0f);
        float theta = M_PI_F - asin(k);
        float arc = tangent + radius * theta;
        float facing = max(abs(cos(theta)), 0.015f);
        float sigmaUV = min(0.45f / (facing * float(source.get_height())), 0.03f)
                      + soft * 0.030f * (u.defocus >= 0.0f ? u.defocus : p) * (0.25f + 0.75f * (1.0f - facing));
        float3 rolled = lid_sample(source, pyramid, s, float2(uv.x, 1.0f - arc), sigmaUV);
        float lambert = max(0.0f, 0.548f * sin(theta) - 0.836f * cos(theta));
        // pow(lambert, 14), written out.
        float l2 = lambert * lambert, l4 = l2 * l2, l8 = l4 * l4;
        float gloss = l8 * l4 * l2;
        rolled *= mix(1.0f, 0.42f + 0.58f * lambert, 0.35f + 0.65f * shad) + gloss * (0.08f + 0.20f * shad);
        float onRoll = smoothstep(0.0f, feather, radius - abs(h - tangent))
                     * smoothstep(0.0f, feather * 2.0f + 0.5f * sigmaUV, 1.0f - arc);
        color = mix(color, rolled, onRoll);
        return float4(min(color, float3(1.0f)) * (1.0f - smoothstep(0.88f, 1.0f, p)), 1);
    }

    // ------------------------------------------------------------- Shutter
    // Four quarter-height panels, each a pure translation of its own band, so
    // pixels inside a panel stay rigid. Front to back: the first panel that
    // covers the pixel wins, which is what makes the overlapping rims visible.
    static float4 lid_shutter(float2 uv, texture2d<float> source, texture2d<float> pyramid,
                              sampler s, constant LidUniforms& u, float p) {
        if (p >= 1.0f) return float4(0, 0, 0, 1);
        float persp = clamp(u.perspective, 0.0f, 1.0f);
        float soft = clamp(u.blur, 0.0f, 1.0f);
        float shad = clamp(u.shadow, 0.0f, 1.0f);
        float h = 1.0f - uv.y;
        float aspect = max(u.resolution.x, 1.0f) / max(u.resolution.y, 1.0f);
        const float panel = 0.25f;
        float sink = panel + 0.12f * persp;
        float relief = shad * smoothstep(0.0f, 0.10f, p);
        float feather = 0.0016f + 0.004f * soft;
        float3 color = float3(0.0f);
        float covered = 0.0f;
        for (uint j = 0; j < 4; j++) {
            float drop = p * (panel * float(j) + sink);
            float row = h + drop;
            float low = panel * float(j);
            float inset = persp * 0.022f * float(j) * p / aspect;
            float cover = smoothstep(0.0f, feather, low + panel - row) * smoothstep(0.0f, feather, row - low)
                        * smoothstep(0.0f, feather, uv.x - inset) * smoothstep(0.0f, feather, 1.0f - inset - uv.x);
            cover *= 1.0f - covered;
            if (cover <= 0.0f) continue;
            float sigmaUV = soft * 0.014f * float(j) * (u.defocus >= 0.0f ? u.defocus : p);
            float3 slab = lid_sample(source, pyramid, s, float2(uv.x, 1.0f - row), sigmaUV);
            // The bevel on this panel's own top edge, then the shadow the panel
            // in front of it drops across this one.
            float rim = 1.0f + relief * 0.35f * exp(-(low + panel - row) / (0.004f + 0.008f * soft));
            float shade = 1.0f - relief * 0.09f * float(j) * p;
            if (j > 0u) {
                float frontTop = panel * float(j) - p * (panel * float(j - 1u) + sink);
                shade *= 1.0f - relief * 0.55f * exp(-max(0.0f, h - frontTop) / (0.012f + 0.03f * soft));
            }
            color += min(slab * rim * shade, float3(1.0f)) * cover;
            covered += cover;
        }
        return float4(color * (1.0f - smoothstep(0.90f, 1.0f, p)), 1);
    }

    // ---------------------------------------------------------------- Flex
    // One continuous sheet: a dome silhouette, vertical foreshortening toward the
    // tipped-back top edge, and a horizontal cylindrical unwrap (asin) for the
    // inward bow. Everything is one continuous deformation of the same image.
    static float4 lid_flex(float2 uv, texture2d<float> source, texture2d<float> pyramid,
                           sampler s, constant LidUniforms& u, float p) {
        if (p >= 1.0f) return float4(0, 0, 0, 1);
        float persp = clamp(u.perspective, 0.0f, 1.0f);
        float soft = clamp(u.blur, 0.0f, 1.0f);
        float shad = clamp(u.shadow, 0.0f, 1.0f);
        float h = 1.0f - uv.y;
        float lateral = (uv.x - 0.5f) * 2.0f;
        float collapse = 1.0f - 0.85f * smoothstep(0.72f, 1.0f, p);
        float top = (1.0f - 0.40f * p) * collapse * (1.0f - p * 0.10f * lateral * lateral);
        float eta = h / max(top, 1e-4f);
        float bend = p * (0.45f + 1.15f * persp);
        float material = eta * (1.0f + bend * eta) / (1.0f + bend);
        float waist = 1.0f - p * (0.10f + 0.15f * persp) * material * material;
        float across = lateral / max(waist, 1e-3f);
        float arc = p * (0.32f + 0.42f * persp);
        float sweep = sin(arc);
        float unwrap = arc > 1e-4f ? asin(clamp(across * sweep, -0.99999f, 0.99999f)) / arc : across;
        float2 src = float2(0.5f + 0.5f * unwrap, 1.0f - material);

        float lean = clamp((1.0f + bend) / (1.0f + 2.0f * bend * eta), 0.02f, 1.0f);
        float toward = clamp(lean * cos(unwrap * arc), 0.02f, 1.0f);
        float sigmaUV = min(0.45f / (lean * float(source.get_height())), 0.02f)
                      + soft * (u.defocus >= 0.0f ? u.defocus : p) * (0.012f + 0.030f * (1.0f - toward) + 0.014f * eta);
        float3 color = lid_sample(source, pyramid, s, src, sigmaUV);
        color *= mix(1.0f, 0.35f + 0.65f * toward, 0.30f + 0.70f * shad);
        // A glossy reflection band placed by the surface normal, not by a timeline.
        float sheenWidth = 0.10f + 0.35f * arc;
        float sheenOffset = (unwrap * arc + 0.75f * arc) / sheenWidth;
        float sheen = exp(-sheenOffset * sheenOffset) * (0.35f + 0.65f * eta);
        color += sheen * (0.05f + 0.13f * shad) * p;
        color *= 1.0f - shad * 0.30f * smoothstep(0.0f, 0.10f, p) * exp(-h / 0.03f);

        float fade = 0.0022f + 0.004f * soft + 1.2f * sigmaUV;
        float mask = smoothstep(0.0f, fade, 1.0f - abs(across)) * smoothstep(0.0f, fade, top - h)
                   * smoothstep(0.0f, p * (0.012f + 0.025f * soft) + 0.5f * sigmaUV, h);
        return float4(min(color, float3(1.0f)) * mask * (1.0f - smoothstep(0.90f, 1.0f, p)), 1);
    }

    // Introduce the material's seams and contact shadows continuously.
    // Without this short angle-driven onset, fixed antialias widths and
    // depth shading can flash when the exact-open branch disengages.
    static float4 lid_seam_onset(float4 result, float2 uv, texture2d<float> source, sampler s, float p) {
        if (p < 0.04f) {
            result.rgb = mix(source.sample(s, uv, level(0)).rgb, result.rgb, smoothstep(0.0f, 0.04f, p));
        }
        return result;
    }

    // ------------------------------------------------------------ Tesseract effects

    // Fade: the picture mixes toward black.
    static float4 lid_fade(float2 uv, texture2d<float> source, sampler s, float p) {
        return float4(mix(source.sample(s, uv, level(0)).rgb, float3(0.0f), p), 1);
    }

    // Iris: a circle centred at (0.5, 0.6) closes from the farthest corner, in pixels so it
    // stays round, with a 1.5 px soft edge; black outside.
    static float4 lid_iris(float2 uv, texture2d<float> source, sampler s, constant LidUniforms& u, float p) {
        if (p >= 1.0f) return float4(0, 0, 0, 1);
        float2 pixel = uv * u.resolution;
        float2 center = float2(0.5f, 0.6f) * u.resolution;
        float2 farthest = max(center, u.resolution - center);
        // The extra 1.5 px keeps the corners fully inside at the start.
        float radius = (1.0f - p) * (length(farthest) + 1.5f);
        float inside = 1.0f - smoothstep(radius - 0.75f, radius + 0.75f, distance(pixel, center));
        return float4(source.sample(s, uv, level(0)).rgb * inside, 1);
    }

    // Tilt: the picture leans back about the hinge by 75 p degrees in perspective, darkening by
    // 0.3 p; black outside the panel. Minified rows read the pyramid so they don't shimmer.
    static float4 lid_tilt(float2 uv, texture2d<float> source, texture2d<float> pyramid,
                           sampler s, constant LidUniforms& u, float p) {
        float angle = p * 75.0f * M_PI_F / 180.0f;
        float aspect = u.resolution.x / max(u.resolution.y, 1.0f);
        bool valid = true;
        float2 src = lid_perspective_uv(uv, angle, aspect, valid);
        // Derivatives before any divergent return.
        float2 grad = fwidth(src);
        // Source texels per output pixel; above 1 the panel is minified.
        float minify = max(grad.x * u.sourceSize.x, grad.y * u.sourceSize.y);
        float sigmaUV = 0.5f * max(0.0f, minify - 1.0f) / max(u.sourceSize.y, 1.0f);
        float edge = lid_inside(src, grad);
        if (!valid) return float4(0, 0, 0, 1);
        float3 color = lid_sample(source, pyramid, s, clamp(src, 0.0f, 1.0f), sigmaUV);
        return float4(color * edge * (1.0f - 0.3f * p), 1);
    }

    // ------------------------------------------------ Tesseract effects: shared pieces

    // Lengths written "px" in the effects below are reference pixels: pixels of the 1912 px tall
    // built-in display. The Whole-desktop surface draws at the capture's half resolution, so
    // scaling by the output height keeps the look the same in both modes.
    static inline float lid_unit(constant LidUniforms& u) {
        return max(u.resolution.y, 1.0f) / 1912.0f;
    }

    // The brand gradient (gamma-encoded): cyan #3EF2FF → violet #9B5CFF.
    static inline float3 lid_brand(float t) {
        return mix(float3(0.2431f, 0.9490f, 1.0f), float3(0.6078f, 0.3608f, 1.0f), clamp(t, 0.0f, 1.0f));
    }

    // `lid_sample`'s blur, worked out once for many reads at the same sigma (`lid_read`).
    struct LidBlur {
        float soft;   // 0: the sharp source only; 1: the pyramid only; between: a blend
        float level;  // the pyramid level read
    };

    static inline LidBlur lid_blur(texture2d<float> source, texture2d<float> pyramid, float sigmaUV) {
        LidBlur b = { 0.0f, 0.0f };
        if (!(sigmaUV > 0.0f)) return b;
        float sigma = sigmaUV * float(source.get_height());
        float lod = 0.5f * log2(1.0f + sigma * sigma * 2.4f);
        float base = max(0.0f, log2(float(source.get_height()) / float(pyramid.get_height())));
        float top = float(pyramid.get_num_mip_levels() - 1);
        if (lod >= base) { b.soft = 1.0f; b.level = min(lod - base, top); }
        else { b.soft = lod / max(base, 1e-4f); }
        return b;
    }

    static inline float3 lid_read(texture2d<float> source, texture2d<float> pyramid, sampler s, float2 uv, LidBlur b) {
        if (b.soft <= 0.0f) return source.sample(s, uv, level(0)).rgb;
        float3 soft = pyramid.sample(s, uv, level(b.level)).rgb;
        if (b.soft >= 1.0f) return soft;
        return mix(source.sample(s, uv, level(0)).rgb, soft, b.soft);
    }

    // The blur that keeps a minified read from shimmering: `minify` source texels per output
    // pixel (from the read position's derivatives) above 1 become sigma.
    static inline float lid_minify_sigma(float2 grad, constant LidUniforms& u) {
        float minify = max(grad.x * u.sourceSize.x, grad.y * u.sourceSize.y);
        return 0.5f * max(0.0f, minify - 1.0f) / max(u.sourceSize.y, 1.0f);
    }

    // ------------------------------------------------------------- Sci-fi effects

    // Warp: a jump to light speed toward the hinge H = (0.5, 1). Each pixel averages 8 reads
    // along the line to H, over 6/11 p^2 of the distance, so the picture streaks out of the
    // hinge; the reads are dithered per pixel and blurred to about a third of their spacing, so
    // the streaks are continuous rather than 8 ghosts. Once the blur is wide enough for the
    // pyramid alone, the pixel's own read blurs as `lid_sample` does and the other seven read the
    // pyramid only (a third of the texels, close together for the cache). Below that (small p,
    // or near the hinge) every read is sharp, mixed with the pyramid as `lid_read` mixes them, so
    // thin lines stay crisp as in the 12-read original; that pyramid part is read once per pair
    // of reads (it is already about a pixel soft there).
    // Brightens by 1 + 0.6 p (a soft shoulder keeps whites from clipping), then goes to black
    // over p 0.8...1.
    static float4 lid_warp(float2 uv, texture2d<float> source, texture2d<float> pyramid,
                           sampler s, constant LidUniforms& u, float p) {
        if (p >= 1.0f) return float4(0, 0, 0, 1);
        const float2 hinge = float2(0.5f, 1.0f);
        float aspect = u.resolution.x / max(u.resolution.y, 1.0f);
        // 8 steps of 3/44 p^2 span 6/11 p^2 of the way to H.
        float2 stepUV = (hinge - uv) * (p * p * 0.0681818f);
        float spacing = length(float2(stepUV.x * aspect, stepUV.y));
        // A per-pixel offset of up to one step (interleaved gradient noise, finer than white
        // noise) dithers the gaps between reads.
        float2 cell = floor(uv * u.resolution);
        float jitter = fract(52.9829189f * fract(dot(cell, float2(0.06711056f, 0.00583715f))));
        // Nearer reads weigh more: the streak is brightest where the pixel's own content is.
        // A streak shorter than half an output pixel is the pixel itself, read sharp.
        float3 sum;
        float total = 1.0f;
        if (spacing * 8.0f * u.resolution.y < 0.5f) {
            sum = source.sample(s, uv + stepUV * jitter, level(0)).rgb;
        } else {
            // A wide blur: the pyramid alone. A small one: sharp reads mixed with the pyramid by
            // `blur.soft`, as `lid_read` does (the mix of the sums is the sum of the mixes).
            LidBlur blur = lid_blur(source, pyramid, 0.35f * spacing);
            if (blur.soft >= 1.0f) {
                sum = lid_read(source, pyramid, s, uv + stepUV * jitter, blur);
                for (int i = 1; i < 8; i++) {
                    float weight = 1.0f - float(i) * 0.09375f;
                    sum += pyramid.sample(s, uv + stepUV * (float(i) + jitter), level(blur.level)).rgb * weight;
                    total += weight;
                }
            } else {
                float3 sharp = source.sample(s, uv + stepUV * jitter, level(0)).rgb;
                for (int i = 1; i < 8; i++) {
                    float weight = 1.0f - float(i) * 0.09375f;
                    sharp += source.sample(s, uv + stepUV * (float(i) + jitter), level(0)).rgb * weight;
                    total += weight;
                }
                float3 soft = 0.0f;
                for (int j = 0; j < 4; j++) {
                    float pair = 2.0f - float(4 * j + 1) * 0.09375f;
                    soft += pyramid.sample(s, uv + stepUV * (float(2 * j) + 0.5f + jitter), level(0)).rgb * pair;
                }
                sum = mix(sharp, soft, blur.soft);
            }
        }
        // Brighten by 1 + 0.6 p without clipping: dark and middle tones gain the full factor,
        // white stays white instead of washing whole windows out.
        float gain = 1.0f + 0.6f * p;
        float3 average = sum / total;
        float3 color = average * gain / (1.0f + (gain - 1.0f) * average);
        return float4(color * (1.0f - smoothstep(0.8f, 1.0f, p)), 1);
    }

    // Hologram: an RGB split (red and blue read 8 p px to either side), scan-lines (a 3 px
    // period, 0.5 p deep), a flicker 1 - 0.25 p noise(time * 12), a few rows that slip sideways
    // now and then, and a cyan tint mixed in by 0.85 smoothstep(0, 0.6, p); it fades to black
    // over p 0.7...1.
    static float4 lid_hologram(float2 uv, texture2d<float> source, sampler s, constant LidUniforms& u, float p) {
        float unit = lid_unit(u);
        float2 texel = 1.0f / max(u.resolution, float2(1.0f));
        // Glitch: rows (about 40 px tall) slip sideways for a few frames at a time.
        float row = floor(uv.y * 48.0f);
        float tick = floor(u.time * 14.0f);
        float glitch = lid_hash(float2(row, tick));
        float slip = glitch > 0.93f ? (lid_hash(float2(tick, row)) - 0.5f) * 40.0f * unit * p : 0.0f;
        float split = 8.0f * unit * p;
        float2 at = uv + float2(slip * texel.x, 0.0f);
        float r = source.sample(s, at + float2(split * texel.x, 0.0f), level(0)).r;
        float g = source.sample(s, at, level(0)).g;
        float b = source.sample(s, at - float2(split * texel.x, 0.0f), level(0)).b;
        float3 color = float3(r, g, b);
        // The hologram: the picture's light in cyan, lifted a little so dark parts still glow.
        float light = lid_luminance(color);
        float3 holo = float3(0.18f, 0.9f, 1.0f) * (0.1f + 0.95f * light);
        // Tuned from the spec's 0.6 p: the tint comes in earlier and goes further, so the
        // picture reads as a hologram by mid-way.
        color = mix(color, holo, 0.85f * smoothstep(0.0f, 0.6f, p));
        // Scan-lines in output pixels (at least 2 px apart, so they never alias).
        float period = max(2.0f, round(3.0f * unit));
        float y = uv.y * u.resolution.y;
        float line = 0.5f + 0.5f * cos(2.0f * M_PI_F * y / period);
        color *= 1.0f - 0.5f * p * line;
        // A soft bright band rolls down the screen.
        float band = fract(uv.y * 0.6f - u.time * 0.35f);
        float bandOffset = (band - 0.5f) / 0.05f;
        color += float3(0.1f, 0.35f, 0.4f) * p * exp(-bandOffset * bandOffset) * 0.35f;
        float flicker = 1.0f - 0.25f * p * lid_noise(float2(u.time * 12.0f, 0.5f));
        return float4(color * flicker * (1.0f - smoothstep(0.7f, 1.0f, p)), 1);
    }

    // Event Horizon: the picture swirls around C = (0.5, 0.6) by 7 p (1 - r/R)^2 radians (R the
    // farthest corner) and is pulled in (each pixel reads at radius r (1 + 3 p^2)), into a black
    // disc of radius 0.35 p R ringed by a 6 px cyan-to-violet glow; black at p = 1.
    static float4 lid_event_horizon(float2 uv, texture2d<float> source, texture2d<float> pyramid,
                                    sampler s, constant LidUniforms& u, float p) {
        float unit = lid_unit(u);
        float2 center = float2(0.5f, 0.6f) * u.resolution;
        float R = length(max(center, u.resolution - center));
        float2 v = uv * u.resolution - center;
        float r = length(v);
        float fall = 1.0f - min(r / R, 1.0f);
        float angle = 7.0f * p * fall * fall;
        float c = cos(angle), sn = sin(angle);
        float2 turned = float2(c * v.x - sn * v.y, sn * v.x + c * v.y);
        float2 src = (center + turned * (1.0f + 3.0f * p * p)) / u.resolution;
        // Derivatives before any divergent branch.
        float2 grad = fwidth(src);
        float inside = lid_inside(src, grad);
        float3 color = lid_sample(source, pyramid, s, clamp(src, 0.0f, 1.0f), lid_minify_sigma(grad, u)) * inside;
        // The hole, and the light it bends: dimmer close to the disc.
        float disc = 0.35f * p * R;
        float d = r - disc;
        // The disc's soft edge comes in with p, so at a tiny p no pixel next to C is dimmed.
        float hole = mix(1.0f, smoothstep(-unit, unit, d), smoothstep(0.0f, 0.02f, p));
        color *= hole * mix(1.0f, smoothstep(0.0f, 0.25f * R, d), 0.6f * p);
        // The ring: a bright rim fading out over about 6 px, its colour running round the disc.
        float around = atan2(v.y, v.x);
        float tone = 0.5f + 0.5f * sin(around * 2.0f + 6.0f * p + u.time * 1.5f);
        float rim = smoothstep(-1.5f * unit, 0.0f, d) * exp(-max(d, 0.0f) / (6.0f * unit));
        float halo = smoothstep(-1.5f * unit, 0.0f, d) * exp(-max(d, 0.0f) / (40.0f * unit)) * 0.25f;
        color += lid_brand(tone) * (rim * 1.3f + halo) * smoothstep(0.0f, 0.08f, p);
        return float4(color * (1.0f - smoothstep(0.85f, 1.0f, p)), 1);
    }

    // The Tesseract Fold's wireframe: 32 segments projected on the CPU each frame
    // (`LidTesseract.buffer`).
    struct LidFoldSegment {
        float4 ends;   // a.xy, b.xy in output pixels (top-left origin)
        float4 tone;   // tone at a, at b (0 cyan ... 1 violet); brightness at a, at b
    };

    struct LidFold {
        float4 bounds;  // min x, min y, max x, max y of the glow, in output pixels
        float4 info;    // x: segment count
        LidFoldSegment segments[32];
    };

    // Tesseract Fold: the picture shrinks toward C by 1 - 0.6 p and turns by 20 p degrees over
    // black, while a wireframe tesseract (turning in the x-w plane by pi/2 p) grows around it
    // to 0.45 p R, its edges glowing 2 px in the brand gradient; black at p = 1.
    static float4 lid_tesseract_fold(float2 uv, texture2d<float> source, texture2d<float> pyramid, sampler s,
                                     constant LidUniforms& u, constant LidFold& fold, float p) {
        float unit = lid_unit(u);
        float2 pixel = uv * u.resolution;
        float2 center = float2(0.5f, 0.6f) * u.resolution;
        float scale = 1.0f - 0.6f * p;
        float angle = -20.0f * p * M_PI_F / 180.0f;
        float c = cos(angle), sn = sin(angle);
        float2 v = (pixel - center) / scale;
        float2 src = (center + float2(c * v.x - sn * v.y, sn * v.x + c * v.y)) / u.resolution;
        float2 grad = fwidth(src);
        float inside = lid_inside(src, grad);
        float3 color = lid_sample(source, pyramid, s, clamp(src, 0.0f, 1.0f), lid_minify_sigma(grad, u))
                     * inside * (1.0f - 0.45f * p);
        uint count = uint(fold.info.x);
        if (count > 0 && all(pixel >= fold.bounds.xy) && all(pixel <= fold.bounds.zw)) {
            float3 glow = 0.0f;
            float core = 1.0f * unit;     // half of the 2 px line
            float spread = 5.0f * unit;   // the halo's falloff
            for (uint i = 0; i < min(count, 32u); i++) {
                LidFoldSegment segment = fold.segments[i];
                float2 a = segment.ends.xy, b = segment.ends.zw;
                float2 ab = b - a;
                float h = clamp(dot(pixel - a, ab) / max(dot(ab, ab), 1e-4f), 0.0f, 1.0f);
                float dist = length(pixel - a - ab * h);
                if (dist > 16.0f * spread) continue;
                float line = 1.0f - smoothstep(core - 0.5f, core + 0.75f, dist);
                float halo = exp(-dist / spread) * 0.45f;
                float3 tint = lid_brand(mix(segment.tone.x, segment.tone.y, h));
                float bright = mix(segment.tone.z, segment.tone.w, h);
                // A hot, near-white core in the edge's colour, inside a coloured halo.
                glow += (mix(tint, float3(1.0f), 0.45f) * line + tint * halo) * bright;
            }
            glow *= smoothstep(0.0f, 0.12f, p);
            color = color * (1.0f - min(lid_luminance(glow), 1.0f) * 0.5f) + glow;
        }
        return float4(min(color, 1.0f) * (1.0f - smoothstep(0.88f, 1.0f, p)), 1);
    }

    // -------------------------------------------------------- Classic effects (more)

    // Blinds: 12 horizontal slats. Slat i (from the bottom) closes from p = 0.04 i, its own
    // progress q = clamp((p - 0.04 i) / 0.56, 0, 1): its content squeezes toward the slat's
    // centre line by 1 - q and darkens by 1 - 0.5 q, lit like a turning slat (lighter on top);
    // the gaps are black.
    static float4 lid_blinds(float2 uv, texture2d<float> source, sampler s, constant LidUniforms& u, float p) {
        const float slats = 12.0f;
        float fromBottom = (1.0f - uv.y) * slats;
        float i = min(floor(fromBottom), slats - 1.0f);
        float q = clamp((p - 0.04f * i) / (1.0f - 0.44f), 0.0f, 1.0f);
        float open = 1.0f - q;
        // Position in the slat: -1 at its top edge, 1 at its bottom edge.
        float local = (0.5f - (fromBottom - i)) * 2.0f;
        // How much of this pixel the slat covers: a one-pixel ramp at its edges, and a slat
        // thinner than a pixel fades with its height. The ramp grows in over the first moments
        // of the slat's closing: slat borders fall between pixels, and an open slat must cover
        // its border pixels fully (its neighbour continues the picture there).
        float pixelInSlat = 2.0f * slats / max(u.resolution.y, 1.0f);
        float ramp = max(pixelInSlat * min(1.0f, q * 30.0f), 1e-6f);
        float cover = clamp((open - abs(local)) / ramp + 0.5f * ramp / pixelInSlat, 0.0f, 1.0f)
                    * min(1.0f, 2.0f * open / pixelInSlat);
        if (cover <= 0.0f) return float4(0, 0, 0, 1);
        float squeezed = clamp(local / max(open, 1e-4f), -1.0f, 1.0f);
        float centreY = 1.0f - (i + 0.5f) / slats;
        float2 src = float2(uv.x, centreY + squeezed * 0.5f / slats);
        float3 color = source.sample(s, src, level(0)).rgb;
        // Turning: the slat's upper half catches the light, the lower half falls into shade.
        float turn = 1.0f - 0.18f * q * squeezed;
        return float4(color * (1.0f - 0.5f * q) * turn * cover, 1);
    }

    // Glass Plane: the picture stays put under a pane of frosted glass that blurs it (sigma
    // 16 p px), darkens it by 0.6 p and vignettes its edges by 0.4 p, while a soft diagonal
    // highlight slides from the top to the bottom; at p = 1 a dark frosted pane, not black.
    static float4 lid_glass_plane(float2 uv, texture2d<float> source, texture2d<float> pyramid,
                                  sampler s, constant LidUniforms& u, float p) {
        float unit = lid_unit(u);
        float sigmaUV = 16.0f * p / 1912.0f;
        float3 color = lid_sample(source, pyramid, s, uv, sigmaUV);
        color *= 1.0f - 0.6f * p;
        // Vignette: the pane darkens toward its edges (0 in the middle, 1 at the corners).
        float aspect = u.resolution.x / max(u.resolution.y, 1.0f);
        float2 off = (uv - 0.5f) * float2(aspect, 1.0f);
        float edge = smoothstep(0.35f, 1.0f, length(off) / length(float2(0.5f * aspect, 0.5f)));
        color *= 1.0f - 0.4f * p * edge;
        // The highlight: a soft band across the pane at 30 degrees from horizontal, its centre
        // moving from above the top (p = 0) to below the bottom (p = 1).
        float along = uv.y + 0.35f * (uv.x - 0.5f) * aspect;
        float position = mix(-0.35f, 1.35f, p);
        // Squares written out: pow with a negative base is undefined under fast math.
        float broad = (along - position) / 0.11f;
        float thin = (along - position + 0.07f) / 0.018f;
        float sheen = exp(-broad * broad) * 0.4f + exp(-thin * thin) * 0.25f;
        color += float3(0.92f, 0.96f, 1.0f) * sheen * smoothstep(0.0f, 0.15f, p) * (1.0f - 0.5f * p);
        // Frost: a faint static grain in the glass.
        float grain = lid_hash(floor(uv * u.resolution / max(unit, 0.5f))) - 0.5f;
        color += grain * 0.035f * p;
        return float4(clamp(color, 0.0f, 1.0f), 1);
    }

    // ------------------------------------------------------------ Playful effects (and Matrix Rain)

    // Matrix Rain's glyph: dot (x, y) of a 5×7 glyph (y from the top) built from a few strokes
    // chosen by four random numbers: a vertical stroke, a cross-bar on one side of it, sometimes
    // a top bar, a foot or a slanted tail, so each cell reads as a character rather than noise.
    static inline bool lid_glyph_dot(int x, int y, float4 h) {
        int stem = 1 + int(h.x * 2.99f);              // the vertical stroke's column, 1...3
        int bar = 1 + int(h.y * 4.99f);               // the cross-bar's row, 1...5
        bool on = x == stem && (h.z < 0.6f || y >= 2);
        on = on || (y == bar && (h.w < 0.5f ? x <= stem : x >= stem));
        on = on || (y == 0 && h.z > 0.4f && x >= int(h.w * 1.99f) && x <= 4 - int(h.y * 1.99f));
        on = on || (y == 6 && h.w > 0.7f && x >= 1 && x <= 3);
        on = on || (h.z > 0.75f && y >= 3 && x == stem + (h.x < 0.5f ? (y - 2) : -(y - 2)));
        on = on || (h.y > 0.82f && y == bar + 2 && (x == 0 || x == 4));
        return on;
    }

    // Matrix Rain: a 14 px cell grid. Each column's front f = 1.3 p - 0.3 hash(column) descends
    // from the top; above it every cell shows a green (#3BFF8A) 5×7 glyph that changes 8 times a
    // second (at a per-cell phase) over black, brightest at the front (a near-white head) and
    // dimmer up the trail, with faint drops running down it; below it the desktop darkens by
    // 0.5 p. The cell the front is crossing fades in, so the front moves smoothly. At p = 1 it is
    // all rain, fading to black over p 0.9...1.
    static float4 lid_matrix_rain(float2 uv, texture2d<float> source, sampler s, constant LidUniforms& u, float p) {
        const float3 green = float3(0.2314f, 1.0f, 0.5412f);
        float unit = lid_unit(u);
        float cellPx = 14.0f * unit;
        float2 pixel = uv * u.resolution;
        float2 cell = floor(pixel / cellPx);
        float column = lid_hash(float2(cell.x, 0.5f));
        // The front, in cell rows from the top.
        float front = (1.3f * p - 0.3f * column) * u.resolution.y / cellPx;
        float rain = clamp(front - cell.y, 0.0f, 1.0f);
        float end = 1.0f - smoothstep(0.9f, 1.0f, p);
        float3 desk = source.sample(s, uv, level(0)).rgb * (1.0f - 0.5f * p);
        if (rain <= 0.0f) return float4(desk * end, 1);
        // Cells between this one and the front (negative: the cell the front is crossing).
        float behind = front - cell.y - 1.0f;
        // Wrapped before it forms the hash key: an unwrapped tick grows with the time, and after a
        // few hours `cell + tick * (17, 59)` loses the float precision the hash needs.
        float tick = fmod(floor(u.time * 8.0f + lid_hash(cell + 0.71f)), 61.0f);
        float2 key = cell + tick * float2(17.0f, 59.0f);
        float4 h = float4(lid_hash(key + 0.13f), lid_hash(key + 3.71f), lid_hash(key + 9.17f), lid_hash(key + 5.53f));
        // The glyph's dots: 5 across the middle 70 % of the cell, 7 down its middle 88 %.
        float2 local = pixel / cellPx - cell;
        float2 g = (local - float2(0.15f, 0.06f)) / float2(0.70f, 0.88f) * float2(5.0f, 7.0f);
        float2 d = floor(g);
        float2 f = abs(g - d - 0.5f);
        // Each dot a square 0.9 of its pitch, with a one-pixel edge (dots under a pixel blend).
        float2 pitch = cellPx * float2(0.70f / 5.0f, 0.88f / 7.0f);
        float2 m = clamp((0.45f - f) * pitch + 0.5f, 0.0f, 1.0f);
        bool inGlyph = all(d >= 0.0f) && d.x < 5.0f && d.y < 7.0f;
        float lit = inGlyph && lid_glyph_dot(int(d.x), int(d.y), h) ? m.x * m.y : 0.0f;
        // Some cells are blank for a tick.
        lit *= step(0.12f, lid_hash(key + 7.07f));
        // Brightness: the front's head and a trail up from it, plus streams running down the
        // column behind it, each with its own pale head.
        float head = clamp(1.0f - behind, 0.0f, 1.0f);
        float trail = exp(-max(behind, 0.0f) / 22.0f);
        float rate = 6.0f + 10.0f * lid_hash(float2(cell.x, 2.5f));
        float drop = fract((cell.y - u.time * rate) / 19.0f + column * 7.0f);
        float drops = drop * drop;
        head = max(head, step(0.95f, drop) * smoothstep(2.0f, 4.0f, behind));
        float bright = 0.32f + 0.68f * max(trail, drops) * (0.75f + 0.25f * lid_hash(key + 1.9f));
        float3 ink = mix(green * bright, float3(0.88f, 1.0f, 0.92f), head * 0.9f);
        // The black behind the glyphs comes in with the cell; the glyph itself shows at once, so
        // the head reads as a bright character landing on the desktop.
        float3 color = desk * (1.0f - rain) + green * (0.06f + 0.10f * head) * bright * rain
                     + ink * lit * smoothstep(0.0f, 0.25f, rain);
        return float4(min(color, float3(1.0f)) * end, 1);
    }

    // Pixel Dissolve's falling blocks: how far block `b` (48 px blocks) is through its fall.
    // It starts once hash(b) < p^1.5 (`threshold`) and takes 0.3 of the progress.
    static inline float lid_dissolve_fall(float2 b, float p, float threshold) {
        float v = lid_hash(b + float2(0.37f, 91.7f));
        if (v >= threshold) return 0.0f;
        return clamp((p - pow(v, 2.0f / 3.0f)) / 0.3f, 0.0f, 1.0f);
    }

    // Pixel Dissolve's block table for one frame (`LidDissolve`): rows `firstRow` ... -1 (block
    // rows above the hinge) by columns `firstColumn` ... `firstColumn + columns - 1`, row-major.
    // Passed in `buffer(1)` (the shared words); the table itself is `buffer(2)`.
    struct LidDissolveGrid {
        int columns;
        int rows;
        int firstColumn;
        int firstRow;
        float progress;
    };
    // The layout comes from Swift (`LidDissolve.Grid`, written byte for byte into the shared words
    // and passed with `setBytes`), so the two can't drift apart.
    static_assert(sizeof(LidDissolveGrid) == \#(LidDissolve.gridLength), "LidDissolveGrid must match LidDissolve.Grid");
    static_assert(__builtin_offsetof(LidDissolveGrid, progress) == \#(LidDissolve.gridProgressOffset),
                  "LidDissolveGrid.progress must sit where LidDissolve.Grid's does");

    // Fills the table, one thread per block column, top row first: each block's fall `q` and the
    // nearest row above it (not itself) whose block is mid-fall (0 < q < 1), or -1e6 if none, so
    // the search reads one entry per step. Worked out once per frame for about 3,000 blocks
    // instead of once per pixel for up to 13 of them.
    kernel void lid_dissolve_table(device float2* table [[buffer(0)]],
                                   constant LidDissolveGrid& grid [[buffer(1)]],
                                   uint column [[thread_position_in_grid]]) {
        if (int(column) >= grid.columns) return;
        float p = clamp(grid.progress, 0.0f, 1.0f);
        float threshold = p * sqrt(p);
        float bx = float(grid.firstColumn + int(column));
        float last = -1e6f;
        for (int r = 0; r < grid.rows; r++) {
            float row = float(grid.firstRow + r);
            float q = lid_dissolve_fall(float2(bx, row), p, threshold);
            table[r * grid.columns + int(column)] = float2(q, last);
            if (q > 0.0f && q < 1.0f) last = row;
        }
    }

    // Pixel Dissolve: the desktop becomes a mosaic of 1 + 47 p px cells, anchored at the
    // hinge, each the average colour around its centre (a pyramid read as wide as the cell, so
    // cells don't flicker as they grow). Cells whose 48 px block has hash < p^1.5 fall toward the
    // hinge by up to 0.3 p of the screen height while fading out, leaving black. The fall is
    // decided per fixed 48 px block rather than per cell: the cells' grid changes size with p,
    // and a per-cell choice would re-roll as they grow. Fades to black over p 0.85...1.
    // Each block's fall comes from this frame's table (`lid_dissolve_table`).
    static float4 lid_pixel_dissolve(float2 uv, texture2d<float> source, texture2d<float> pyramid,
                                     sampler s, constant LidUniforms& u, constant LidDissolveGrid& grid,
                                     device const float2* table, float p) {
        float unit = lid_unit(u);
        float2 res = u.resolution;
        float2 pixel = uv * res;
        // On a pixel corner, so 1 px cells at p = 0 are the pixels themselves.
        float2 anchor = float2(floor(0.5f * res.x), res.y);
        // 1 + 47 p unit, not mix(1, 48, p) unit: exactly 1 px at p = 0 whatever the panel's unit.
        float size = 1.0f + 47.0f * p * unit;
        float block = 48.0f * unit;
        LidBlur blur = lid_blur(source, pyramid, 0.35f * (size - 1.0f) / max(res.y, 1.0f));
        // This pixel's cell centre, and the block that centre lies in.
        float cx = anchor.x + (floor((pixel.x - anchor.x) / size) + 0.5f) * size;
        float cy = anchor.y + (floor((pixel.y - anchor.y) / size) + 0.5f) * size;
        float bx = floor((cx - anchor.x) / block);
        float by = floor((cy - anchor.y) / block);
        int column = clamp(int(bx) - grid.firstColumn, 0, grid.columns - 1);
        int columns = grid.columns;
        int rowIndex = clamp(int(by) - grid.firstRow, 0, grid.rows - 1);
        float2 own = table[rowIndex * columns + column];
        float3 color = own.x > 0.0f ? float3(0.0f) : lid_read(source, pyramid, s, float2(cx, cy) / res, blur);
        // Falling cells: block `row` (this one or one above), dropped by `fall`, covers this pixel
        // when the cell at pixel.y - fall belongs to it. Only blocks within the farthest fall
        // (0.3 p of the height) above can reach this pixel. The lowest one in front: the search
        // runs upward from this block through the blocks mid-fall only (the table links each to
        // the next above) and stops at the first that covers the pixel.
        int reach = min(12, int(0.3f * p * res.y / block) + 1);
        float lowest = by - float(reach);
        float invSize = 1.0f / size, invBlock = 1.0f / block, fallScale = 0.3f * p * res.y;
        float row = own.x > 0.0f && own.x < 1.0f ? by : own.y;
        for (int k = 0; k <= 12 && row >= lowest; k++) {
            float2 entry = table[(int(row) - grid.firstRow) * columns + column];
            float q = entry.x;
            float fy = anchor.y + (floor((pixel.y - fallScale * q - anchor.y) * invSize) + 0.5f) * size;
            if (floor((fy - anchor.y) * invBlock) == row) {
                float3 falling = lid_read(source, pyramid, s, float2(cx, fy) / res, blur);
                color = mix(color, falling * (1.0f - 0.3f * q), 1.0f - q * q);
                break;
            }
            row = entry.y;
        }
        return float4(color * (1.0f - smoothstep(0.85f, 1.0f, p)), 1);
    }

    // Melt: 10 px columns slide down by p^1.5 (1 + 0.8 n) of the height, n a per-column mix of
    // smooth noise and the column's own hash (neighbours drip by different but related amounts),
    // plus 0.05 p of uneven drip noise; the uncovered top is black. The top of each column's
    // content stretches like soft wax (its first rows smear down over 0.05 p of the height), with
    // a dark lip and a waxy highlight just under it.
    static float4 lid_melt(float2 uv, texture2d<float> source, sampler s, constant LidUniforms& u, float p) {
        float unit = lid_unit(u);
        float column = floor(uv.x * u.resolution.x / (10.0f * unit));
        float n = 0.80f * lid_noise(float2(column * 0.035f, 0.5f)) + 0.16f * lid_noise(float2(column * 0.12f, 4.5f))
                + 0.04f * lid_hash(float2(column, 0.25f));
        // Drips: a few runs of columns sink further.
        float drip = smoothstep(0.55f, 1.0f, lid_noise(float2(column * 0.6f, 7.3f)));
        float offset = p * sqrt(p) * (1.0f + 0.8f * n) + 0.05f * p * drip;
        float y = uv.y - offset;
        // A one-pixel edge at the top of the column's content.
        float edgePx = y * u.resolution.y;
        float cover = clamp(edgePx + 0.5f, 0.0f, 1.0f);
        if (cover <= 0.0f) return float4(0, 0, 0, 1);
        // Stretch: y' = y - L (1 - e^(-y/L)) reads the first rows slowly (a smear) and joins the
        // plain shift further down; L = 0 at p = 0.
        float L = 0.05f * p;
        float stretched = L > 1e-5f ? y - L * (1.0f - exp(-max(y, 0.0f) / L)) : y;
        float3 color = source.sample(s, float2(uv.x, max(stretched, 0.0f)), level(0)).rgb;
        float lipPx = edgePx / max(unit, 1e-3f);
        float onset = smoothstep(0.0f, 0.05f, p);
        float lip = 1.0f - 0.45f * onset * exp(-lipPx / 3.0f);
        float sheen = 0.16f * onset * exp(-abs(lipPx - 9.0f) / 4.0f);
        color = min(color * lip + sheen, float3(1.0f));
        return float4(color * cover, 1);
    }

    // Ripple: waves run out from the hinge H = (0.5, 1): each pixel reads along the radius from
    // H, displaced by 28 p sin(dist 0.045 - p 18 - time 2.5) px (the time term keeps a held lid's
    // water moving), the amplitude falling off with distance; the slope lights the crests and
    // shades the troughs. Fades to black over smoothstep(0.6, 1, p).
    static float4 lid_ripple(float2 uv, texture2d<float> source, texture2d<float> pyramid,
                             sampler s, constant LidUniforms& u, float p) {
        float unit = lid_unit(u);
        float2 pixel = uv * u.resolution;
        float2 hinge = float2(0.5f * u.resolution.x, u.resolution.y);
        float2 v = (pixel - hinge) / unit;
        float dist = length(v);
        float2 dir = v / max(dist, 1e-3f);
        float phase = dist * 0.045f - p * 18.0f - u.time * 2.5f;
        float amplitude = 28.0f * p * smoothstep(0.0f, 40.0f, dist) / (1.0f + dist / 900.0f);
        float2 src = (pixel + dir * amplitude * sin(phase) * unit) / u.resolution;
        float2 grad = fwidth(src);
        float3 color = lid_sample(source, pyramid, s, clamp(src, 0.0f, 1.0f), lid_minify_sigma(grad, u));
        // The water's slope: crests facing the light brighten, troughs darken.
        float slope = cos(phase) * amplitude * 0.045f;
        float light = max(slope, 0.0f);
        color = color * (1.0f + 0.22f * slope) + 0.10f * light * light;
        return float4(min(color, float3(1.0f)) * (1.0f - smoothstep(0.6f, 1.0f, p)), 1);
    }

    // Shatter's shards, laid out on the CPU each frame (`LidShatter`), in `buffer(1)`.
    struct LidShards {
        float4 shard[36];    // seed x, y (reference px, row-major 9 × 4), fall, sin of its turn
        float4 cracks[216];  // per shard, its 8 cracks as (normal x, normal y, distance): 6 words
    };
    // The size comes from Swift (`LidShatter.bufferLength`), so the two can't drift apart.
    static_assert(sizeof(LidShards) == \#(LidShatter.bufferLength), "LidShards must match LidShatter.bufferLength");

    // Shatter: the desktop cracks into the Voronoi cells of 36 seeds (a jittered 9 × 4 grid); each
    // shard falls toward the hinge by p^2 (0.5 + hash) of the height, turns by up to ±40 p degrees
    // about its seed and darkens by 0.5 p, with black gaps along the cracks widening to 3 px and a
    // thin glint on each shard's edge. Lower shards fall in front. Fades to black over p 0.85...1.
    //
    // Drawn as the shards themselves rather than searched for per pixel: each shard is a convex
    // polygon (its cell cut by its eight cracks and the screen's edge, a pixel wider than the
    // screen for the edge's anti-aliasing), laid out once per size on the CPU (`LidShatter`) as
    // triangles in shard-local reference pixels, back to front. The vertex stage turns and drops
    // each corner by its shard's fall and turn (`LidShards`, `buffer(2)`), and carries the
    // distance to each of the eight cracks (linear across the shard, so interpolation is exact).
    // The fragment stage reads the picture once and writes premultiplied colour with its
    // coverage as alpha; the blend (one, one minus source alpha on colour, the alpha kept from
    // the clear) lays each shard over those behind it, which is the front-to-back sum the
    // per-pixel search made. The pass clears to black with the fade-in's alpha.
    struct LidShardOut {
        float4 position [[position]];
        float2 q;          // the source position, reference px
        float4 cracksA;    // distance to cracks 0...3, reference px (negative: past it)
        float4 cracksB;    // cracks 4...7
        float shard [[flat]];
    };

    vertex LidShardOut lid_shatter_vertex(uint vid [[vertex_id]],
                                          const device float4* corners [[buffer(0)]],
                                          constant LidUniforms& u [[buffer(1)]],
                                          constant LidShards& shards [[buffer(2)]]) {
        float4 corner = corners[vid];
        int n = int(corner.z);
        float2 rel = corner.xy;
        float4 shard = shards.shard[n];
        float unit = lid_unit(u);
        float2 screen = u.resolution / unit;
        // The turn about the seed (sin within ±40 degrees: cos > 0), then the fall.
        float sn = shard.w, c = sqrt(1.0f - sn * sn);
        float2 P = float2(shard.x + c * rel.x - sn * rel.y, shard.y + shard.z + sn * rel.x + c * rel.y);
        constant float* crack = (constant float*)&shards.cracks[n * 6];
        float d[8];
        for (int k = 0; k < 8; k++) d[k] = crack[3 * k + 2] - dot(rel, float2(crack[3 * k], crack[3 * k + 1]));
        LidShardOut out;
        out.position = float4(P.x / screen.x * 2.0f - 1.0f, 1.0f - P.y / screen.y * 2.0f, 0.0f, 1.0f);
        out.q = rel + shard.xy;
        out.cracksA = float4(d[0], d[1], d[2], d[3]);
        out.cracksB = float4(d[4], d[5], d[6], d[7]);
        out.shard = float(n);
        return out;
    }

    fragment float4 lid_shatter_fragment(LidShardOut in [[stage_in]],
                                         texture2d<float> source [[texture(0)]],
                                         constant LidUniforms& u [[buffer(0)]]) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
        float p = clamp(u.progress, 0.0f, 1.0f);
        float unit = lid_unit(u);
        float2 screen = u.resolution / unit;
        float gap = 1.5f * p;                       // half the crack, reference px
        float onset = smoothstep(0.0f, 0.03f, p);   // cracks and glints come in with p
        float4 m = min(in.cracksA, in.cracksB);
        float edge = max(min(min(m.x, m.y), min(m.z, m.w)), 0.0f);
        float2 q = in.q;
        // The screen's own border edges the shard too, with no gap.
        float border = min(min(q.x, q.y), min(screen.x - q.x, screen.y - q.y));
        float crackPx = (edge - gap) * unit;
        float cover = mix(1.0f, clamp(crackPx + 0.5f, 0.0f, 1.0f), onset)
                    * clamp(border * unit + 0.5f, 0.0f, 1.0f);
        float3 color0 = source.sample(s, q / screen, level(0)).rgb;
        float facet = 1.0f - 0.5f * p - 0.12f * p * (2.0f * lid_hash(float2(in.shard, 41.7f)) - 1.0f);
        float glint = 0.35f * onset * p * exp(-max(crackPx, 0.0f) / 2.0f);
        float alpha = smoothstep(u.fadeStart, u.fadeStart + 0.05f, p);
        float3 color = min(color0 * facet + glint, float3(1.0f)) * (1.0f - smoothstep(0.85f, 1.0f, p)) * alpha;
        return float4(color * cover, cover);
    }

    // Curtain: the desktop splits at x = 0.5 and each half gathers toward the centre line, its
    // width scaled by 1 - p, over black. The gathered cloth pleats: across each half (x from 0 at
    // the centre line to 1 at its outer edge, in the cloth, so the pleats bunch up with it) the
    // shade is multiplied by 0.85 + 0.15 cos(40 x), weighted by p, deepened by up to 0.3 p^2 in
    // the folds and lit on the crests; the cloth also bunches into the folds (a small sideways
    // warp). A dark seam marks where the halves meet, and each outer edge falls into a soft
    // shadow. The squeezed picture is read with four taps across each pixel plus a matching
    // pyramid blur, so text doesn't alias. Fades to black over p 0.9...1, so no sliver of the
    // gathered cloth is left at the centre line when the lid closes.
    static float4 lid_curtain(float2 uv, texture2d<float> source, texture2d<float> pyramid,
                              sampler s, constant LidUniforms& u, float p) {
        float unit = lid_unit(u);
        float open = max(1.0f - p, 1e-4f);
        float off = uv.x - 0.5f;
        float side = off < 0.0f ? -1.0f : 1.0f;
        // Output pixels from the half's outer edge (a one-pixel ramp across it).
        float fromEdge = (0.5f * open - abs(off)) * u.resolution.x;
        float inside = clamp(fromEdge + 0.5f, 0.0f, 1.0f);
        if (inside <= 0.0f) return float4(0, 0, 0, 1);
        // Across the half in the cloth: 0 at the centre line, 1 at the outer edge, with the
        // bunching warp (monotonic: its slope stays below 1).
        float t = 2.0f * abs(off) / open;
        t = clamp(t + 0.6f * p * sin(40.0f * t) / 40.0f, 0.0f, 1.0f);
        float x = 0.5f + side * 0.5f * t;
        // Source texels across one output pixel: above 1, spread four taps over them.
        float minify = u.sourceSize.x / max(open * u.resolution.x, 1e-3f) * (1.0f + 0.6f * p);
        float spread = max(minify - 1.0f, 0.0f) / max(u.sourceSize.x, 1.0f);
        LidBlur blur = lid_blur(source, pyramid, 0.5f * max(0.25f * minify - 1.0f, 0.0f) / max(u.sourceSize.y, 1.0f));
        float3 color = float3(0.0f);
        for (int k = 0; k < 4; k++) {
            float tap = x + spread * ((float(k) + 0.5f) * 0.25f - 0.5f);
            color += lid_read(source, pyramid, s, float2(clamp(tap, 0.0f, 1.0f), uv.y), blur);
        }
        color *= 0.25f;
        float wave = cos(40.0f * t);
        float fold = mix(1.0f, 0.85f + 0.15f * wave, p) * (1.0f - 0.3f * p * p * (0.5f - 0.5f * wave));
        float crest = max(wave, 0.0f);
        float c2 = crest * crest, c4 = c2 * c2;
        float sheen = 0.05f * p * c4 * c4;
        float seam = 1.0f - 0.6f * smoothstep(0.0f, 0.1f, p) * exp(-abs(off) * u.resolution.x / (3.0f * unit));
        float shadow = 1.0f - 0.35f * p * exp(-max(fromEdge, 0.0f) / (24.0f * unit));
        color = min(color * fold + sheen, float3(1.0f)) * seam * shadow;
        return float4(color * inside * (1.0f - smoothstep(0.9f, 1.0f, p)), 1);
    }

    // ------------------------------------------------------------- Source fitting

    struct LidFitUniforms {
        float2 displaySize;   // the picture as shown (turned, pixel aspect applied), in pixels
        float2 offset;        // display pixel = canvas pixel + offset
        float2 inverse0;      // columns of the inverse display transform (display → stored)
        float2 inverse1;
        float2 storedSize;    // the stored picture, pixel aspect applied, in the same units
    };

    // Draws a turned or non-square-pixel picture into the surface's canvas: each canvas pixel is
    // mapped back to the stored picture; outside the picture (letterbox bars) it is black.
    fragment float4 lid_fit(LidVertexOut in [[stage_in]],
                            texture2d<float> source [[texture(0)]],
                            constant LidFitUniforms& u [[buffer(0)]]) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 d = in.position.xy + u.offset;
        if (any(d < 0.0f) || any(d >= u.displaySize)) return float4(0, 0, 0, 1);
        float2 centred = d - 0.5f * u.displaySize;
        float2 stored = centred.x * u.inverse0 + centred.y * u.inverse1;
        return float4(source.sample(s, stored / u.storedSize + 0.5f).rgb, 1);
    }

    // ------------------------------------------------------------------ Dispatch

    fragment float4 lid_fragment(LidVertexOut in [[stage_in]],
                                 texture2d<float> source [[texture(0)]],
                                 texture2d<float> pyramid [[texture(1)]],
                                 constant LidUniforms& u [[buffer(0)]],
                                 constant LidFold& fold [[buffer(1)]],
                                 device const float2* table [[buffer(2)]]) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
        float p = clamp(u.progress, 0.0f, 1.0f);
        float2 uv = in.uv;
        if (!(p > 0.0f)) return float4(0);
        float4 effect;
        switch (effectIndex) {
            case 0: effect = lid_duo(uv, source, pyramid, s, u, p); break;
            case 2: effect = lid_iris(uv, source, s, u, p); break;
            case 3: effect = lid_tilt(uv, source, pyramid, s, u, p); break;
            case 4: effect = lid_warp(uv, source, pyramid, s, u, p); break;
            case 5: effect = lid_hologram(uv, source, s, u, p); break;
            case 6: effect = lid_blinds(uv, source, s, u, p); break;
            case 7: effect = lid_event_horizon(uv, source, pyramid, s, u, p); break;
            case 8: effect = lid_tesseract_fold(uv, source, pyramid, s, u, fold, p); break;
            case 9: effect = lid_glass_plane(uv, source, pyramid, s, u, p); break;
            case 10: effect = lid_matrix_rain(uv, source, s, u, p); break;
            case 11: effect = lid_pixel_dissolve(uv, source, pyramid, s, u, *(constant LidDissolveGrid*)&fold,
                                                 table, p); break;
            case 12: effect = lid_melt(uv, source, s, u, p); break;
            case 13: effect = lid_ripple(uv, source, pyramid, s, u, p); break;
            case 15: effect = lid_curtain(uv, source, pyramid, s, u, p); break;
            case 16: effect = lid_ghost(uv, source, pyramid, s, u, p); break;
            case 17: effect = lid_seam_onset(lid_roll(uv, source, pyramid, s, u, p), uv, source, s, p); break;
            case 18: effect = lid_seam_onset(lid_shutter(uv, source, pyramid, s, u, p), uv, source, s, p); break;
            case 19: effect = lid_seam_onset(lid_flex(uv, source, pyramid, s, u, p), uv, source, s, p); break;
            default: effect = lid_fade(uv, source, s, p); break;
        }
        // Fade in over 5 % of progress from where the session's first frame was drawn (0 unless
        // the source's first picture came late), over whatever lies under the layer.
        float alpha = smoothstep(u.fadeStart, u.fadeStart + 0.05f, p);
        return float4(effect.rgb * alpha, alpha);
    }
    """#
}
