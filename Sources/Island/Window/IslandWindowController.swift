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

/// What one panel draws; the panel's frame always matches it.
@MainActor
final class IslandPanelContent: ObservableObject {
    @Published var shape: IslandShapeState = .none
    /// The shape is filled clear instead of black: Hidden (`notch`), once the panel has shrunk to it.
    @Published var clear = false
}

/// One island panel for one placement. The panel is sized to the shape it shows (so it never blocks
/// clicks on the menu bar beyond the drawn island) and ordered out when nothing is drawn. It changes
/// only when the controller calls `show`; nothing here runs on its own.
@MainActor
final class IslandWindowController {
    /// The frame animation on a state change.
    static let resizeDuration: TimeInterval = 0.25

    let placement: IslandPlacement
    let layout: IslandLayout
    let panel: IslandPanel
    let host: IslandHostingView<IslandRootView>
    private let content = IslandPanelContent()
    private let ordersFront: Bool
    private(set) var shape: IslandShapeState = .none
    /// Whether the panel is meant to be on screen (tests never order it front).
    private(set) var isShown = false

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
    }

    /// Shows `shape`: resizes the panel to it (animated when already on screen), or orders the panel
    /// out for `.none`. The same shape again does nothing.
    func show(_ shape: IslandShapeState, animated: Bool) {
        guard shape != self.shape else { return }
        let old = self.shape
        self.shape = shape
        guard shape != .none else {
            if ordersFront { panel.orderOut(nil) }
            isShown = false
            islandWindowLog.info("panel \(self.layout.screenID, privacy: .public) \(String(describing: old), privacy: .public) -> none: ordered out")
            return
        }
        let target = layout.frame(for: shape)
        let oldSize = layout.size(for: old)
        // After a shrink the hover area is replaced once the window has its new size: the animation is
        // asynchronous, and a reset against the old, larger rect could still think the cursor is inside.
        let shrinks = target.width < oldSize.width || target.height < oldSize.height
        content.shape = shape
        // Hidden draws nothing; it turns clear only after shrinking, so the island still visibly
        // shrinks into the notch. Any other shape is black from the start.
        if shape != .notch, content.clear { content.clear = false }
        if ordersFront, animated, isShown, panel.isVisible {
            let host = self.host
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.resizeDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(target, display: true)
            } completionHandler: { [weak self, weak host] in
                MainActor.assumeIsolated {
                    if shrinks { host?.resetHoverArea() }
                    if let self, self.shape == .notch, !self.content.clear { self.content.clear = true }
                }
            }
        } else {
            panel.setFrame(target, display: ordersFront)
            if shrinks { host.resetHoverArea() }
            if shape == .notch { content.clear = true }
        }
        if !isShown {
            isShown = true
            if ordersFront { panel.orderFrontRegardless() }
        }
        islandWindowLog.info("""
            panel \(self.layout.screenID, privacy: .public) \(String(describing: old), privacy: .public) -> \
            \(String(describing: shape), privacy: .public) frame=\(Self.describe(target), privacy: .public)
            """)
    }

    /// The panel's frame while shown, else nil.
    var shownFrame: CGRect? { isShown ? panel.frame : nil }

    func close() {
        panel.orderOut(nil)
        panel.close()
        isShown = false
    }

    private static func describe(_ r: CGRect) -> String {
        String(format: "%.1f,%.1f %.1fx%.1f", r.minX, r.minY, r.width, r.height)
    }
}
