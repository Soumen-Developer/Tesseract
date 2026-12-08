import Foundation
import TesseractCore

/// The uniforms as the shader sees them: `DesktopFoldUniforms` plus the drawable size in pixels.
/// Layout matches `FoldUniforms` in `FoldShader.source` (uint, float, float, pad, float2 = 24 bytes).
struct FoldShaderUniforms {
    var effect: UInt32
    var progress: Float
    var blur: Float
    var padding: Float = 0
    var resolution: SIMD2<Float>

    init(_ uniforms: DesktopFoldUniforms, resolution: SIMD2<Float>) {
        effect = uniforms.effect
        progress = uniforms.progress
        blur = uniforms.blur
        self.resolution = resolution
    }
}

/// Metal source for the full-desktop fold overlay, compiled once at run time
/// (`device.makeLibrary(source:options:)`). Written fresh for Tesseract; Mac Duo (MIT) was the
/// visual reference only.
///
/// A single full-screen triangle samples the captured desktop texture (linear filtering). UV has a
/// top-left origin. Effects, by `effect` index (the `DesktopFoldUniforms` contract, never renumber):
/// - 0 duo: UV scaled toward the hinge (bottom centre, UV (0.5, 1.0)) by 1 / (1 + 0.25 p), so the
///   picture grows from the bottom edge; colour darkened by (1 - 0.5 p).
/// - 1 fade: colour mixed toward black by p.
/// - 2 iris: a circle centred at UV (0.5, 0.6) (40 % of the height from the bottom, like the
///   wallpaper-only iris) with radius (1 - p) x the distance from the centre to the farthest
///   screen corner, measured in pixels so it stays a circle (no corner clips near p = 0), with a
///   soft edge of about 1.5 px; black outside.
enum FoldShader {
    static let vertexFunction = "fold_vertex"
    static let fragmentFunction = "fold_fragment"

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct FoldUniforms {
        uint effect;        // 0 duo, 1 fade, 2 iris
        float progress;     // 0...1
        float blur;         // 1 when the source was blurred (informational here)
        float padding;
        float2 resolution;  // drawable size in pixels
    };

    struct FoldVertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex FoldVertexOut fold_vertex(uint vid [[vertex_id]]) {
        // (0,0), (2,0), (0,2): one triangle covering the whole viewport.
        float2 pos = float2(float((vid << 1) & 2), float(vid & 2));
        FoldVertexOut out;
        out.position = float4(pos * 2.0 - 1.0, 0.0, 1.0);
        out.uv = float2(pos.x, 1.0 - pos.y);
        return out;
    }

    fragment float4 fold_fragment(FoldVertexOut in [[stage_in]],
                                  texture2d<float> source [[texture(0)]],
                                  constant FoldUniforms &u [[buffer(0)]]) {
        constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
        float p = clamp(u.progress, 0.0, 1.0);
        float2 uv = in.uv;

        if (u.effect == 0) {
            float2 hinge = float2(0.5, 1.0);
            uv = hinge + (uv - hinge) / (1.0 + 0.25 * p);
            float3 color = source.sample(linearSampler, uv).rgb * (1.0 - 0.5 * p);
            return float4(color, 1.0);
        }
        if (u.effect == 1) {
            float3 color = mix(source.sample(linearSampler, uv).rgb, float3(0.0), p);
            return float4(color, 1.0);
        }
        float2 pixel = uv * u.resolution;
        float2 center = float2(0.5, 0.6) * u.resolution;
        float2 farthestCorner = max(center, u.resolution - center);
        float radius = (1.0 - p) * length(farthestCorner);
        float inside = 1.0 - smoothstep(radius - 0.75, radius + 0.75, distance(pixel, center));
        float3 color = source.sample(linearSampler, uv).rgb * inside;
        return float4(color, 1.0);
    }
    """
}
