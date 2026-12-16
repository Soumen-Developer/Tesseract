import XCTest
@testable import Island

final class LineSplitterTests: XCTestCase {
    func testLineSplitterJoinsPartialReads() {
        var s = LineSplitter()
        XCTAssertEqual(s.append(Data("{\"a\":".utf8)), [])
        XCTAssertEqual(s.append(Data("1}\n{\"b\"".utf8)), ["{\"a\":1}"])
        XCTAssertEqual(s.append(Data(":2}\n".utf8)), ["{\"b\":2}"])
    }

    func testCRLFAndEmptyLines() {
        var s = LineSplitter()
        XCTAssertEqual(s.append(Data("one\r\n\r\n\ntwo\n".utf8)), ["one", "two"])
        XCTAssertEqual(s.append(Data("tail".utf8)), [], "an unfinished line waits")
    }
}
