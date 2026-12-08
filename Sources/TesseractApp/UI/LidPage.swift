import AppKit
import Lid
import SwiftUI
import TesseractCore

// The Lid Effects page: the main switch, where the effect shows (wallpaper only or the whole
// desktop), the preset, a "Try it" preview and the fine-tuning. On a Mac without the lid-angle
// sensor it only explains why there is nothing to set.

private struct AssumeLidSensorKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set by `--render-screenshots` only: draw the lid controls as if this Mac had the lid-angle
    /// sensor. The hardware check itself is never faked.
    var assumeLidSensor: Bool {
        get { self[AssumeLidSensorKey.self] }
        set { self[AssumeLidSensorKey.self] = newValue }
    }
}

/// SF Symbols newer than macOS 13, swapped for an older look-alike there (`macbook` is
/// SF Symbols 5, macOS 14; `laptopcomputer` is macOS 11). Every lid symbol shown goes through it.
enum LidSymbol {
    static func resolve(_ name: String) -> String {
        if #available(macOS 14, *) { return name }
        return name == "macbook" ? "laptopcomputer" : name
    }
}

struct LidPage: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.assumeLidSensor) private var assumeLidSensor

    /// The knob's value while a slider is dragged (written to the settings on release).
    @State private var draftThreshold: Double?
    @State private var draftClear: Double?

    static let screenRecordingURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    private var sensorAvailable: Bool { assumeLidSensor || state.lid.isSensorAvailable }
    private var lid: LidSettings { state.settings.lid }
    /// Whole desktop was chosen but Screen Recording isn't allowed (yet).
    private var waitingForPermission: Bool { lid.mode == .fullDesktop && !state.screenCaptureAllowed }

    var body: some View {
        PageScroll {
            PageHeader(symbol: SettingsPage.lid.symbol, tint: SettingsPage.lid.tint, title: "Lid Effects",
                       subtitle: "Your desktop reacts as you close your MacBook's lid.")
            if sensorAvailable {
                controls
            } else {
                noSensorCard
            }
        }
    }

    // MARK: No sensor

    private var noSensorCard: some View {
        HStack(alignment: .top, spacing: 14) {
            IconBadge(symbol: SettingsPage.lid.symbol, tint: .gray, size: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text("Not available on this Mac")
                    .font(.system(size: 13, weight: .medium))
                Text("This Mac doesn't have the lid-angle sensor lid effects need. They work on most recent Apple-silicon MacBooks.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    // MARK: Controls

    @ViewBuilder
    private var controls: some View {
        SettingsSection {
            SettingRow(symbol: SettingsPage.lid.symbol, tint: SettingsPage.lid.tint, title: "Lid effects",
                       detail: "Close the lid slowly to see it. Nothing runs while this is off.") {
                Toggle("Lid effects", isOn: Binding(get: { lid.enabled }, set: { state.settings.lid.enabled = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }

        if let error = state.lastError, Self.lidMessages.contains(error), !waitingForPermission {
            ErrorBanner(message: error) { state.lastError = nil }
        }

        modeSection
        presetSection
        fineTuneSection
    }

    private static let lidMessages = [LidController.screenRecordingMessage, LidController.captureErrorMessage]

    // MARK: Mode

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Where it shows")
            HStack(spacing: 14) {
                ModeCard(symbol: LidSymbol.resolve(LidMode.wallpaperOnly.symbol), title: LidMode.wallpaperOnly.title,
                         badge: "No permission needed",
                         detail: "Only your wallpaper moves. Your windows stay put.",
                         selected: lid.mode == .wallpaperOnly) {
                    state.settings.lid.mode = .wallpaperOnly
                }
                .accessibilityLabel("Wallpaper only — no permission needed")
                ModeCard(symbol: LidSymbol.resolve(LidMode.fullDesktop.symbol), title: LidMode.fullDesktop.title,
                         badge: "Needs Screen Recording",
                         detail: "Everything on the built-in screen folds away, windows too.",
                         selected: lid.mode == .fullDesktop) {
                    chooseWholeDesktop()
                }
                .accessibilityLabel("Whole desktop — needs Screen Recording")
            }
            if waitingForPermission {
                permissionBanner
            }
        }
    }

    /// The only place Screen Recording is ever requested: the user just picked Whole desktop.
    private func chooseWholeDesktop() {
        state.settings.lid.mode = .fullDesktop   // kept even if access is denied
        state.requestScreenCapture()
    }

    private var permissionBanner: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 18))
                .foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("Using wallpaper only until Screen Recording is allowed.")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("Turn on Tesseract in System Settings → Privacy & Security → Screen Recording.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Open Settings") { NSWorkspace.shared.open(Self.screenRecordingURL) }
                .buttonStyle(SubtleButtonStyle())
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.5))
    }

    // MARK: Presets

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Effect")
            VStack(alignment: .leading, spacing: 14) {
                presetGrid
                HStack(spacing: 12) {
                    Text(tryItHint)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button {
                        state.tryLidEffect()
                    } label: {
                        Label(state.isLidDemoRunning ? "Playing…" : "Try it", systemImage: "play.fill")
                    }
                    .buttonStyle(GlowButtonStyle())
                    .disabled(state.isLidDemoRunning)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
        }
    }

    /// Says what "Try it" will play: it previews the effective mode, so while Whole desktop waits
    /// for permission it plays the wallpaper preset, and says which.
    private var tryItHint: String {
        if lid.mode == .fullDesktop {
            return state.screenCaptureAllowed
                ? "Plays the effect for 3 seconds over your built-in screen."
                : "Until Screen Recording is allowed, this plays the wallpaper effect (\(lid.wallpaperPreset.title)) for 3 seconds."
        }
        return "Plays the effect for 3 seconds on your built-in screen's wallpaper."
    }

    private var presetColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)
    }

    @ViewBuilder
    private var presetGrid: some View {
        // Full desktop shows its own presets even while it waits for permission: they're what the
        // user picked, and they apply as soon as Screen Recording is allowed.
        LazyVGrid(columns: presetColumns, alignment: .leading, spacing: 12) {
            if lid.mode == .fullDesktop {
                ForEach(DesktopLidPreset.allCases, id: \.self) { preset in
                    PresetTile(symbol: LidSymbol.resolve(preset.symbol), title: preset.title, summary: Self.summary(preset),
                               selected: lid.desktopPreset == preset) {
                        state.settings.lid.desktopPreset = preset
                    }
                }
            } else {
                ForEach(WallpaperLidPreset.allCases, id: \.self) { preset in
                    PresetTile(symbol: LidSymbol.resolve(preset.symbol), title: preset.title, summary: Self.summary(preset),
                               selected: lid.wallpaperPreset == preset) {
                        state.settings.lid.wallpaperPreset = preset
                    }
                }
            }
        }
    }

    static func summary(_ preset: WallpaperLidPreset) -> String {
        switch preset {
        case .duo: return "Tips back and fades, like a second lid."
        case .fade: return "Fades gently away."
        case .tilt: return "Leans back in 3D."
        case .iris: return "Closes to a circle, like a camera."
        }
    }

    static func summary(_ preset: DesktopLidPreset) -> String {
        switch preset {
        case .duo: return "Grows from the hinge and dims."
        case .fade: return "Fades to black."
        case .iris: return "Closes to a circle, like a camera."
        }
    }

    // MARK: Fine-tune

    private var fineTuneSection: some View {
        SettingsSection("Fine-tune") {
            SettingRow(symbol: "angle", tint: Color(red: 0.30, green: 0.50, blue: 0.95), title: "Starts at",
                       detail: "How far open the lid is when the effect begins. Higher starts sooner.") {
                sliderControl(value: Binding(get: { lid.thresholdDegrees },
                                             set: { state.settings.lid.thresholdDegrees = $0 }),
                              draft: $draftThreshold, range: LidSettings.thresholdRange, step: 5,
                              low: "60°", high: "140°", label: { "\(Int($0.rounded()))°" })
            }
            RowDivider()
            SettingRow(symbol: "timer", tint: Color(red: 0.95, green: 0.55, blue: 0.15), title: "Clear after holding still",
                       detail: "Stop moving the lid and the screen goes back to normal after this long.") {
                sliderControl(value: Binding(get: { lid.clearSeconds },
                                             set: { state.settings.lid.clearSeconds = $0 }),
                              draft: $draftClear, range: LidSettings.clearRange, step: 0.5,
                              low: "1 s", high: "5 s", label: Self.secondsLabel)
            }
            RowDivider()
            SettingRow(symbol: "drop.fill", tint: Color(red: 0.25, green: 0.65, blue: 0.85), title: "Soft blur",
                       detail: "Softly blurs the picture as it folds away.") {
                Toggle("Soft blur", isOn: Binding(get: { lid.blur }, set: { state.settings.lid.blur = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }
    }

    /// A tick slider that writes once, on release, with a live value label while dragging.
    private func sliderControl(value: Binding<Double>, draft: Binding<Double?>, range: ClosedRange<Double>,
                               step: Double, low: String, high: String,
                               label: @escaping (Double) -> String) -> some View {
        HStack(spacing: 12) {
            VStack(spacing: 2) {
                TickSlider(value: value, range: range, step: step, commitsOnRelease: true,
                           onLiveChange: { draft.wrappedValue = $0 })
                    .frame(width: 190)
                HStack {
                    Text(low)
                    Spacer()
                    Text(high)
                }
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .frame(width: 186)
            }
            Text(label(draft.wrappedValue ?? value.wrappedValue))
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .frame(width: 46, alignment: .trailing)
        }
    }

    /// 2 → "2 s", 2.5 → "2.5 s".
    static func secondsLabel(_ seconds: Double) -> String {
        let rounded = (seconds * 2).rounded() / 2
        return rounded == rounded.rounded() ? "\(Int(rounded)) s" : String(format: "%.1f s", rounded)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 6)
    }
}

// MARK: - Cards

/// One of the two big "Where it shows" choices.
private struct ModeCard: View {
    let symbol: String
    let title: String
    let badge: String
    let detail: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    IconBadge(symbol: symbol, tint: selected ? Theme.deepCyan : Color.gray.opacity(0.7), size: 30)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17))
                        .foregroundColor(selected ? Theme.cyan : Color.white.opacity(0.3))
                }
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Text(badge)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(selected ? Theme.cyan : .secondary)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .glassCard(cornerRadius: 14)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? Theme.cyan : Color.clear, lineWidth: 1.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A preset: its symbol, name and a one-line summary.
private struct PresetTile: View {
    let symbol: String
    let title: String
    let summary: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                IconBadge(symbol: symbol, tint: selected ? Theme.deepCyan : Color.gray.opacity(0.7), size: 28)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(selected ? 0.10 : 0.04)))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? Theme.cyan : Color.white.opacity(0.10), lineWidth: selected ? 1.5 : 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title): \(summary)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
