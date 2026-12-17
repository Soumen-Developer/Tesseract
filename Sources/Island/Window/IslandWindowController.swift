import AppKit
import SwiftUI
import OSLog
import TesseractCore

let islandWindowLog = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "island")

/// What the island draws on one screen. `none` shows no panel (and so takes no hover or clicks);
/// `notch` is a clear panel over the notch: nothing drawn, but it takes hover and clicks.
/// `expandedWithTimer` is the open island with a track and a running timer: a timer row taller.
enum IslandShapeState: Equatable {
    case none, notch, compact, popup, expanded, expandedWithTimer

    /// Hidden is the notch itself, drawn clear (a pill isn't shown at all). On a screen showing a
    /// full-screen app, Hidden and Compact show no panel; pop-ups and the open island still show.
    /// `timerRow`: the open island shows Now Playing and a timer row below it.
    static func drawn(_ presentation: IslandPresentation, isPill: Bool, fullScreen: Bool,
                      timerRow: Bool = false) -> IslandShapeState {
        switch presentation {
        case .expanded: return timerRow ? .expandedWithTimer : .expanded
        case .popup: return .popup
        case .compact: return fullScreen ? .none : .compact
        case .hidden: return (isPill || fullScreen) ? .none : .notch
        }
    }
}

/// The island's sizes for one placement, in points. Each shape hangs from the same top-centre anchor
/// (the notch's top centre, or the pill anchor), and the panel is sized to the shape it shows.
struct IslandLayout: Equatable {
    /// Compact adds at most this much on each side of the notch.
    static let compactSide: CGFloat = 40
    /// A pop-up is a little wider than compact.
    static let popupSide: CGFloat = 60
    /// On a notch, a pop-up also drops this far below it for its line (the notch hides anything drawn
    /// level with it, and the side slots are too narrow for a line of text).
    static let popupDrop: CGFloat = 26
    static let expandedWidth: CGFloat = 360
    /// How far the open island drops below the notch.
    static let expandedDrop: CGFloat = 120
    /// The timer row below Now Playing in the open island.
    static let timerRowHeight: CGFloat = 34
    /// A pill (no notch) is drawn as if it had a notch of this size.
    static let pillBase = CGSize(width: 180, height: 32)

    let screenID: String
    let isPill: Bool
    /// The notch, or the pill's stand-in for it.
    let base: CGSize
    /// The top-centre anchor in screen coordinates (AppKit: origin bottom-left, y up).
    let top: CGPoint

    init(placement: IslandPlacement) {
        switch placement {
        case let .notch(id, rect):
            screenID = id; isPill = false; base = rect.size
            top = CGPoint(x: rect.midX, y: rect.maxY)
        case let .pill(id, topCenter):
            screenID = id; isPill = true; base = Self.pillBase
            top = topCenter
        }
    }

    func size(for state: IslandShapeState) -> CGSize {
        let expanded = CGSize(width: max(Self.expandedWidth, base.width + 2 * Self.compactSide),
                              height: base.height + Self.expandedDrop)
        switch state {
        case .none: return .zero
        case .notch: return base
        case .compact: return CGSize(width: base.width + 2 * Self.compactSide, height: base.height)
        case .popup: return CGSize(width: min(expanded.width, base.width + 2 * Self.popupSide),
                                   height: isPill ? base.height : base.height + Self.popupDrop)
        case .expanded: return expanded
        case .expandedWithTimer: return CGSize(width: expanded.width, height: expanded.height + Self.timerRowHeight)
        }
    }

    /// The panel's frame for a shape: top-centred on the anchor.
    func frame(for state: IslandShapeState) -> CGRect {
        let size = size(for: state)
        return CGRect(x: top.x - size.width / 2, y: top.y - size.height, width: size.width, height: size.height)
    }

    /// Corner radii: a notch shape is square at the top (flush with the screen edge) and rounded
    /// below; a pill is rounded all round.
    func radii(for state: IslandShapeState) -> (top: CGFloat, bottom: CGFloat) {
        let bottom: CGFloat
        switch state {
        case .none, .notch, .compact: bottom = isPill ? base.height / 2 : 10
        case .popup: bottom = isPill ? base.height / 2 : 12
        case .expanded, .expandedWithTimer: bottom = 22
        }
        return (isPill ? bottom : 0, bottom)
    }
}

/// What one panel draws. Outside a transition the panel's frame is exactly this shape; during one
/// the panel is larger (`IslandTransitionPlan`) and the shape springs inside it, top-centred.
@MainActor
final class IslandPanelContent: ObservableObject {
    /// The shape the content is laid out for.
    @Published var shape: IslandShapeState = .none
    /// What the content shows; set with the shape, so it changes inside the transition's animation
    /// (the controller's own `IslandViewState.presentation` changes without one).
    @Published var presentation: IslandPresentation = .hidden
    /// The drawn shape's size and lower and upper corner radii, animated by the transition.
    @Published var size: CGSize = .zero
    @Published var topRadius: CGFloat = 0
    @Published var bottomRadius: CGFloat = 0
    /// 0 while nothing is shown (a pill fades as it shrinks before it is ordered out).
    @Published var opacity: Double = 0
    /// The shape is filled clear instead of black: Hidden (`notch`), once a shrink into it settled.
    @Published var clear = false
    /// The motion of the transition in flight (the content's fade, blur and scale follow it).
    @Published var motion: IslandMotion = .expand

