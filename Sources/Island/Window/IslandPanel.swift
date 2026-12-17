import AppKit
import SwiftUI

/// The island's window: borderless, non-activating, just above the menu bar, on every space, never
/// key or main. It is sized to the shape drawn in it (gate G2 showed that the window server doesn't
/// pass clicks through its clear pixels), so it never covers more of the menu bar than the island.
final class IslandPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false   // NSPanel's default would hide it whenever another app is active
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
        // The hidden notch shape draws nothing at all; it must still take hover and clicks, so don't
        // leave that to AppKit's default for transparent windows.
        ignoresMouseEvents = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The panel sits over the menu bar (and the notch) on purpose; don't let AppKit push it down.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Hosts the SwiftUI island. Takes the first click, so buttons act without activating Tesseract, and
/// tracks hover with its own `.activeAlways` tracking area: SwiftUI's `.onHover` didn't fire at gate
/// G2 while another app was frontmost. The area follows the view's visible rect, so it resizes with
/// the panel.
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    var onHover: (Bool) -> Void = { _ in }
    private(set) var hoverArea: NSTrackingArea?
    /// What the last hover report said.
    private(set) var reportedInside = false
    /// The cursor in screen coordinates (tests stand in for it).
    var mouseLocation: () -> CGPoint = { NSEvent.mouseLocation }
    /// While a transition is in flight, the frame of the shape it heads for (screen coordinates):
    /// the panel then also covers the old shape and the overshoot room, which aren't the island, so an
    /// enter outside this frame is ignored. The settle reports where the cursor really is.
    var transitionTarget: CGRect?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if hoverArea == nil || !trackingAreas.contains(where: { $0 === hoverArea }) {
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            hoverArea = area
        }
    }

    /// A fresh hover area after the panel shrank: the old one may still think the cursor is inside
    /// (no exit is sent when a window shrinks out from under it), which would swallow the next enter.
    func resetHoverArea() {
        if let hoverArea { removeTrackingArea(hoverArea) }
        hoverArea = nil
        updateTrackingAreas()
    }

    /// After a transition's settle, a resize without one, or ordering out: report where the cursor
    /// really is if that differs from the last report (it may have been left in the space the panel
    /// gave up, where no exit is sent, or moved onto the shape after an ignored enter).
    func reconcileHover(inside: Bool) {
        guard inside != reportedInside else { return }
        reportedInside = inside
        onHover(inside)
    }

    override func mouseEntered(with event: NSEvent) {
        guard isHoverEvent(event) else { super.mouseEntered(with: event); return }
        if let transitionTarget, !transitionTarget.includesCursor(mouseLocation()) { return }
        reportedInside = true
        onHover(true)
    }

    /// An exit after an enter that was ignored (or already undone) has nothing to undo.
    override func mouseExited(with event: NSEvent) {
        guard isHoverEvent(event) else { super.mouseExited(with: event); return }
        guard reportedInside else { return }
        reportedInside = false
        onHover(false)
    }

    /// Ours, not one of SwiftUI's own tracking areas (a synthesized event has none).
    private func isHoverEvent(_ event: NSEvent) -> Bool {
        event.trackingArea == nil || event.trackingArea === hoverArea
    }
}

extension CGRect {
    /// Whether the cursor at `point` (screen coordinates) is over this island frame, edges included.
    /// `contains` leaves out `maxY`, but a cursor pinned to the screen's top row (the usual way to
    /// hover the notch) is at exactly the screen's, and so the island's, `maxY`.
    func includesCursor(_ point: CGPoint) -> Bool {
        !isNull && (minX...maxX).contains(point.x) && (minY...maxY).contains(point.y)
    }
}
