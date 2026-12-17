import XCTest
import CoreGraphics
@testable import Island

/// The island's motion: the spring and timing values, and the panel frames a transition uses.
final class IslandMotionTests: XCTestCase {
    private let notch = CGSize(width: 179, height: 32)
    private let compact = CGSize(width: 259, height: 32)
    private let popup = CGSize(width: 299, height: 58)
    private let expanded = CGSize(width: 360, height: 152)
    private let anchor = CGPoint(x: 735, y: 956)

    private func frame(_ size: CGSize) -> CGRect {
        CGRect(x: anchor.x - size.width / 2, y: anchor.y - size.height, width: size.width, height: size.height)
    }

    // MARK: - Motion parameters

    func testExpandIsABouncySpringWithContentABeatBehind() {
        let m = IslandMotion.between(from: notch, to: expanded, reduceMotion: false)
        XCTAssertEqual(m, .expand)
        XCTAssertEqual(m.shape, .spring(response: 0.42, dampingFraction: 0.78))
        XCTAssertEqual(m.shapeDelay, 0, "the shape leads")
        XCTAssertTrue((0.08...0.12).contains(m.contentInDelay), "content follows a beat later")
        XCTAssertEqual(m.contentOut, .easeOut(duration: 0.12))
        XCTAssertEqual(m.contentBlur, 8)
        XCTAssertEqual(m.contentScale, 0.92)
        XCTAssertGreaterThan(m.overshootMargin, 0, "room for the overshoot")
    }

    func testCollapseIsStifferAndLetsTheContentGoFirst() {
        let m = IslandMotion.between(from: expanded, to: compact, reduceMotion: false)
        XCTAssertEqual(m, .collapse)
        XCTAssertEqual(m.shape, .spring(response: 0.36, dampingFraction: 0.9))
        guard case let .spring(_, collapseDamping) = m.shape,
              case let .spring(_, expandDamping) = IslandMotion.expand.shape else { return XCTFail() }
        XCTAssertGreaterThan(collapseDamping, expandDamping, "less bounce on the way back")
        XCTAssertGreaterThan(m.shapeDelay, 0, "the content starts fading before the shape moves")
        XCTAssertLessThan(m.shapeDelay, 0.12)
        XCTAssertGreaterThan(m.contentInDelay, m.shapeDelay, "incoming content still follows the shape")
    }

    func testDirectionFollowsTheArea() {
        XCTAssertEqual(IslandMotion.between(from: notch, to: compact, reduceMotion: false), .expand)
        XCTAssertEqual(IslandMotion.between(from: compact, to: popup, reduceMotion: false), .expand)
        XCTAssertEqual(IslandMotion.between(from: popup, to: compact, reduceMotion: false), .collapse)
        XCTAssertEqual(IslandMotion.between(from: compact, to: notch, reduceMotion: false), .collapse)
        XCTAssertEqual(IslandMotion.between(from: popup, to: popup, reduceMotion: false), .expand,
                       "a content swap in the same shape")
    }

    func testReduceMotionIsAShortEaseWithFadesOnly() {
        for (a, b) in [(notch, expanded), (expanded, notch)] {
            let m = IslandMotion.between(from: a, to: b, reduceMotion: true)
            XCTAssertEqual(m, .reduced)
            XCTAssertEqual(m.shape, .easeInOut(duration: 0.2))
            XCTAssertEqual(m.shapeDelay, 0)
            XCTAssertEqual(m.contentInDelay, 0)
            XCTAssertEqual(m.contentBlur, 0)
            XCTAssertEqual(m.contentScale, 1)
            XCTAssertEqual(m.overshootMargin, 0, "no bounce, so no room for one")
            XCTAssertEqual(m.settle, 0.25)
        }
    }

    /// The settle time is when the panel snaps to the final shape, so the spring must be done by
    /// then: its envelope over the largest change (notch to the open island with a timer row,
    /// 154 pt) is under a quarter point. And the overshoot fits in the margin.
    func testSettleComesAfterTheSpringIsDone() {
        let distance: Double = 154
        for m in [IslandMotion.expand, .collapse] {
            guard case let .spring(response, zeta) = m.shape else { return XCTFail() }
            let omega = 2 * Double.pi / response
            let envelope = distance * exp(-zeta * omega * (m.settle - m.shapeDelay)) / (1 - zeta * zeta).squareRoot()
            XCTAssertLessThan(envelope, 0.25, "\(m): \(envelope) pt left at the settle")
            let overshoot = distance * exp(-zeta * Double.pi / (1 - zeta * zeta).squareRoot())
            XCTAssertLessThanOrEqual(overshoot, Double(max(m.overshootMargin, 0.5)), "\(m): overshoot \(overshoot) pt")
        }
        XCTAssertEqual(IslandMotion.expand.settle, 0.65)
        XCTAssertEqual(IslandMotion.collapse.settle, 0.6)
    }