    /// Identifies what the content shows: a new value fades the old content out and the new in. The
    /// open island with or without its timer row is the same content (the row comes and goes inside it).
    var contentKey: String { Self.contentKey(shape, presentation) }

    static func contentKey(_ shape: IslandShapeState, _ presentation: IslandPresentation) -> String {
        switch shape {
        case .none, .notch: return "none"
        case .compact: return presentation == .compact(.timer) ? "compact.timer" : "compact.nowPlaying"
        case .expanded, .expandedWithTimer: return "expanded"
        case .popup:
            if case let .popup(alert) = presentation { return "popup.\(alert)" }
            return "popup"
        }
    }
}

/// One island panel for one placement. Outside a transition the panel is sized to the shape it
/// shows (so it never blocks clicks on the menu bar beyond the drawn island) and ordered out when
/// nothing is drawn. A state change springs the drawn shape inside a panel that covers both shapes,
/// then gives the panel the new shape's exact frame (ruling R9; there is no window-frame animation).
/// It changes only when the controller calls `show`; the one-shot settle runs only during a transition.
@MainActor
final class IslandWindowController {
    let placement: IslandPlacement
    let layout: IslandLayout
    let panel: IslandPanel
    let host: IslandHostingView<IslandRootView>
    let content = IslandPanelContent()
    private let ordersFront: Bool
    private(set) var shape: IslandShapeState = .none
    /// Whether the panel is meant to be on screen (tests never order it front). A collapse to
    /// nothing keeps it on screen until its settle.
    private(set) var isShown = false
    /// The transition's settle: one-shot, replaced by the next transition.
    private var settleTimer: Timer?
    /// Read at each transition.
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Test hook: run transitions although the panel is never ordered front.
    var animatesOffscreenForTesting = false

    init(placement: IslandPlacement, actions: IslandViewState, orderFront: Bool) {
        self.placement = placement
        ordersFront = orderFront
        layout = IslandLayout(placement: placement)
        let start = layout.frame(for: .notch)
        panel = IslandPanel(contentRect: start)
        host = IslandHostingView(rootView: IslandRootView(content: content, state: actions, layout: layout))
        host.frame = CGRect(origin: .zero, size: start.size)
        host.autoresizingMask = [.width, .height]
        host.onHover = { [weak actions] inside in actions?.onHover(inside) }
        panel.contentView = host
        host.updateTrackingAreas()
        setShape(.notch, visible: false)
    }

    /// Shows `shape` with `presentation`'s content: springs to it when the panel is on screen and
    /// `animated`, else sets it at once; `.none` orders the panel out (after its collapse when
    /// animated). The same shape and content again does nothing; the same shape with new content
    /// swaps the content in place. Without `presentation` the content stays (the open island's is
    /// always `.expanded`).
    func show(_ shape: IslandShapeState, presentation: IslandPresentation? = nil, animated: Bool) {
        var presentation = presentation ?? content.presentation
        if presentation == content.presentation, shape == .expanded || shape == .expandedWithTimer {
            presentation = .expanded
        }
        guard shape != self.shape || IslandPanelContent.contentKey(shape, presentation) != content.contentKey
        else {
            if presentation != content.presentation { content.presentation = presentation }
            return
        }
        let transitions = animated && (ordersFront || animatesOffscreenForTesting) && (isShown || shape != .none)
        guard shape != self.shape else {
            // A content swap in the same shape (one pop-up after another, Now Playing to the timer):
            // the shape and the panel stay; a pending settle stays valid.
            let motion = IslandMotion.between(from: content.size, to: content.size, reduceMotion: reduceMotion())
            if transitions {
                content.motion = motion
                withAnimation(motion.contentInAnimation) { content.presentation = presentation }
            } else {
                withoutAnimation { content.presentation = presentation }
            }
            return
        }
        let old = self.shape
        self.shape = shape
        settleTimer?.invalidate()
        settleTimer = nil
        host.transitionTarget = nil
        if transitions {
            transition(from: old, to: shape, presentation: presentation)
        } else {
            jump(from: old, to: shape, presentation: presentation)
        }
    }

    /// No animation: the panel takes the shape's frame at once.
    private func jump(from old: IslandShapeState, to shape: IslandShapeState, presentation: IslandPresentation) {
        withoutAnimation {
            content.shape = shape
            content.presentation = presentation
            setShape(shape == .none ? .notch : shape, visible: shape != .none)
            content.clear = shape == .notch
        }
        guard shape != .none else {
            orderOut(from: old)
            return
        }
        let target = layout.frame(for: shape)
        let before = isShown ? panel.frame : nil
        panel.setFrame(target, display: ordersFront)
        if let before, target.width < before.width || target.height < before.height { host.resetHoverArea() }
        orderFrontIfNeeded()
        reconcileHover()
        log(old, shape, target)
    }

