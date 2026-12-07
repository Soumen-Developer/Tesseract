import AppKit

// Menu-bar app: no Dock icon, no main menu (LSUIElement in the bundle; accessory policy here too
// so a bare `swift run` behaves the same).
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) {
        app.run()
    }
}
