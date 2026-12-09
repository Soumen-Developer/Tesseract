// The Duo effect (`lid_duo`), the blur-pyramid sampler (`lid_sample`) and the pyramid downsample
// kernel (`lid_downsample`) below are ported from Mac Duo's `Sources/MacDuo/Shader.swift`: the
// default (Duo) branch of `foldEffectPixel`, `foldSample` and `foldDownsample`.
// Changes for Tesseract: renamed; Duo's Perspective is fixed at 0.5 and its Shadow at 1 (the
// owner's spec: `mix(0.30, 0.66, 0.5)` and shade `1 - 0.12 p^2 height`); the defocus comes from
// the host (Mac Duo's separate curve, `LidVisualState` in TesseractCore) and, when the host gives
// none (a negative uniform), falls back to `pow(p, 0.7)` as in Mac Duo; `lid_sample` also handles a pyramid whose level 0 is smaller
// than the source (Tesseract downscales to at most 1600 px first), blending from the sharp source
// into level 0; the uniforms are Tesseract's `LidUniforms`. The rest of this file (the vertex
// stage, the helpers, the transparent fade-in in `lid_fragment` and the Fade, Iris and Tilt
// effects) is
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
/// Effects (index → function): 0 duo (`lid_duo`, the Mac Duo port), 1 fade, 2 iris, 3 tilt;
/// every other index falls back to fade until its effect is written.
public enum LidShaders {
    public static let vertexFunction = "lid_vertex"
    public static let fragmentFunction = "lid_fragment"
    public static let downsampleFunction = "lid_downsample"
    /// Turns and scales a source picture into the surface's canvas (`LidSourceFitter`).
    public static let fitFunction = "lid_fit"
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
        float2 feather = max(grad * 0.75f, float2(1e-6f));
        float2 edge = smoothstep(-feather, feather, src) * (1.0f - smoothstep(1.0f - feather, 1.0f + feather, src));
        if (!valid) return float4(0, 0, 0, 1);
        float3 color = lid_sample(source, pyramid, s, clamp(src, 0.0f, 1.0f), sigmaUV);
        return float4(color * edge.x * edge.y * (1.0f - 0.3f * p), 1);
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
                                 constant LidUniforms& u [[buffer(0)]]) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
        float p = clamp(u.progress, 0.0f, 1.0f);
        float2 uv = in.uv;
        if (!(p > 0.0f)) return float4(0);
        float4 effect;
        switch (effectIndex) {
            case 0: effect = lid_duo(uv, source, pyramid, s, u, p); break;
            case 2: effect = lid_iris(uv, source, s, u, p); break;
            case 3: effect = lid_tilt(uv, source, pyramid, s, u, p); break;
            default: effect = lid_fade(uv, source, s, p); break;
        }
        // Fade in over 5 % of progress from where the session's first frame was drawn (0 unless
        // the source's first picture came late), over whatever lies under the layer.
        float alpha = smoothstep(u.fadeStart, u.fadeStart + 0.05f, p);
        return float4(effect.rgb * alpha, alpha);
    }
    """#
}
