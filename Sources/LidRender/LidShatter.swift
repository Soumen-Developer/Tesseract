import Foundation
import simd

/// The Shatter effect's shards, laid out on the CPU once per frame and handed to the shader as
/// `LidShards` in `buffer(1)` of `lid_fragment` (the buffer Tesseract Fold uses for its wireframe;
/// each pipeline reads only its own layout).
///
/// - 36 Voronoi seeds on a 9 × 4 grid, each jittered by up to ±0.3 of a cell from the cell's
///   centre: enough to look random, little enough that every shard stays local (within 0.75 of a
///   cell's diagonal of its seed, bounded by its eight grid neighbours:
///   `testShatterShardsAreLocal`). In reference pixels (the output scaled to a 1912 px height), so
///   both modes crack alike. The jitter is fixed: the same desktop always breaks the same way.
/// - Each shard falls toward the hinge by `p² · (0.5 + r) · height` and turns about its seed by
///   `(2r' − 1) · 40 · p` degrees (r, r' fixed per shard, 0…1).
/// - Each shard's eight cracks (the bisectors with its grid neighbours) as a unit normal and a
///   distance from the seed: a point q (relative to the seed) is inside when
///   `distance − dot(q, normal) ≥ 0` for all eight, and the smallest value is its distance to the
///   nearest crack. A missing neighbour (at the screen's edge) is a crack too far away to cut.
///
/// Working these out here keeps the shader free of per-pixel hashing, square roots and most
/// trigonometry: a pixel reads a few shards and does eight multiply-adds per shard it tests.
public enum LidShatter {
    public static let columns = 9
    public static let rows = 4
    public static let shardCount = columns * rows
    /// `LidShards` in `LidShaders.source`: 36 × (seed x, seed y, fall, sin of the turn), then for
    /// each shard its eight cracks as (normal x, normal y, distance) floats, six words per shard.
    public static let wordCount = shardCount + shardCount * 6
    public static let bufferLength = wordCount * MemoryLayout<SIMD4<Float>>.stride
    /// The distance of a crack that never cuts (no neighbour on that side).
    static let noCrack: Float = 1e9

    /// The eight grid neighbours, as (column, row) offsets, in the order the cracks are stored:
    /// the four sides first (they cut most), so a point outside usually fails early.
    static let neighbours: [(Int, Int)] = [(0, -1), (-1, 0), (1, 0), (0, 1), (-1, -1), (1, -1), (-1, 1), (1, 1)]

    /// Fixed per-shard random numbers in 0..<1: jitter x, jitter y, fall, turn.
    static let randoms: [SIMD4<Float>] = (0..<shardCount).map { index in
        SIMD4(unit(index, 1), unit(index, 2), unit(index, 3), unit(index, 4))
    }

    /// A deterministic number in 0..<1 for (index, salt): a 64-bit integer mix (SplitMix64).
    static func unit(_ index: Int, _ salt: UInt64) -> Float {
        var z = UInt64(index) &* 0x9E37_79B9_7F4A_7C15 &+ salt &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Float(z >> 40) / Float(1 << 24)
    }

    /// The screen in reference pixels: the output scaled to a 1912 px height.
    static func screen(resolution: SIMD2<Float>) -> SIMD2<Float> {
        let height = max(resolution.y, 1)
        return SIMD2(max(resolution.x, 1) / height * 1912, 1912)
    }

    /// Shard `index`'s seed (row-major: index = row · 9 + column), in reference pixels.
    public static func seed(_ index: Int, resolution: SIMD2<Float>) -> SIMD2<Float> {
        let cell = screen(resolution: resolution) / SIMD2(Float(columns), Float(rows))
        let grid = SIMD2(Float(index % columns), Float(index / columns))
        let r = randoms[index]
        return (grid + 0.5 + 0.6 * (SIMD2(r.x, r.y) - 0.5)) * cell
    }

    /// Writes this frame's `LidShards` into `words` (at least `wordCount` elements). No allocation.
    public static func write(progress: Float, resolution: SIMD2<Float>, into words: UnsafeMutablePointer<SIMD4<Float>>) {
        let p = min(max(progress, 0), 1)
        let height = screen(resolution: resolution).y
        words.advanced(by: shardCount).withMemoryRebound(to: Float.self, capacity: shardCount * 24) { floats in
            for index in 0..<shardCount {
                let r = randoms[index]
                let (i, j) = (index % columns, index / columns)
                let own = seed(index, resolution: resolution)
                let angle = (2 * r.w - 1) * 40 * p * .pi / 180
                words[index] = SIMD4(own.x, own.y, p * p * (0.5 + r.z) * height, sin(angle))
                for k in 0..<neighbours.count {
                    let (ni, nj) = (i + neighbours[k].0, j + neighbours[k].1)
                    let base = index * 24 + k * 3
                    guard ni >= 0, nj >= 0, ni < columns, nj < rows else {
                        floats[base] = 0
                        floats[base + 1] = 0
                        floats[base + 2] = noCrack
                        continue
                    }
                    let axis = seed(nj * columns + ni, resolution: resolution) - own
                    let length = simd_length(axis)
                    floats[base] = axis.x / length
                    floats[base + 1] = axis.y / length
                    floats[base + 2] = 0.5 * length
                }
            }
        }
    }
}
