import AppKit
import SwiftUI
import TesseractCore

// The first-run guide: a small glass window with four steps (welcome, pick a video, features with
// the lid effects option on Macs that have the sensor, done).

/// Owns the single onboarding window. Each `show()` starts the guide from the first step; the SwiftUI
/// content is torn down when the window closes.
@MainActor
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    static let size = NSSize(width: 620, height: 460)

    private let state: AppState
    private let snapshotMode: Bool
    /// Set once the guide is past its welcome step; closing it after that counts as done.
    private var pastWelcome = false

    init(state: AppState, snapshotMode: Bool = false) {
        self.state = state
        self.snapshotMode = snapshotMode
        let window = TesseractWindow.glass(size: Self.size, resizable: false, title: "Welcome to Tesseract")
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show() {
        if window?.isVisible != true {
            installContent()
            window?.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// For `--render-screenshots`: builds the content on `step` and orders the window in far off screen.
    func showOffscreen(step: Int = 0) {
        guard let window = window as? TesseractWindow else { return }
        installContent(step: step)
        window.allowsOffscreenPlacement = true
        window.setFrame(NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: Self.size), display: false)
        window.orderFrontRegardless()
    }

    private func installContent(step: Int = 0) {
        pastWelcome = false
        let root = OnboardingView(library: state.library, close: { [weak self] in self?.close() },
                                  onPastWelcome: { [weak self] in self?.pastWelcome = true }, initialStep: step)
            .environmentObject(state)
            .environment(\.snapshotMode, snapshotMode)
            .environment(\.assumeLidSensor, snapshotMode)   // screenshots show the lid option
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []   // fixed 620×460 frame, content runs under the titlebar
        window?.contentView = hosting
    }

    func windowWillClose(_ notification: Notification) {
        // Closed with the red button from step 2 on: the user has seen the guide, don't show it again.
        if pastWelcome, !snapshotMode, !state.settings.onboardingDone {
            state.settings.onboardingDone = true
        }
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.window, !window.isVisible else { return }
            window.contentView = NSView()
        }
    }
}

struct OnboardingView: View {
    @ObservedObject var library: VideoLibrary
    let close: () -> Void
    /// Called once the user moves past the welcome step.
    var onPastWelcome: () -> Void = {}
    @EnvironmentObject private var state: AppState
    @Environment(\.assumeLidSensor) private var assumeLidSensor

    @State private var step: Int
    @State private var dropTargeted = false
    @State private var openAtLogin = true
    /// The lid effects choice, written to the settings when the guide is finished. On for a first
    /// run; a repeat run starts from the saved choice.
    @State private var lidEffects = true
    /// The island choice, written to the settings when the guide is finished. It starts from the
    /// saved choice, which is on by default.
    @State private var island = true
    @State private var loginError: String?
    @State private var finished = false

    private static let stepCount = 4

    init(library: VideoLibrary, close: @escaping () -> Void, onPastWelcome: @escaping () -> Void = {},
         initialStep: Int = 0) {
        self.library = library
        self.close = close
        self.onPastWelcome = onPastWelcome
        _step = State(initialValue: min(max(initialStep, 0), Self.stepCount - 1))
    }

    /// Lid effects are offered only on Macs with the lid-angle sensor (screenshots assume one).
    private var lidSensorAvailable: Bool { assumeLidSensor || state.lidSensorAvailable == true }

