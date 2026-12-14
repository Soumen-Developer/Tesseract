import XCTest
@testable import TesseractCore

final class SlideshowTests: XCTestCase {
    /// A seeded generator, so a shuffle is repeatable.
    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testSlideshowShuffleCoversAllItemsBeforeRepeating() {
        let pool = (0..<7).map { _ in UUID() }
        for seed in UInt64(1)...20 {
            var rng = SplitMix(state: seed)
            var deck = SlideshowDeck()
            var current: UUID? = pool[0]
            var shown: [UUID] = []
            // The first round leaves out the item on screen (pool[0]); then full rounds.
            for _ in 0..<(pool.count - 1 + pool.count * 3) {
                let next = deck.next(after: current, pool: pool, shuffle: true, using: &rng)
                XCTAssertNotNil(next)
                XCTAssertNotEqual(next, current, "never the same item twice in a row (seed \(seed))")
                shown.append(next!)
                current = next
            }
            let first = shown.prefix(pool.count - 1)
            XCTAssertEqual(Set(first), Set(pool.dropFirst()), "the first round is everything but the item on screen (seed \(seed))")
            for round in 0..<3 {
                let start = pool.count - 1 + round * pool.count
                let slice = shown[start..<(start + pool.count)]
                XCTAssertEqual(Set(slice), Set(pool), "round \(round + 1) shows every item once (seed \(seed))")
            }
        }
    }

    func testShuffleFollowsPoolChanges() {
        var rng = SplitMix(state: 7)
        var deck = SlideshowDeck()
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        var current: UUID? = a
        let first = deck.next(after: current, pool: [a, b, c], shuffle: true, using: &rng)!
        current = first
        // c is removed and d added mid-round: c never comes, d joins the round in progress.
        var rest: [UUID] = []
        for _ in 0..<3 {
            current = deck.next(after: current, pool: [a, b, d], shuffle: true, using: &rng)
            rest.append(current!)
        }
        XCTAssertFalse(rest.contains(c))
        XCTAssertTrue(rest.contains(d), "a new item is shown within the round it joined")
        XCTAssertEqual(Set(rest.prefix(2)).count, 2, "no repeats within the round")
        // One item: it stays. None: nil.
        XCTAssertEqual(deck.next(after: a, pool: [a], shuffle: true, using: &rng), a)
        XCTAssertNil(deck.next(after: a, pool: [], shuffle: true, using: &rng))
    }

    func testInOrderWrapsAndStartsAtTheFirst() {
        var deck = SlideshowDeck()
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(deck.next(after: a, pool: [a, b, c], shuffle: false), b)
        XCTAssertEqual(deck.next(after: c, pool: [a, b, c], shuffle: false), a)
        XCTAssertEqual(deck.next(after: nil, pool: [a, b, c], shuffle: false), a)
        XCTAssertEqual(deck.next(after: UUID(), pool: [a, b, c], shuffle: false), a, "not in the pool: the first")
    }

    func testPoolIsTheChosenItemsOrTheWholeLibrary() {
        let a = UUID(), b = UUID(), c = UUID(), gone = UUID()
        var s = SlideshowSettings()
        XCTAssertEqual(s.pool(library: [a, b, c]), [a, b, c], "no choice: the whole library")
        s.items = [c, gone, a]
        XCTAssertEqual(s.pool(library: [a, b, c]), [c, a], "the chosen items still in the library, in their order")
        s.items = [gone]
        XCTAssertEqual(s.pool(library: [a, b, c]), [a, b, c], "none left: the whole library")
    }

    func testRotateChoicesIncludeOneAndThreeMinutes() {
        XCTAssertEqual(SlideshowSettings.intervalChoices, [0, 1, 3, 5, 15, 30, 60])
    }
}
