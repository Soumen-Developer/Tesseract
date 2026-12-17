import CoreGraphics
import Foundation
import SwiftUI

/// How the island moves between two shapes, after the iPhone's Dynamic Island: the black shape
/// springs from the notch (width, height and the lower corners together) and the content follows a
/// beat later, fading in from a blur and a slightly smaller scale; on the way back the content fades
/// first and the shape springs back with less bounce. With Reduce Motion: a short ease and fades only.
/// Pure values; `IslandWindowController` applies them.
struct IslandMotion: Equatable {
    enum Curve: Equatable {
        case spring(response: Double, dampingFraction: Double)
        case easeInOut(duration: Double)
        case easeOut(duration: Double)

        var animation: Animation {
            switch self {
            case let .spring(response, damping): return .spring(response: response, dampingFraction: damping)
            case let .easeInOut(duration): return .easeInOut(duration: duration)
            case let .easeOut(duration): return .easeOut(duration: duration)
            }
        }
    }

    /// The shape's size and corner morph.
    let shape: Curve
    /// The shape waits this long (collapse: the content fades first).
    let shapeDelay: TimeInterval
    /// The outgoing content's fade.
    let contentOut: Curve
    /// The incoming content's fade, blur and scale.
    let contentIn: Curve
    /// The incoming content waits this long after the transition starts (the shape leads).
    let contentInDelay: TimeInterval
    /// Incoming content starts this blurred (points); outgoing content leaves half as blurred.
    let contentBlur: CGFloat
    /// Incoming content starts at this scale, anchored at the top.
    let contentScale: CGFloat
    /// When the panel takes the target's exact frame, from the transition's start: the spring has
    /// settled to well under a point by then (see `IslandMotionTests`).
    let settle: TimeInterval
    /// Room the panel keeps beside and below the shape during the transition, for the overshoot.
    let overshootMargin: CGFloat

    static let expand = IslandMotion(
        shape: .spring(response: 0.42, dampingFraction: 0.78), shapeDelay: 0,
        contentOut: .easeOut(duration: 0.12), contentIn: .spring(response: 0.36, dampingFraction: 1),
        contentInDelay: 0.1, contentBlur: 8, contentScale: 0.92, settle: 0.65, overshootMargin: 12)

    static let collapse = IslandMotion(
        shape: .spring(response: 0.36, dampingFraction: 0.9), shapeDelay: 0.06,
        contentOut: .easeOut(duration: 0.12), contentIn: .spring(response: 0.36, dampingFraction: 1),
        contentInDelay: 0.16, contentBlur: 8, contentScale: 0.92, settle: 0.6, overshootMargin: 0)

    static let reduced = IslandMotion(
        shape: .easeInOut(duration: 0.2), shapeDelay: 0,
        contentOut: .easeOut(duration: 0.12), contentIn: .easeInOut(duration: 0.2),
        contentInDelay: 0, contentBlur: 0, contentScale: 1, settle: 0.25, overshootMargin: 0)

    /// Growing (or the same size: a content swap) expands; shrinking collapses.
    static func between(from: CGSize, to: CGSize, reduceMotion: Bool) -> IslandMotion {
        if reduceMotion { return .reduced }
        return to.width * to.height >= from.width * from.height ? .expand : .collapse
    }

    var shapeAnimation: Animation { shape.animation.delay(shapeDelay) }
    var contentInAnimation: Animation { contentIn.animation.delay(contentInDelay) }
}

/// The panel's frames for one transition. The window server doesn't pass clicks through the panel's
/// clear pixels (gate G2), so outside a transition the panel is exactly the drawn shape. During one
/// it covers everything the shape crosses: the union of where it is and where it goes (plus room
/// around the target for the overshoot), and the shape moves inside it. At the settle it takes the target's frame,
/// which the shape already fills.
struct IslandTransitionPlan: Equatable {
    /// The panel's frame from the start of the transition to its settle.
    let transitionFrame: CGRect
    /// The panel's frame after the settle: exactly the target shape.
    let finalFrame: CGRect
    let motion: IslandMotion

    /// The panel gets smaller at the settle (so the hover area is replaced then).
    var shrinksAtSettle: Bool {
        finalFrame.width < transitionFrame.width || finalFrame.height < transitionFrame.height
    }

    /// - Parameters:
    ///   - panel: the panel's frame now, if it is on screen. Mid-transition that is the previous
    ///     transition's frame, so an interrupted transition carries on from wherever the shape is.
    ///   - from: the shape the island was showing or heading for; sets the direction.
    ///   - to: the target shape's frame (top-centred on the same anchor as `from`).
    static func plan(panel: CGRect?, from: CGRect, to: CGRect, reduceMotion: Bool) -> IslandTransitionPlan {
        let motion = IslandMotion.between(from: from.size, to: to.size, reduceMotion: reduceMotion)
        let m = motion.overshootMargin
        // The room surrounds only the target (so interruptions don't pile it up), beside and below
        // only: the top is the screen edge.
        let room = CGRect(x: to.minX - m, y: to.minY - m, width: to.width + 2 * m, height: to.height + m)
        let transition = (panel ?? from).union(room)
        return IslandTransitionPlan(transitionFrame: transition, finalFrame: to, motion: motion)
    }
}
