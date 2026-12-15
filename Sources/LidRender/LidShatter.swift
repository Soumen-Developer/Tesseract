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
/// trigonometry.
///
/// The shards are drawn as triangles (`geometry(resolution:)`): each shard's cell, cut by its
/// eight cracks and by the screen's edge (one output pixel wider, for the edge's anti-aliasing),
/// is a convex polygon fixed for a given size, fanned into triangles in shard-local reference
/// pixels and listed back to front (rows top to bottom, each row right to left), so the blend
/// lays the lower, then left, shards in front, as the per-pixel search ordered them.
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

    /// Shard `index`'s polygon: its cell (where it is nearer its own seed than any of its eight
    /// neighbours') clipped to the screen grown by `margin` on every side, relative to its seed,
    /// counter-clockwise or clockwise, convex. Reference pixels.
    static func polygon(_ index: Int, resolution: SIMD2<Float>, margin: Float) -> [SIMD2<Float>] {
        let screen = screen(resolution: resolution)
        let own = seed(index, resolution: resolution)
        let low = SIMD2<Float>(repeating: -margin) - own, high = screen + margin - own
        var polygon = [SIMD2(low.x, low.y), SIMD2(high.x, low.y), SIMD2(high.x, high.y), SIMD2(low.x, high.y)]
        let (i, j) = (index % columns, index / columns)
        for offset in neighbours {
            let (ni, nj) = (i + offset.0, j + offset.1)
            guard ni >= 0, nj >= 0, ni < columns, nj < rows else { continue }
            let axis = seed(nj * columns + ni, resolution: resolution) - own
            let length = simd_length(axis)
            let normal = axis / length, distance = 0.5 * length
            // Keep where distance − dot(x, normal) ≥ 0 (Sutherland–Hodgman against one plane).
            var clipped: [SIMD2<Float>] = []
            for k in polygon.indices {
                let a = polygon[k], b = polygon[(k + 1) % polygon.count]
                let da = distance - simd_dot(a, normal), db = distance - simd_dot(b, normal)
                if da >= 0 { clipped.append(a) }
                if (da >= 0) != (db >= 0) { clipped.append(a + (b - a) * (da / (da - db))) }
            }
            polygon = clipped
        }
        return polygon
    }

    /// The draw order, back to front: rows top to bottom, and in each row right to left (the
    /// lower row, then the left shard, is in front).
    static let drawOrder: [Int] = (0..<rows).flatMap { j in (0..<columns).reversed().map { j * columns + $0 } }

    /// Every shard's polygon as a triangle list, back to front: (x, y) relative to the shard's
    /// seed in reference pixels, the shard's index, 0. Fixed for a given size (cache it).
    public static func geometry(resolution: SIMD2<Float>) -> [SIMD4<Float>] {
        let height = max(resolution.y, 1)
        // One output pixel, in reference pixels.
        let margin = 1912 / height
        var corners: [SIMD4<Float>] = []
        corners.reserveCapacity(shardCount * 30)
        for index in drawOrder {
            let polygon = polygon(index, resolution: resolution, margin: margin)
            guard polygon.count >= 3 else { continue }
            for k in 1..<(polygon.count - 1) {
                for corner in [polygon[0], polygon[k], polygon[k + 1]] {
                    corners.append(SIMD4(corner.x, corner.y, Float(index), 0))
                }
            }
        }
        return corners
    }
}
