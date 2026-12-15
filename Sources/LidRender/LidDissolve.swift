import Metal

/// Pixel Dissolve's per-frame block table: for every 48-reference-pixel block a cell can belong
/// to (or fall from, up to 13 rows above the top edge, the farthest fall), its fall `q` and a link
/// to the nearest block above it in the same column that is mid-fall. A compute pass
/// (`lid_dissolve_table`) fills it once per frame, with the same arithmetic the shader used per
/// pixel, so a pixel reads its own block and walks only the blocks mid-fall above it instead of
/// hashing up to 13 blocks.
///
/// The grid's columns and rows (`LidDissolveGrid` in `LidShaders.source`) go in the shared
/// `buffer(1)` words, the table in `buffer(2)`.
enum LidDissolve {
    struct Grid: Equatable {
        var columns: Int32
        var rows: Int32
        var firstColumn: Int32
        var firstRow: Int32
        var progress: Float

        /// Bytes in the table: a float2 per block.
        var tableLength: Int { Int(columns) * Int(rows) * MemoryLayout<SIMD2<Float>>.stride }
    }

    /// `Grid`'s size and its `progress` offset, read by `LidDissolveGrid`'s `static_assert`s.
    static let gridLength = MemoryLayout<Grid>.size
    static let gridProgressOffset = MemoryLayout<Grid>.offset(of: \.progress) ?? -1

    /// The farthest fall (0.3 of the height) spans at most 12 blocks; one more for the cell's half.
    static let rowsAboveTop = 14

    /// The blocks the shader can index at this size, with a block of margin on every side (the
    /// shader clamps too). Block x is counted from the hinge's centre, block y upward from the
    /// bottom edge (all negative), as in `lid_pixel_dissolve`.
    static func grid(resolution: SIMD2<Float>, progress: Float) -> Grid {
        let width = max(resolution.x, 1), height = max(resolution.y, 1)
        let block = 48 * height / 1912
        let anchor = (0.5 * width).rounded(.down)
        let firstColumn = Int32((-anchor / block).rounded(.down)) - 1
        let lastColumn = Int32(((width - anchor) / block).rounded(.down)) + 1
        let firstRow = Int32((-height / block).rounded(.down)) - Int32(rowsAboveTop)
        return Grid(columns: lastColumn - firstColumn + 1, rows: -firstRow, firstColumn: firstColumn,
                    firstRow: firstRow, progress: min(max(progress, 0), 1))
    }

    /// Writes `grid` as `LidDissolveGrid` at the start of `words`. No allocation.
    static func write(_ grid: Grid, into words: UnsafeMutablePointer<SIMD4<Float>>) {
        UnsafeMutableRawPointer(words).storeBytes(of: grid, as: Grid.self)
    }

    /// Encodes the table's compute pass (one thread per column) into `commandBuffer`.
    static func encodeTable(_ grid: Grid, into table: MTLBuffer, commandBuffer: MTLCommandBuffer,
                            kernel: MTLComputePipelineState) -> Bool {
        guard let compute = commandBuffer.makeComputeCommandEncoder() else { return false }
        var shaderGrid = grid
        compute.label = "Tesseract lid dissolve table"
        compute.setComputePipelineState(kernel)
        compute.setBuffer(table, offset: 0, index: 0)
        compute.setBytes(&shaderGrid, length: MemoryLayout<Grid>.stride, index: 1)
        compute.dispatchThreads(MTLSize(width: Int(grid.columns), height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: min(Int(grid.columns), 64), height: 1, depth: 1))
        compute.endEncoding()
        return true
    }
}
