import Foundation

/// Joins the helper's stdout reads into whole lines. A read can end mid-line; the rest of the line
/// arrives in the next one. Handles `\n` and `\r\n`, drops empty lines.
public struct LineSplitter {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ data: Data) -> [String] {
        buffer.append(data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            var line = buffer[buffer.startIndex..<newline]
            buffer = Data(buffer[buffer.index(after: newline)...])
            if line.last == 0x0D { line = line.dropLast() }
            if line.isEmpty { continue }
            lines.append(String(decoding: line, as: UTF8.self))
        }
        return lines
    }
}
