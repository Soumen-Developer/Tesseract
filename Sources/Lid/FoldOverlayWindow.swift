import AppKit

/// A borderless, click-through window above everything (`.screenSaver` level) covering one
/// screen, on every Space and beside full-screen apps. The desktop stream excludes this window
/// by its window ID; `DesktopFoldOverlay` also sets `sharingType = .none` once the stream's filter
/// is built, as a second guard only (ScreenCaptureKit doesn't reliably honour it).
final class FoldOverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The built-in screen and its display ID (`CGDisplayIsBuiltin`), or nil (clamshell, or a Mac
    /// without one).
    static func builtInScreen() -> (screen: NSScreen, displayID: CGDirectDisplayID)? {
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { continue }
            let id = CGDirectDisplayID(number.uint32Value)
            if CGDisplayIsBuiltin(id) != 0 { return (screen, id) }
        }
        return nil
    }
}
