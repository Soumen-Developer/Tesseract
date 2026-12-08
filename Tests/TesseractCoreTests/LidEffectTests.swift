import XCTest
@testable import TesseractCore

final class LidEffectTests: XCTestCase {
    private let contractOrder: [LidEffect] = [
        .duo, .fade, .iris, .tilt, .warp, .hologram, .blinds, .eventHorizon, .tesseractFold, .glassPlane,
        .matrixRain, .pixelDissolve, .melt, .ripple, .shatter, .curtain, .ghost, .roll, .shutter, .flex,
    ]

    func testTwentyCasesInContractOrder() {
        XCTAssertEqual(LidEffect.allCases.count, 20)
        XCTAssertEqual(LidEffect.allCases, contractOrder)
        for (index, effect) in contractOrder.enumerated() {
            XCTAssertEqual(effect.rawValue, index, "\(effect)")
            XCTAssertEqual(LidEffect(rawValue: index), effect)
        }
    }

    func testEveryCaseIsDescribed() {
        for e in LidEffect.allCases {
            XCTAssertFalse(e.title.isEmpty, "\(e)")
            XCTAssertFalse(e.summary.isEmpty, "\(e)")
            XCTAssertFalse(e.symbol.isEmpty, "\(e)")
            XCTAssertTrue(e.summary.hasSuffix("."), "\(e) summary is one sentence")
        }
        XCTAssertEqual(LidEffect.duo.summary, "Your desktop shrinks into the hinge as the lid closes.")
        XCTAssertEqual(Set(LidEffect.allCases.map(\.title)).count, 20)
    }

    func testGroups() {
        XCTAssertEqual(LidEffectGroup.classic.effects,
                       [.duo, .ghost, .roll, .shutter, .flex, .fade, .iris, .tilt, .glassPlane, .curtain, .blinds])
        XCTAssertEqual(LidEffectGroup.sciFi.effects, [.warp, .hologram, .eventHorizon, .tesseractFold, .matrixRain])
        XCTAssertEqual(LidEffectGroup.playful.effects, [.pixelDissolve, .melt, .ripple, .shatter])
        for group in LidEffectGroup.allCases {
            XCTAssertFalse(group.title.isEmpty)
            for e in group.effects { XCTAssertEqual(e.group, group, "\(e)") }
        }
        XCTAssertEqual(LidEffectGroup.allCases.flatMap(\.effects).count, 20)
    }

    func testCodableUsesStableNames() throws {
        let data = try JSONEncoder().encode([LidEffect.duo, .eventHorizon, .flex])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"["duo","eventHorizon","flex"]"#)
        for e in LidEffect.allCases {
            let round = try JSONDecoder().decode(LidEffect.self, from: JSONEncoder().encode(e))
            XCTAssertEqual(round, e)
            XCTAssertEqual(LidEffect(name: e.name), e)
        }
        XCTAssertThrowsError(try JSONDecoder().decode(LidEffect.self, from: Data(#""nope""#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(LidEffect.self, from: Data("3".utf8)))
    }

    func testLegacyPresetsMap() {
        for p in WallpaperLidPreset.allCases { XCTAssertEqual(LidEffect(p).name, p.rawValue) }
        for p in DesktopLidPreset.allCases { XCTAssertEqual(LidEffect(p).name, p.rawValue) }
    }
}