    // MARK: - Panel frames

    func testGrowingHoldsTheTargetPlusOvershootRoomThenSettlesOnTheTarget() {
        let plan = IslandTransitionPlan.plan(panel: frame(notch), from: frame(notch), to: frame(expanded),
                                             reduceMotion: false)
        let m = IslandMotion.expand.overshootMargin
        XCTAssertEqual(plan.motion, .expand)
        XCTAssertEqual(plan.transitionFrame, CGRect(x: frame(expanded).minX - m, y: frame(expanded).minY - m,
                                                    width: expanded.width + 2 * m, height: expanded.height + m))
        XCTAssertEqual(plan.transitionFrame.maxY, anchor.y, "the top stays at the screen edge")
        XCTAssertEqual(plan.transitionFrame.midX, anchor.x, "centred on the notch")
        XCTAssertEqual(plan.finalFrame, frame(expanded))
        XCTAssertTrue(plan.shrinksAtSettle, "the overshoot room goes at the settle")
    }

    func testShrinkingHoldsTheLargerFrameUntilTheSettle() {
        let plan = IslandTransitionPlan.plan(panel: frame(expanded), from: frame(expanded), to: frame(compact),
                                             reduceMotion: false)
        XCTAssertEqual(plan.motion, .collapse)
        XCTAssertEqual(plan.transitionFrame, frame(expanded), "the union of the two shapes")
        XCTAssertEqual(plan.finalFrame, frame(compact))
        XCTAssertTrue(plan.shrinksAtSettle)
    }

    func testAnInterruptedTransitionGrowsFromTheCurrentPanel() {
        // notch -> expanded, interrupted by a pop-up before it settled: the panel still covers the
        // open island and its overshoot room, so the shape can carry on from wherever it is.
        let first = IslandTransitionPlan.plan(panel: frame(notch), from: frame(notch), to: frame(expanded),
                                              reduceMotion: false)
        let second = IslandTransitionPlan.plan(panel: first.transitionFrame, from: frame(expanded), to: frame(popup),
                                               reduceMotion: false)
        XCTAssertEqual(second.motion, .collapse)
        XCTAssertTrue(second.transitionFrame.contains(first.transitionFrame), "never smaller mid-flight")
        XCTAssertEqual(second.transitionFrame, first.transitionFrame.union(frame(popup)))
        XCTAssertEqual(second.finalFrame, frame(popup))
    }

    func testNotOnScreenStartsFromTheFromShape() {
        let plan = IslandTransitionPlan.plan(panel: nil, from: frame(notch), to: frame(compact), reduceMotion: true)
        XCTAssertEqual(plan.transitionFrame, frame(compact))
        XCTAssertEqual(plan.finalFrame, frame(compact))
        XCTAssertFalse(plan.shrinksAtSettle, "growing without overshoot room keeps the hover area")
    }

    /// Interrupting one expand with another doesn't pile margin on margin: the room surrounds only
    /// the target.
    func testRepeatedInterruptionsDoNotGrowTheMargin() {
        let m = IslandMotion.expand.overshootMargin
        let withTimer = CGSize(width: 360, height: 186)
        var panel = frame(notch)
        var from = frame(notch)
        for size in [compact, popup, expanded, withTimer] {
            let plan = IslandTransitionPlan.plan(panel: panel, from: from, to: frame(size), reduceMotion: false)
            XCTAssertEqual(plan.motion, .expand)
            panel = plan.transitionFrame
            from = frame(size)
        }
        XCTAssertEqual(panel, CGRect(x: frame(withTimer).minX - m, y: frame(withTimer).minY - m,
                                     width: withTimer.width + 2 * m, height: withTimer.height + m))
        XCTAssertEqual(panel.maxY, anchor.y, "the top stays at the screen edge")
    }
}
