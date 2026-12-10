import Foundation
import simd

/// The Tesseract Fold effect's wireframe, projected on the CPU once per frame (32 segments) and
/// handed to the shader as `LidFold` (`buffer(1)` of `lid_fragment`).
///
/// - The 16 vertices of the 4D hypercube {−1, 1}⁴ turn in the x–w plane by `π/2 · p`, are
///   projected to 3D in perspective along w, seen from a fixed slant (plus a slow spin with
///   time), then projected to the screen in perspective.
/// - The figure is centred at the iris centre `C = (0.5, 0.6)` (top-left UV), and its size is
///   `0.45 · R · p`, R the distance from C to the farthest corner, in output pixels.
/// - Each end carries a tone (0 cyan … 1 violet, from the vertex's w after the turn) and a
///   brightness (nearer edges are brighter); the shader interpolates both along the segment.
public enum LidTesseract {
    /// Segments in the buffer: a hypercube has 32 edges.
    public static let maxSegments = 32
    /// `LidFold` in `LidShaders.source`: two float4 headers, then 32 × (two float4).
    public static let bufferLength = (2 + 2 * maxSegments) * MemoryLayout<SIMD4<Float>>.stride

    /// The brand gradient, gamma-encoded (the shader blends in gamma space): #3EF2FF → #9B5CFF.
    public static let cyan = SIMD3<Float>(0x3E, 0xF2, 0xFF) / 255
    public static let violet = SIMD3<Float>(0x9B, 0x5C, 0xFF) / 255

    /// Vertex i's coordinates are bit k of i → ±1 on axis k (x, y, z, w).
    public static let vertices: [SIMD4<Float>] = (0..<16).map { i in
        SIMD4<Float>((0..<4).map { (i >> $0) & 1 == 1 ? 1 : -1 })
    }

    /// The 32 edges: vertex pairs that differ on exactly one axis.
    public static let edges: [(Int, Int)] = {
        var list: [(Int, Int)] = []
        for i in 0..<16 {
            for axis in 0..<4 where i & (1 << axis) == 0 { list.append((i, i | (1 << axis))) }
        }
        return list
    }()

    /// One projected edge: its ends in output pixels (top-left origin), each end's tone and
    /// brightness.
    public struct Segment: Equatable {
        public var a: SIMD2<Float>
        public var b: SIMD2<Float>
        public var toneA: Float
        public var toneB: Float
        public var brightnessA: Float
        public var brightnessB: Float
    }

    /// The figure's centre in output pixels.
    public static func center(resolution: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(0.5, 0.6) * resolution
    }

    /// R: the distance from the centre to the farthest corner, in output pixels.
    public static func farthestCorner(resolution: SIMD2<Float>) -> Float {
        let c = center(resolution: resolution)
        return simd_length(simd_max(c, resolution - c))
    }

    /// The 32 edges at progress `p` (none at p ≤ 0).
    public static func segments(progress p: Float, time: Float, resolution: SIMD2<Float>) -> [Segment] {
        guard p > 0, resolution.x > 0, resolution.y > 0 else { return [] }
        let p = min(p, 1)
        let c = center(resolution: resolution)
        let size = 0.45 * farthestCorner(resolution: resolution) * p
        // The fold: x–w turn by π/2 · p.
        let fold = Float.pi / 2 * p
        let (cf, sf) = (cos(fold), sin(fold))
        // A fixed slant so the cube reads as 3D, and a slow spin while the lid is held.
        let yaw: Float = 0.55 + 0.18 * time + 0.5 * p
        let pitch: Float = 0.42
        let (cy, sy) = (cos(yaw), sin(yaw))
        let (cp, sp) = (cos(pitch), sin(pitch))
        // Perspective distances along w (4D → 3D) and z (3D → 2D).
        let wDistance: Float = 3
        let zDistance: Float = 5
        // The cube at w = 1 projects 1.5× larger (k = 3 / 2), and its slanted corners reach
        // about √3 out: scaled so the whole figure spans about `size` from the centre.
        let normalise: Float = 1 / (1.5 * 2.05)

        struct Projected { var xy: SIMD2<Float>; var tone: Float; var depth: Float }
        let projected: [Projected] = vertices.map { v in
            let x = v.x * cf - v.w * sf
            let w = v.x * sf + v.w * cf
            let k = wDistance / (wDistance - w)
            var q = SIMD3<Float>(x, v.y, v.z) * k
            // Yaw about y, then pitch about x.
            q = SIMD3(q.x * cy + q.z * sy, q.y, -q.x * sy + q.z * cy)
            q = SIMD3(q.x, q.y * cp - q.z * sp, q.y * sp + q.z * cp)
            let s = zDistance / (zDistance - q.z)
            // Screen y grows downward.
            let xy = c + SIMD2(q.x, -q.y) * s * normalise * size
            return Projected(xy: xy, tone: (w + 1) / 2, depth: q.z)
        }
        return edges.map { (i, j) in
            let a = projected[i], b = projected[j]
            func brightness(_ depth: Float) -> Float { 0.55 + 0.45 * min(max((depth + 2.2) / 4.4, 0), 1) }
            return Segment(a: a.xy, b: b.xy, toneA: min(max(a.tone, 0), 1), toneB: min(max(b.tone, 0), 1),
                           brightnessA: brightness(a.depth), brightnessB: brightness(b.depth))
        }
    }

    /// The `LidFold` buffer for this frame: `bounds` (min x, min y, max x, max y of the glow, in
    /// output pixels), `info` (segment count, …), then per segment `ends` (a.xy, b.xy) and `tone`
    /// (tone a, tone b, brightness a, brightness b). Count 0 (an empty buffer) at p ≤ 0.
    public static func buffer(progress p: Float, time: Float, resolution: SIMD2<Float>) -> [SIMD4<Float>] {
        var words = [SIMD4<Float>](repeating: .zero, count: 2 + 2 * maxSegments)
        let list = segments(progress: p, time: time, resolution: resolution)
        guard !list.isEmpty else { return words }
        // The glow fades out within about 16 reference pixels (`lid_tesseract_fold`).
        let margin = 24 * resolution.y / 1912
        var low = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
        var high = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)
        for (n, segment) in list.prefix(maxSegments).enumerated() {
            low = simd_min(low, simd_min(segment.a, segment.b))
            high = simd_max(high, simd_max(segment.a, segment.b))
            words[2 + 2 * n] = SIMD4(segment.a.x, segment.a.y, segment.b.x, segment.b.y)
            words[3 + 2 * n] = SIMD4(segment.toneA, segment.toneB, segment.brightnessA, segment.brightnessB)
        }
        words[0] = SIMD4(low.x - margin, low.y - margin, high.x + margin, high.y + margin)
        words[1] = SIMD4(Float(min(list.count, maxSegments)), 0, 0, 0)
        return words
    }
}
