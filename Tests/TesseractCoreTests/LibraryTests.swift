import AVFoundation
import ImageIO
import UniformTypeIdentifiers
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
        let copies = try badCopies()
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(copies[0]), encoding: .utf8), "garbage")
    }

    /// Each unreadable library is put aside under its own name (an earlier copy is never
    /// overwritten), and only the newest `badCopyLimit` are kept.
    func testBadCopiesAreNotOverwrittenAndAreCapped() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "legacy".write(to: root.appendingPathComponent("library.json.bad"), atomically: true, encoding: .utf8)
        for n in 1...(VideoLibrary.badCopyLimit + 2) {
            try "garbage \(n)".write(to: root.appendingPathComponent("library.json"), atomically: true, encoding: .utf8)
            XCTAssertEqual(VideoLibrary(root: root).items, [])
        }
        let copies = try badCopies()
        XCTAssertEqual(copies.count, VideoLibrary.badCopyLimit)
        XCTAssertFalse(copies.contains("library.json.bad"), "the oldest (the legacy copy first) go")
        let kept = try copies.map { try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }
        XCTAssertEqual(kept, (3...(VideoLibrary.badCopyLimit + 2)).map { "garbage \($0)" }, "the newest, in order")
    }

    /// An entry this build can't read (a newer version's, say) isn't shown, but it, and keys and a
    /// `kind` this build doesn't know on the entries it reads, survive a save.
    func testEntriesAndKeysFromANewerVersionSurviveASave() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID()
        let future = UUID()
        let json = """
        [{"addedAt":818317471.8,"duration":30.5,"fileName":"A.mov","id":"\(id.uuidString)","kind":"hologram",
          "name":"a","pixelHeight":1440,"pixelWidth":2560,"thumbnailName":"A.jpg","loop":{"from":1,"to":2.5}},
         {"id":"\(future.uuidString)","kind":"scene","sceneFile":"s.scene","layers":[1,true,null,"x"]}]
        """
        try json.write(to: root.appendingPathComponent("library.json"), atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: root.appendingPathComponent("A.mov").path, contents: Data())
        let lib = VideoLibrary(root: root)
        XCTAssertEqual(lib.items.map(\.id), [id], "only the entry this build reads is shown")
        lib.rename(id, to: "renamed")   // saves
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: root.appendingPathComponent("library.json"))) as? [[String: Any]])
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(saved[0]["name"] as? String, "renamed")
        XCTAssertEqual(saved[0]["kind"] as? String, "hologram", "a kind this build doesn't know stays")
        XCTAssertEqual((saved[0]["loop"] as? [String: Any])?["to"] as? Double, 2.5, "unknown keys stay")
        XCTAssertEqual(saved[1]["id"] as? String, future.uuidString, "the unreadable entry stays")
        XCTAssertEqual(saved[1]["sceneFile"] as? String, "s.scene")
        XCTAssertEqual((saved[1]["layers"] as? [Any])?.count, 4)
        XCTAssertEqual(VideoLibrary(root: root).items.map(\.name), ["renamed"])
        XCTAssertTrue(try badCopies().isEmpty, "nothing was lost, so nothing was put aside")
    }

    private func badCopies() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("library.json.bad") }.sorted()
    }

    /// One malformed entry is left out, not the whole library; it is kept in the file as it was.
    func testOneBadEntryKeepsTheRest() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let good = VideoItem(id: UUID(), name: "good", fileName: "good.mov", thumbnailName: "good.jpg", pixelWidth: 1920,
                             pixelHeight: 1080, duration: 5, addedAt: Date())
        FileManager.default.createFile(atPath: root.appendingPathComponent("good.mov").path, contents: Data())
        let encoded = try XCTUnwrap(String(data: try JSONEncoder().encode([good]), encoding: .utf8))
        let json = encoded.dropLast() + #",{"id":"not-a-uuid","name":3}]"#
        try json.write(to: root.appendingPathComponent("library.json"), atomically: true, encoding: .utf8)
        let lib = VideoLibrary(root: root)
        XCTAssertEqual(lib.items.map(\.id), [good.id])
        lib.rename(good.id, to: "still good")   // saves
        XCTAssertEqual(VideoLibrary(root: root).items.map(\.name), ["still good"])
        let saved = try String(contentsOf: root.appendingPathComponent("library.json"), encoding: .utf8)
        XCTAssertTrue(saved.contains("not-a-uuid"), "the malformed entry is written back as it was")
    }

    /// A library rewritten because media went missing is copied aside first if it holds entries
    /// this build can't read.
    func testRewriteWithUnreadEntriesKeepsACopy() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let gone = VideoItem(id: UUID(), name: "gone", fileName: "gone.mov", thumbnailName: "gone.jpg", pixelWidth: 1920,
                             pixelHeight: 1080, duration: 5, addedAt: Date())
        let encoded = try XCTUnwrap(String(data: try JSONEncoder().encode([gone]), encoding: .utf8))
        let json = encoded.dropLast() + #",{"id":"not-a-uuid","name":3}]"#
        try json.write(to: root.appendingPathComponent("library.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(VideoLibrary(root: root).items, [])
        let copies = try badCopies()
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(copies[0]), encoding: .utf8), String(json))
        let saved = try String(contentsOf: root.appendingPathComponent("library.json"), encoding: .utf8)
        XCTAssertFalse(saved.contains("gone.mov"))
        XCTAssertTrue(saved.contains("not-a-uuid"))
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

    // MARK: - Pictures

    /// A `width` × `height` picture, left half red and right half blue, written as `type`, with an
    /// optional EXIF orientation. Nil (the caller skips) if this Mac can't write `type`.
    private func makePicture(name: String, type: UTType, width: Int, height: Int,
                             orientation: Int? = nil) throws -> URL? {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let url = dir.appendingPathComponent(name)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            return nil
        }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return url
    }

    /// The stored file's pixels as decoded, without applying any orientation: (width, height, RGBA at (x, y)).
    private func rawPixel(_ url: URL, x: Int, y: Int) throws -> (width: Int, height: Int, rgba: [UInt8]) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        XCTAssertTrue(drawn)
        let offset = (y * image.width + x) * 4   // row 0 is the top row in memory
        return (image.width, image.height, Array(pixels[offset..<offset + 4]))
    }

    func testImportPictureMakesItemAndThumbnail() async throws {
        let lib = VideoLibrary(root: root)
        // PNG, optimized: downsampled to maxLongSide and stored as HEIC (or JPEG without a HEIC encoder).
        let png = try XCTUnwrap(try makePicture(name: "wide.png", type: .png, width: 400, height: 200))
        let a = try await lib.importPicture(from: png, optimize: true, maxLongSide: 100)
        XCTAssertEqual(a.kind, .image)
        XCTAssertTrue(a.isPicture)
        XCTAssertEqual(a.name, "wide")
        XCTAssertEqual(a.duration, 0)
        XCTAssertEqual(a.pixelWidth, 100)
        XCTAssertEqual(a.pixelHeight, 50)
        let stored = lib.fileURL(for: a)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stored.path))
        let storedType = CGImageSourceCreateWithURL(stored as CFURL, nil).flatMap { CGImageSourceGetType($0) } as String?
        XCTAssertTrue(storedType == UTType.heic.identifier || storedType == UTType.jpeg.identifier,
                      "optimized pictures are HEIC (JPEG fallback), got \(storedType ?? "nil")")
        XCTAssertEqual(try rawPixel(stored, x: 0, y: 0).width, 100)
        let thumb = lib.thumbnailURL(for: a)
        XCTAssertTrue(FileManager.default.fileExists(atPath: thumb.path), "a thumbnail, like a video's")
        XCTAssertNotEqual(thumb, stored)

        // HEIC, not optimized: the original is copied byte for byte.
        guard let heic = try makePicture(name: "photo.heic", type: .heic, width: 64, height: 48) else {
            throw XCTSkip("no HEIC encoder on this Mac")
        }
        let b = try await lib.importPicture(from: heic, optimize: false, maxLongSide: 100)
        XCTAssertEqual(b.kind, .image)
        XCTAssertEqual(try Data(contentsOf: lib.fileURL(for: b)), try Data(contentsOf: heic))
        XCTAssertEqual(b.pixelWidth, 64)
        XCTAssertEqual(b.pixelHeight, 48)
        XCTAssertTrue(FileManager.default.fileExists(atPath: lib.thumbnailURL(for: b).path))

        XCTAssertEqual(VideoLibrary(root: root).items, [a, b], "persisted with their kind")
        // `importItem` routes by type.
        let c = try await lib.importItem(from: png, optimize: false, maxLongSide: 1000, progress: { _ in })
        XCTAssertEqual(c.kind, .image)
        XCTAssertEqual(c.pixelWidth, 400)
        lib.remove(a.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stored.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: thumb.path))
    }

    func testImportPictureAppliesExifOrientation() async throws {
        // Stored 40 × 20 (red left, blue right) with orientation 6: shown turned 90° clockwise,
        // 20 wide and 40 tall, red on top.
        let url = try XCTUnwrap(try makePicture(name: "turned.jpg", type: .jpeg, width: 40, height: 20, orientation: 6))
        let lib = VideoLibrary(root: root)
        let item = try await lib.importPicture(from: url, optimize: true, maxLongSide: 1000)
        XCTAssertEqual(item.pixelWidth, 20)
        XCTAssertEqual(item.pixelHeight, 40)
        // The optimized copy has the turn baked in (its pixels are upright, no orientation needed).
        let top = try rawPixel(lib.fileURL(for: item), x: 10, y: 3)
        let bottom = try rawPixel(lib.fileURL(for: item), x: 10, y: 36)
        XCTAssertEqual(top.width, 20)
        XCTAssertEqual(top.height, 40)
        XCTAssertGreaterThan(Int(top.rgba[0]), 180, "red on top: \(top.rgba)")
        XCTAssertLessThan(Int(top.rgba[2]), 80)
        XCTAssertGreaterThan(Int(bottom.rgba[2]), 180, "blue at the bottom: \(bottom.rgba)")
        XCTAssertLessThan(Int(bottom.rgba[0]), 80)
        // Not optimized: the original is kept, and its size is the size as shown.
        let copy = try await lib.importPicture(from: url, optimize: false, maxLongSide: 1000)
        XCTAssertEqual(copy.pixelWidth, 20)
        XCTAssertEqual(copy.pixelHeight, 40)
    }

    func testImportRejectsNonImageAsPicture() async throws {
        let txt = dir.appendingPathComponent("notes.txt")
        try "hello".write(to: txt, atomically: true, encoding: .utf8)
        let lib = VideoLibrary(root: root)
        do {
            _ = try await lib.importPicture(from: txt, optimize: true, maxLongSide: 1000)
            XCTFail("expected notAnImage")
        } catch LibraryError.notAnImage(let name) {
            XCTAssertEqual(name, "notes.txt")
            XCTAssertEqual(LibraryError.notAnImage(name).errorDescription,
                           "\u{201C}notes.txt\u{201D} isn't a picture Tesseract can open.")
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        XCTAssertTrue(files.filter { $0 != "library.json" }.isEmpty, "no files left behind: \(files)")
        XCTAssertTrue(lib.items.isEmpty)
    }

    func testOldLibraryJSONDecodesAsVideo() throws {
        let old = #"[{"addedAt":818317471.8,"duration":30.8,"fileName":"A.mov","id":"790A0523-4494-4436-8443-78D13A205D48","name":"wallpaper","pixelHeight":1440,"pixelWidth":2560,"thumbnailName":"A.jpg"}]"#
        let items = try JSONDecoder().decode([VideoItem].self, from: Data(old.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].kind, .video)
        XCTAssertFalse(items[0].isPicture)
        XCTAssertEqual(items[0].name, "wallpaper")
        // An unknown kind (a newer version's) also reads as a video, not a failed library.
        let future = old.replacingOccurrences(of: #""name""#, with: #""kind":"hologram","name""#)
        XCTAssertEqual(try JSONDecoder().decode([VideoItem].self, from: Data(future.utf8))[0].kind, .video)
        // A picture round-trips.
        var picture = items[0]
        picture.kind = .image
        let again = try JSONDecoder().decode(VideoItem.self, from: JSONEncoder().encode(picture))
        XCTAssertEqual(again, picture)
        // And through a library on disk.
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: root.appendingPathComponent("library.json"))
        FileManager.default.createFile(atPath: root.appendingPathComponent("A.mov").path, contents: Data())
        XCTAssertEqual(VideoLibrary(root: root).items.first?.kind, .video)
    }

    func testPictureStillIsTheStoredPicture() async throws {
        let png = try XCTUnwrap(try makePicture(name: "p.png", type: .png, width: 32, height: 16))
        let lib = VideoLibrary(root: root)
        let item = try await lib.importPicture(from: png, optimize: true, maxLongSide: 1000)
        let still = try await lib.stillFrameURL(for: item)
        XCTAssertEqual(still, lib.fileURL(for: item), "the lock screen shows the stored picture itself")
        XCTAssertTrue(WallpaperOwnership.isOwnedImage(still, libraryRoot: lib.root),
                      "so restoring knows it is Tesseract's, not the user's original")
    }
}