    /// Ruling R9: the panel covers both shapes at once (no window animation), the shape springs inside
    /// it, and at the settle the panel takes the target's exact frame (which the shape already fills).
    private func transition(from old: IslandShapeState, to shape: IslandShapeState, presentation: IslandPresentation) {
        let drawn: IslandShapeState = shape == .none ? .notch : shape
        let from = layout.frame(for: old == .none ? .notch : old)
        let plan = IslandTransitionPlan.plan(panel: isShown ? panel.frame : nil, from: from,
                                             to: layout.frame(for: drawn), reduceMotion: reduceMotion())
        let motion = plan.motion
        withoutAnimation {
            if !isShown {
                // From nothing: start as the notch (or the pill's stand-in), invisible, and commit
                // that so the spring starts there and not from a stale frame.
                setShape(.notch, visible: false)
                content.shape = .none
            }
            content.clear = false   // black from the start, so the shape visibly moves
            content.motion = motion
        }
        if !isShown { host.layoutSubtreeIfNeeded() }
        // Until the settle, only the shape it heads for counts as the island for hover.
        host.transitionTarget = shape == .none ? .null : layout.frame(for: drawn)
        if ordersFront { panel.disableScreenUpdatesUntilFlush() }   // the frame and content together
        panel.setFrame(plan.transitionFrame, display: ordersFront)
        orderFrontIfNeeded()
        withAnimation(motion.shapeAnimation) {
            setShape(drawn, visible: shape != .none)
        }
        withAnimation(motion.contentInAnimation) {
            content.shape = shape
            content.presentation = presentation
        }
        let timer = Timer(timeInterval: motion.settle, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle(shape, plan) }
        }
        RunLoop.main.add(timer, forMode: .common)
        settleTimer = timer
        log(old, shape, plan.transitionFrame)
    }

    /// The transition to `shape` is done (a newer one would have replaced this timer).
    private func settle(_ shape: IslandShapeState, _ plan: IslandTransitionPlan) {
        settleTimer = nil
        guard shape == self.shape else { return }
        host.transitionTarget = nil
        guard shape != .none else {
            orderOut(from: shape)
            return
        }
        if ordersFront { panel.disableScreenUpdatesUntilFlush() }   // the frame and content together
        panel.setFrame(plan.finalFrame, display: ordersFront)
        // A fresh hover area for the smaller panel: no exit is sent when a window shrinks out from
        // under the cursor, so the old area could still think it is inside and swallow the next enter.
        if plan.shrinksAtSettle { host.resetHoverArea() }
        reconcileHover()
        // Hidden draws nothing, but only once the shrink into the notch has finished.
        if shape == .notch { withoutAnimation { content.clear = true } }
        islandWindowLog.info("panel \(self.layout.screenID, privacy: .public) settled frame=\(Self.describe(plan.finalFrame), privacy: .public)")
    }

    private func setShape(_ shape: IslandShapeState, visible: Bool) {
        content.size = layout.size(for: shape)
        let radii = layout.radii(for: shape)
        content.topRadius = radii.top
        content.bottomRadius = radii.bottom
        content.opacity = visible ? 1 : 0
    }

    private func orderFrontIfNeeded() {
        guard !isShown else { return }
        isShown = true
        if ordersFront { panel.orderFrontRegardless() }
    }

    /// Tell the controller where the cursor really is, now the panel has its final frame.
    private func reconcileHover() {
        guard ordersFront || animatesOffscreenForTesting else { return }
        host.reconcileHover(inside: panel.frame.includesCursor(host.mouseLocation()))
    }

    private func orderOut(from old: IslandShapeState) {
        if ordersFront { panel.orderOut(nil) }
        // No exit is sent for a window ordered out.
        if ordersFront || animatesOffscreenForTesting { host.reconcileHover(inside: false) }
        isShown = false
        islandWindowLog.info("panel \(self.layout.screenID, privacy: .public) \(String(describing: old), privacy: .public) -> none: ordered out")
    }

    private func log(_ old: IslandShapeState, _ shape: IslandShapeState, _ frame: CGRect) {
        islandWindowLog.info("""
            panel \(self.layout.screenID, privacy: .public) \(String(describing: old), privacy: .public) -> \
            \(String(describing: shape), privacy: .public) frame=\(Self.describe(frame), privacy: .public)
            """)
    }

    private func withoutAnimation(_ body: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, body)
    }

    /// The panel's frame while shown, else nil.
    var shownFrame: CGRect? { isShown ? panel.frame : nil }

    func close() {
        settleTimer?.invalidate()
        settleTimer = nil
        panel.orderOut(nil)
        panel.close()
        isShown = false
    }

    private static func describe(_ r: CGRect) -> String {
        String(format: "%.1f,%.1f %.1fx%.1f", r.minX, r.minY, r.width, r.height)
    }
}
