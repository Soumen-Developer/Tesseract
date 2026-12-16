import AppKit
import Island
import SwiftUI
import TesseractCore

// The Island page: the main switch, where the island shows (screen and hover), one switch per
// activity, and which Now Playing source is in use. Everything below the main switch is dimmed and
// locked while the island is off.

struct IslandPage: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject var island: IslandController
    @ObservedObject var nowPlaying: NowPlayingService

    /// The knob's value while the hover delay slider is dragged (written to the settings on release).
    @State private var draftDelay: Double?

    static let bluetoothSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!
    /// Read once: a Mac doesn't gain or lose its battery while Tesseract runs.
    private static let hasBattery = IslandController.hasBattery

    private var settings: IslandSettings { state.settings.island }
    private var dimmed: Bool { !settings.enabled }

    var body: some View {
        PageScroll {
            PageHeader(symbol: SettingsPage.island.symbol, tint: SettingsPage.island.tint, title: "Island",
                       subtitle: "A black island grows from the notch to show what's playing, short alerts and a timer.")

            SettingsSection {
                SettingRow(symbol: SettingsPage.island.symbol, tint: SettingsPage.island.tint, title: "Island",
                           detail: "It stays out of sight until there's something to show. Nothing runs while this is off.") {
                    toggle("Island", \.enabled)
                }
            }

            Group {
                showOnSection
                activitiesSection
            }
            .disabled(dimmed)
            .opacity(dimmed ? 0.45 : 1)
        }
        // The answer to the Bluetooth prompt arrives after the switch is turned on: read it again.
        // (Only read while the island and Bluetooth alerts are both on.)
        .onAppear { island.refreshBluetoothAccess() }
    }

    // MARK: Show on

    private var showOnSection: some View {
        SettingsSection("Show on") {
            SettingRow(symbol: "display", tint: Color(red: 0.30, green: 0.50, blue: 0.95), title: "Screen",
                       detail: Self.screenDetail(settings.screen)) {
                Picker("Screen", selection: Binding(get: { settings.screen }, set: { state.settings.island.screen = $0 })) {
                    Text("Automatic").tag(IslandScreenChoice.automatic)
                    Text("Main screen").tag(IslandScreenChoice.main)
                    Text("All screens").tag(IslandScreenChoice.all)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            RowDivider()
            SettingRow(symbol: "cursorarrow.rays", tint: Color(red: 0.36, green: 0.42, blue: 0.90), title: "Open on hover",
                       detail: settings.openOnHover
                           ? "Rest the pointer on the island to open it."
                           : "Click the island to open it. Turn on to open it by resting the pointer there.") {
                toggle("Open on hover", \.openOnHover)
            }
            if settings.openOnHover {
                RowDivider()
                SettingRow(symbol: "timer", tint: Color(red: 0.95, green: 0.55, blue: 0.15), title: "Hover delay",
                           detail: "How long the pointer rests on the island before it opens.") {
                    delaySlider
                }
            }
        }
    }

    static func screenDetail(_ choice: IslandScreenChoice) -> String {
        switch choice {
        case .automatic: return "The built-in screen's notch, or a pill on the main screen when there's no notch."
        case .main: return "The screen with the menu bar, at its notch or as a pill."
        case .all: return "One island on every screen, all showing the same thing."
        }
    }

    /// A tick slider that writes once, on release, with a live value label while dragging.
    private var delaySlider: some View {
        HStack(spacing: 12) {
            VStack(spacing: 2) {
                TickSlider(value: Binding(get: { settings.hoverDelay }, set: { state.settings.island.hoverDelay = $0 }),
                           range: IslandSettings.hoverDelayRange, step: 0.1, commitsOnRelease: true,
                           onLiveChange: { draftDelay = $0 })
                    .frame(width: 190)
                HStack {
                    Text("0.1 s")
                    Spacer()
                    Text("1 s")
                }
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .frame(width: 186)
            }
            Text(Self.delayLabel(draftDelay ?? settings.hoverDelay))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .frame(width: 46, alignment: .trailing)
        }
    }

    /// 0.3 → "0.3 s", 1 → "1 s".
    static func delayLabel(_ seconds: Double) -> String {
        let rounded = (seconds * 10).rounded() / 10
        return rounded == rounded.rounded() ? "\(Int(rounded)) s" : String(format: "%.1f s", rounded)
    }

    // MARK: Activities

    private var activitiesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSection("Activities") {
                SettingRow(symbol: "music.note", tint: Color(red: 0.95, green: 0.30, blue: 0.40), title: "Now Playing",
                           detail: "Shows what's playing and lets you control it from the island.") {
                    toggle("Now Playing", \.nowPlaying)
                }
                if Self.hasBattery {
                    RowDivider()
                    SettingRow(symbol: "battery.100.bolt", tint: Color(red: 0.20, green: 0.65, blue: 0.35), title: "Battery",
                               detail: "Pops up when you plug in or unplug, when it's fully charged, and at 20 % and 10 %.") {
                        toggle("Battery", \.batteryAlerts)
                    }
                }
                RowDivider()
                SettingRow(symbol: "headphones", tint: Color(red: 0.20, green: 0.48, blue: 0.95), title: "Bluetooth",
                           detail: "Pops up when headphones and other devices connect or disconnect. Turning this on asks for Bluetooth access.") {
                    toggle("Bluetooth", \.bluetoothAlerts)
                }
                RowDivider()
                SettingRow(symbol: "wifi", tint: Theme.deepCyan, title: "Wi-Fi",
                           detail: "Pops up when Wi-Fi connects or drops.") {
                    toggle("Wi-Fi", \.wifiAlerts)
                }
                RowDivider()
                SettingRow(symbol: "timer", tint: Color(red: 0.42, green: 0.32, blue: 0.92), title: "Timer",
                           detail: "Start a 1, 5, 10 or 25 minute countdown from the island or the menu bar.") {
                    toggle("Timer", \.timer)
                }
            }
            if settings.enabled, settings.bluetoothAlerts, island.bluetoothAccess == .denied {
                bluetoothBanner
            }
            nowPlayingStatus
        }
    }

    private var bluetoothBanner: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 18))
                .foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("Bluetooth access is off.")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Turn on Tesseract in System Settings → Privacy & Security → Bluetooth.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Open System Settings") { NSWorkspace.shared.open(Self.bluetoothSettingsURL) }
                .buttonStyle(SubtleButtonStyle())
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.5))
    }

    /// Which source Now Playing uses, and whether the current player takes commands. Nothing while
    /// Now Playing isn't running.
    @ViewBuilder
    private var nowPlayingStatus: some View {
        if settings.enabled, settings.nowPlaying, let source = Self.sourceText(nowPlaying.source) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "music.note")
                    Text(source)
                }
                if !nowPlaying.hiddenCommands.isEmpty || nowPlaying.seekHidden {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                        Text("This player can't be controlled from the island.")
                    }
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
        }
    }

    static func sourceText(_ source: NowPlayingSourceKind) -> String? {
        switch source {
        case .off: return nil
        case .allApps: return "Source: All music apps"
        case .spotifyAndMusic: return "Source: Spotify and Music only"
        }
    }

    private func toggle(_ title: String, _ key: WritableKeyPath<IslandSettings, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { state.settings.island[keyPath: key] },
                                    set: { state.settings.island[keyPath: key] = $0 }))
            .labelsHidden()
            .toggleStyle(.switch)
    }
}
