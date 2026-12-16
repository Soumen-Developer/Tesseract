import AppKit
import SwiftUI
import TesseractCore

/// What the island draws on one screen. `none` draws nothing (and so takes no hover or clicks).
enum IslandShapeState: Equatable {
    case none, notch, compact, popup, expanded

    /// Hidden is the notch itself (a pill isn't shown at all). On a screen showing a full-screen app,
    /// Hidden and Compact draw nothing; pop-ups and the open island still show.
    static func drawn(_ presentation: IslandPresentation, isPill: Bool, fullScreen: Bool) -> IslandShapeState {
        switch presentation {
        case .expanded: return .expanded
        case .popup: return .popup
        case .compact: return fullScreen ? .none : .compact
        case .hidden: return (isPill || fullScreen) ? .none : .notch
        }
    }
}

/// The island's sizes for one placement, in points. The panel is sized to the expanded shape and
/// every other shape is drawn top-centred inside it.
struct IslandLayout: Equatable {
    /// Compact adds at most this much on each side of the notch.
    static let compactSide: CGFloat = 40
    /// A pop-up is a little wider than compact.
    static let popupSide: CGFloat = 60
    static let expandedWidth: CGFloat = 360
    /// How far the open island drops below the notch.
    static let expandedDrop: CGFloat = 120
    /// A pill (no notch) is drawn as if it had a notch of this size.
    static let pillBase = CGSize(width: 180, height: 32)

    let screenID: String
    let isPill: Bool
    /// The notch, or the pill's stand-in for it.
    let base: CGSize
    /// Screen coordinates (AppKit: origin bottom-left, y up).
    let panelFrame: CGRect

    init(placement: IslandPlacement) {
        let top: CGPoint
        switch placement {
        case let .notch(id, rect):
            screenID = id; isPill = false; base = rect.size
            top = CGPoint(x: rect.midX, y: rect.maxY)
        case let .pill(id, topCenter):
            screenID = id; isPill = true; base = Self.pillBase
            top = topCenter
        }
        let expanded = CGSize(width: max(Self.expandedWidth, base.width + 2 * Self.compactSide),
                              height: base.height + Self.expandedDrop)
        panelFrame = CGRect(x: top.x - expanded.width / 2, y: top.y - expanded.height,
                            width: expanded.width, height: expanded.height)
    }

    func size(for state: IslandShapeState) -> CGSize {
        let full = panelFrame.size
        switch state {
        case .none: return .zero
        case .notch: return base
        case .compact: return CGSize(width: base.width + 2 * Self.compactSide, height: base.height)
        case .popup: return CGSize(width: min(full.width, base.width + 2 * Self.popupSide), height: base.height)
        case .expanded: return full
        }
    }

    /// Corner radii: a notch shape is square at the top (flush with the screen edge) and rounded
    /// below; a pill is rounded all round.
    func radii(for state: IslandShapeState) -> (top: CGFloat, bottom: CGFloat) {
        let bottom: CGFloat
        switch state {
        case .none, .notch, .compact: bottom = isPill ? base.height / 2 : 10
        case .popup: bottom = isPill ? base.height / 2 : 12
        case .expanded: bottom = 22
        }
        return (isPill ? bottom : 0, bottom)
    }
}

/// One island panel for one placement. Ordered front once, then left alone: the SwiftUI view
/// redraws from `IslandViewState`; nothing here runs on its own.
@MainActor
final class IslandWindowController {
    let placement: IslandPlacement
    let layout: IslandLayout
    let panel: IslandPanel

    init(placement: IslandPlacement, state: IslandViewState, orderFront: Bool) {
        self.placement = placement
        layout = IslandLayout(placement: placement)
        panel = IslandPanel(contentRect: layout.panelFrame)
        let host = IslandHostingView(rootView: IslandRootView(state: state, layout: layout))
        host.frame = CGRect(origin: .zero, size: layout.panelFrame.size)
        panel.contentView = host
        panel.setFrame(layout.panelFrame, display: false)
        if orderFront { panel.orderFrontRegardless() }
    }

    func close() {
        panel.orderOut(nil)
        panel.close()
    }
}
