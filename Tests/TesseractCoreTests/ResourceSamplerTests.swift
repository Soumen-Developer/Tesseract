import XCTest
@testable import TesseractCore

final class ResourceSamplerTests: XCTestCase {
    func testSamplerReportsMemory() {
        let s = ResourceSampler()
        let first = s.sample()
        XCTAssertEqual(first.cpuPercent, 0)
        XCTAssertGreaterThan(first.residentBytes, 1_000_000)
        var x = 0.0
        for i in 0..<2_000_000 { x += Double(i).squareRoot() }
        XCTAssertGreaterThan(x, 0)
        let second = s.sample()
        XCTAssertGreaterThanOrEqual(second.cpuPercent, 0)
        XCTAssertGreaterThan(second.residentBytes, 1_000_000)
    }
}
