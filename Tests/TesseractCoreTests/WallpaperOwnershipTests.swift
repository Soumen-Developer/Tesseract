import XCTest
@testable import TesseractCore

final class WallpaperOwnershipTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/tmp/tess-lib-test/Library")

    func testLibraryStillIsOwned() {
        XCTAssertTrue(WallpaperOwnership.isOwnedImage(root.appendingPathComponent("A-still.jpg"), libraryRoot: root))
    }
    func testThumbnailNotOwned() {
        XCTAssertFalse(WallpaperOwnership.isOwnedImage(root.appendingPathComponent("A.jpg"), libraryRoot: root))
    }
    func testStillOutsideRootNotOwned() {
        XCTAssertFalse(WallpaperOwnership.isOwnedImage(URL(fileURLWithPath: "/tmp/other/A-still.jpg"), libraryRoot: root))
    }
    func testLiveWallpaperPathOwned() {
        let p = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LiveWallpaper/still.jpg")
        XCTAssertTrue(WallpaperOwnership.isOwnedImage(p, libraryRoot: root))
    }
    func testSystemPictureNotOwned() {
        XCTAssertFalse(WallpaperOwnership.isOwnedImage(URL(fileURLWithPath: "/System/Library/Desktop Pictures/x.heic"), libraryRoot: root))
    }
    func testLibraryPictureIsOwned() {
        XCTAssertTrue(WallpaperOwnership.isOwnedImage(root.appendingPathComponent("A-picture.heic"), libraryRoot: root))
        XCTAssertFalse(WallpaperOwnership.isOwnedImage(URL(fileURLWithPath: "/tmp/other/A-picture.heic"), libraryRoot: root))
    }
}