    var body: some View {
        ZStack {
            TesseractBackdrop()
            VStack(spacing: 0) {
                Group {
                    switch step {
                    case 0: welcome
                    case 1: pickVideo
                    case 2: features
                    default: done
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 44)
                .padding(.top, 34)

                footer
            }
        }
        .tint(Theme.deepCyan)
        .preferredColorScheme(.dark)
        .onAppear {
            // Shown again from Settings: start from the current choice instead of switching it on.
            if state.settings.onboardingDone { lidEffects = state.settings.lid.enabled }
            island = state.settings.island.enabled
        }
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(spacing: 14) {
            TesseractLogo(icon: true)
                .frame(width: 150, height: 150)
            Text("Welcome to Tesseract")
                .font(.system(size: 28, weight: .bold))
            Text("Your desktop, in motion.")
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(Theme.cyan)
            Text("Turn any video into a living wallpaper. It rests by itself when no one can see it, so your battery barely notices.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var pickVideo: some View {
        VStack(spacing: 16) {
            stepTitle("Pick a video", subtitle: "Choose the video you'd like on your desktop. You can add more later.")
            dropZone
            if let error = state.lastError {
                ErrorBanner(message: error) { state.lastError = nil }
            }
        }
    }

    private var selectedItem: VideoItem? {
        guard let id = state.settings.assignment.allScreensVideoID else { return nil }
        return library.items.first { $0.id == id }
    }

    private var dropZone: some View {
        VStack(spacing: 12) {
            if let progress = state.importProgress {
                ProgressView(value: progress)
                    .frame(width: 240)
                Text("Getting your video ready… \(Int((progress * 100).rounded()))%")
                    .font(.system(size: 13, weight: .medium))
                Text("Tesseract is making a battery-friendly copy.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else if let item = selectedItem {
                ThumbnailImage(url: library.thumbnailURL(for: item))
                    .frame(width: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.cyan, lineWidth: 2))
                Label("\(item.name) is on your desktop", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .medium))
                Button("Choose a different video…") { choose() }
                    .buttonStyle(SubtleButtonStyle())
            } else {
                Image(systemName: "square.and.arrow.down.on.square")
                    .font(.system(size: 38, weight: .light))
                    .foregroundColor(Theme.cyan)
                Text("Drop a video here")
                    .font(.system(size: 15, weight: .semibold))
                Text("or")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Button("Choose a video…") { choose() }
                    .buttonStyle(GlowButtonStyle())
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
        .glassCard(cornerRadius: 18)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(dropTargeted ? Theme.cyan : Color.white.opacity(0.22),
                              style: StrokeStyle(lineWidth: dropTargeted ? 2 : 1, dash: [8, 6]))
        )
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            VideoFiles.load(from: providers, into: state) { urls in add(urls) }
        }
    }

    private var features: some View {
        VStack(spacing: 18) {
            stepTitle("Make it yours", subtitle: "Turn features on or off now. You can change them any time in Settings.")
            VStack(spacing: 0) {
                SettingRow(symbol: "sparkles.tv.fill", tint: Theme.deepCyan, title: "Live wallpaper",
                           detail: "Play your video on the desktop, behind your windows.") {
                    Toggle("Live wallpaper", isOn: Binding(get: { state.settings.wallpaperEnabled },
                                                           set: { state.setWallpaperEnabled($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                if lidSensorAvailable {
                    RowDivider()
                    SettingRow(symbol: SettingsPage.lid.symbol, tint: SettingsPage.lid.tint, title: "Lid effects",
                               detail: "Your wallpaper reacts as you close the lid") {
                        Toggle("Lid effects", isOn: $lidEffects)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }
                RowDivider()
                SettingRow(symbol: SettingsPage.island.symbol, tint: SettingsPage.island.tint, title: "Island",
                           detail: "What's playing, short alerts and a timer, right at the notch") {
                    Toggle("Island", isOn: $island)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }
            .glassCard()
        }
    }

    private var done: some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 54))
                .foregroundStyle(Theme.brandGradient)
                .shadow(color: Theme.cyan.opacity(0.4), radius: 12)
            stepTitle("You're all set", subtitle: "Tesseract lives in the menu bar. Click its icon to pause, skip or open Settings.")
            VStack(spacing: 0) {
                SettingRow(symbol: "power", tint: Color(red: 0.20, green: 0.62, blue: 0.36), title: "Open Tesseract at login",
                           detail: "Start automatically, so your wallpaper is always there.") {
                    Toggle("Open Tesseract at login", isOn: $openAtLogin)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(finished)
                }
            }
            .glassCard()
            if let loginError {
                ErrorBanner(message: loginError)
            }
        }
    }

    private func stepTitle(_ title: String, subtitle: String) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 24, weight: .bold))
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            HStack(spacing: 7) {
                ForEach(0..<Self.stepCount, id: \.self) { index in
                    Capsule()
                        .fill(index == step ? Theme.cyan : Color.white.opacity(0.22))
                        .frame(width: index == step ? 18 : 7, height: 7)
                }
            }
            .animation(.easeOut(duration: 0.2), value: step)
            .accessibilityElement()
            .accessibilityLabel("Step \(step + 1) of \(Self.stepCount)")

            Spacer()

            if step == 0 {
                Button("Skip setup", action: skipSetup)
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            if step > 0 && !finished {
                Button("Back") { go(to: step - 1) }
                    .buttonStyle(SubtleButtonStyle())
            }
            if step == 1 && selectedItem == nil && state.importProgress == nil {
                Button("Skip") { go(to: 2) }
                    .buttonStyle(SubtleButtonStyle())
            }
            primaryButton
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch step {
        case 0:
            Button("Get Started") { go(to: 1) }
                .buttonStyle(GlowButtonStyle())
                .keyboardShortcut(.defaultAction)
        case 1:
            Button("Continue") { go(to: 2) }
                .buttonStyle(GlowButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(selectedItem == nil)
        case 2:
            Button("Continue") { go(to: 3) }
                .buttonStyle(GlowButtonStyle())
                .keyboardShortcut(.defaultAction)
        default:
            Button(finished ? "Close" : "Start Using Tesseract") { finished ? close() : finish() }
                .buttonStyle(GlowButtonStyle())
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: Actions

    private func go(to newStep: Int) {
        withAnimation(.easeInOut(duration: 0.2)) { step = min(max(newStep, 0), Self.stepCount - 1) }
        if step >= 1 { onPastWelcome() }
    }

    private func choose() {
        VideoFiles.choose(multiple: false) { urls in add(urls) }
    }

    /// Imports `urls` and puts the first new video on the desktop (addItems alone keeps an
    /// existing valid selection, so a re-pick would otherwise change nothing).
    private func add(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task {
            let before = Set(library.items.map(\.id))
            await state.addItems(urls)
            if let added = library.items.first(where: { !before.contains($0.id) }) {
                state.select(added.id, screenKey: nil)
            }
        }
    }

    /// Leaves the guide from the welcome step; it won't show again (Settings › General can reopen it).
    private func skipSetup() {
        state.settings.onboardingDone = true
        close()
    }

    /// Marks the guide as done and applies the login choice. A login-item error is shown inline
    /// (the guide still counts as done); otherwise the window closes.
    private func finish() {
        var s = state.settings
        s.onboardingDone = true
        if lidSensorAvailable { s.lid.enabled = lidEffects }
        s.island.enabled = island
        state.settings = s   // one save, one lid and island apply
        finished = true
        let enabled = LoginItem.isEnabled || LoginItem.needsApproval
        if openAtLogin != enabled {
            do {
                try LoginItem.set(openAtLogin)
            } catch {
                loginError = "Couldn't set Tesseract to open at login (\(error.localizedDescription)). You can try again in Settings › General."
                return
            }
        }
        if openAtLogin && LoginItem.needsApproval {
            loginError = "One more step: allow Tesseract in System Settings › General › Login Items."
            return
        }
        close()
    }
}
