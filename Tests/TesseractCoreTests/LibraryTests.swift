import AVFoundation
import ImageIO
import XCTest
@testable import TesseractCore

@MainActor
final class LibraryTests: XCTestCase {
    private var dir: URL!
    private var root: URL { dir.appendingPathComponent("Library") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tess-lib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeSource(name: String = "src.mov") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try TestVideo.make(at: url, width: 320, height: 180, fps: 10, seconds: 1, withAudio: false)
        return url
    }

    func testImportAddsItemThumbnailAndPersists() async throws {
        let lib = VideoLibrary(root: root)
        let item = try await lib.importVideo(from: try makeSource(), optimize: false, maxLongSide: 1280, progress: { _ in })
        XCTAssertEqual(lib.items.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: lib.thumbnailURL(for: item).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: lib.fileURL(for: item).path))
        let reloaded = VideoLibrary(root: root)
        XCTAssertEqual(reloaded.items, [item])
    }

    func testImportRejectsNonVideoAndLeavesNoFiles() async throws {
        let txt = dir.appendingPathComponent("x.txt")
        try "hello".write(to: txt, atomically: true, encoding: .utf8)
        let lib = VideoLibrary(root: root)
        do {
            _ = try await lib.importVideo(from: txt, optimize: false, maxLongSide: 1280, progress: { _ in })
            XCTFail("expected notPlayable")
        } catch LibraryError.notPlayable {
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        XCTAssertFalse(files.contains { $0.hasSuffix(".mov") || $0.hasSuffix(".partial") })
        XCTAssertTrue(lib.items.isEmpty)
    }

    func testCorruptJSONRecovers() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "garbage".write(to: root.appendingPathComponent("library.json"), atomically: true, encoding: .utf8)
        let lib = VideoLibrary(root: root)
        XCTAssertEqual(lib.items, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("library.json.bad").path))
    }

    func testMissingFileEntriesDropped() async throws {
        let lib = VideoLibrary(root: root)
        let item = try await lib.importVideo(from: try makeSource(), optimize: false, maxLongSide: 1280, progress: { _ in })
        try FileManager.default.removeItem(at: lib.fileURL(for: item))
        XCTAssertTrue(VideoLibrary(root: root).items.isEmpty)
    }

    func testRemovingCurrentSelection() async throws {
        let lib = VideoLibrary(root: root)
        let a = try await lib.importVideo(from: try makeSource(name: "a.mov"), optimize: false, maxLongSide: 1280, progress: { _ in })
        let b = try await lib.importVideo(from: try makeSource(name: "b.mov"), optimize: false, maxLongSide: 1280, progress: { _ in })
        XCTAssertEqual(lib.next(after: nil), a.id)
        XCTAssertEqual(lib.next(after: a.id), b.id)
        XCTAssertEqual(lib.next(after: b.id), a.id)
        lib.remove(a.id)
        XCTAssertEqual(lib.next(after: a.id), b.id)
        XCTAssertEqual(lib.next(after: b.id), b.id)
        lib.remove(b.id)
        XCTAssertNil(lib.next(after: b.id))
        XCTAssertNil(lib.next(after: nil))
    }

    func testImportWithoutOptimizeCopiesOriginal() async throws {
        let src = try makeSource()
        let lib = VideoLibrary(root: root)
        let item = try await lib.importVideo(from: src, optimize: false, maxLongSide: 1280, progress: { _ in })
        let a = try Data(contentsOf: src)
        let b = try Data(contentsOf: lib.fileURL(for: item))
        XCTAssertEqual(a, b)
        XCTAssertEqual(item.pixelWidth, 320)
        XCTAssertEqual(item.pixelHeight, 180)
    }

    func testNextAfterWithThreeItems() async throws {
        let lib = VideoLibrary(root: root)
        let a = try await lib.importVideo(from: try makeSource(name: "a.mov"), optimize: false, maxLongSide: 1280, progress: { _ in })
        let b = try await lib.importVideo(from: try makeSource(name: "b.mov"), optimize: false, maxLongSide: 1280, progress: { _ in })
        let c = try await lib.importVideo(from: try makeSource(name: "c.mov"), optimize: false, maxLongSide: 1280, progress: { _ in })
        XCTAssertEqual(lib.next(after: b.id), c.id)
        XCTAssertEqual(lib.next(after: c.id), a.id)
    }

    func testMidImportFailureLeavesNoFiles() async throws {
        let lib = VideoLibrary(root: root)
        lib.thumbnailMaker = { _, _, _ in throw CocoaError(.fileWriteUnknown) }
        do {
            _ = try await lib.importVideo(from: try makeSource(), optimize: false, maxLongSide: 1280, progress: { _ in })
            XCTFail("expected thumbnailFailed")
        } catch LibraryError.thumbnailFailed {
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        XCTAssertFalse(files.contains { $0.hasSuffix(".mov") || $0.hasSuffix(".partial") || $0.hasSuffix(".jpg") })
        XCTAssertTrue(lib.items.isEmpty)
    }

    func testStalePartialFilesRemovedOnLoad() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let stale = root.appendingPathComponent("x.mov.partial")
        try Data([1]).write(to: stale)
        _ = VideoLibrary(root: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }

    func testStillFrameWritten() async throws {
        let lib = VideoLibrary(root: root)
        let item = try await lib.importVideo(from: try makeSource(), optimize: false, maxLongSide: 1280, progress: { _ in })
        let still = try await lib.stillFrameURL(for: item)
        XCTAssertEqual(still.lastPathComponent, "\(item.id.uuidString)-still.jpg")
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(still as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, item.pixelWidth)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, item.pixelHeight)
        // Second call reuses the existing file.
        let modified = try FileManager.default.attributesOfItem(atPath: still.path)[.modificationDate] as? Date
        let again = try await lib.stillFrameURL(for: item)
        XCTAssertEqual(again, still)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: still.path)[.modificationDate] as? Date, modified)
        // remove() deletes the still too.
        lib.remove(item.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: still.path))
    }
}
