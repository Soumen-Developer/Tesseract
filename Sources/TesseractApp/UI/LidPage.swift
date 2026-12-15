import AppKit
import Lid
import SwiftUI
import TesseractCore

// The Lid Effects page: the main switch, where the effect shows (wallpaper only or the whole
// desktop), the effect (one grid of 20, grouped Classic, Sci-fi and Playful, shared by both
// modes), a "Try it" preview and the fine-tuning. On a Mac without the lid-angle sensor (or one
// that can't be checked yet) it only explains why there is nothing to set.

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

struct LidPage: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var navigation: SettingsNavigation
    @Environment(\.assumeLidSensor) private var assumeLidSensor

    /// The Effect and Fine-tune sections' scroll anchors (used by `--render-screenshots`).
    static let effectsAnchor = "lid.effects"
    static let fineTuneAnchor = "lid.fineTune"

    /// The knob's value while a slider is dragged (written to the settings on release).
    @State private var draftThreshold: Double?
    @State private var draftClear: Double?

    static let screenRecordingURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    private var sensorAvailable: Bool { assumeLidSensor || state.lidSensorAvailable == true }
    /// Never probed: there has been no built-in screen to check with since launch, either because
    /// the lid is closed on an external display or because this Mac has no lid at all (a Mac mini,
    /// say). The copy has to fit both.
    private var sensorUnknown: Bool { state.lidSensorAvailable == nil }
    private var lid: LidSettings { state.settings.lid }
    /// Everything below the main switch is dimmed and locked while lid effects are off ("Try it"
    /// stays available, so an effect can be previewed before switching on).
    private var dimmed: Bool { !lid.enabled }

    var body: some View {
        PageScroll(scrollTarget: navigation.lidScrollTarget) {
            PageHeader(symbol: SettingsPage.lid.symbol, tint: SettingsPage.lid.tint, title: "Lid Effects",
                       subtitle: "Your desktop reacts as you close your MacBook's lid.")
            if sensorAvailable {
                controls
            } else {
                noSensorCard
            }
        }
        // A "no sensor" answer may be stale: ask again (only with the built-in screen present).
        .onAppear { state.refreshLidSensor() }
    }

    // MARK: No sensor

    private var noSensorCard: some View {
        HStack(alignment: .top, spacing: 14) {
            IconBadge(symbol: SettingsPage.lid.symbol, tint: .gray, size: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(sensorUnknown ? "Can't check for the lid sensor yet" : "Not available on this Mac")
                    .font(.system(size: 13, weight: .medium))
                Text(sensorUnknown
                     ? "If this Mac has a lid, open it and this page updates. Macs without a lid (like a Mac mini) can't use lid effects."
                     : "This Mac doesn't have the lid-angle sensor lid effects need. They work on most recent Apple-silicon MacBooks.")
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

        modeSection
        effectSection
            .id(Self.effectsAnchor)
        fineTuneSection
            .id(Self.fineTuneAnchor)
            .disabled(dimmed)
            .opacity(dimmed ? 0.45 : 1)
    }

    // MARK: Mode

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Where it shows")
            HStack(spacing: 14) {
                ModeCard(symbol: SymbolCompat.resolve(LidMode.wallpaperOnly.symbol), title: LidMode.wallpaperOnly.title,
                         badge: "No permission needed",
                         detail: "Only your wallpaper moves. Your windows stay put.",
                         selected: lid.mode == .wallpaperOnly) {
                    state.settings.lid.mode = .wallpaperOnly
                }
                .accessibilityLabel("Wallpaper only — no permission needed")
                ModeCard(symbol: SymbolCompat.resolve(LidMode.fullDesktop.symbol), title: LidMode.fullDesktop.title,
                         badge: "Needs Screen Recording",
                         detail: "Everything on the built-in screen folds away, windows too.",
                         selected: lid.mode == .fullDesktop) {
                    chooseWholeDesktop()
                }
                .accessibilityLabel("Whole desktop — needs Screen Recording")
            }
            .disabled(dimmed)
            .opacity(dimmed ? 0.45 : 1)
            switch state.lidBanner {
            case .none:
                EmptyView()
            case .needsScreenRecording:
                permissionBanner
            case .captureFailed:
                ErrorBanner(message: LidController.captureErrorMessage) { state.dismissLidCaptureFailure() }
            }
        }
    }

    /// The only place Screen Recording is ever requested: the user just switched to Whole desktop
    /// (a click on the already selected card asks nothing; the banner's Open Settings is the way on).
    private func chooseWholeDesktop() {
        guard lid.mode != .fullDesktop else { return }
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
                Text("If it still says wallpaper only after you allow it, quit and reopen Tesseract.")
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

    // MARK: Effect

    /// One grid for both modes: the selected effect with "Try it" on top, then the three groups.
    private var effectSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Effect")
            VStack(alignment: .leading, spacing: 16) {
                selectedEffect
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 0.5)
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(LidEffectGroup.allCases, id: \.self) { group in
                        effectGroup(group)
                    }
                }
                .disabled(dimmed)
                .opacity(dimmed ? 0.45 : 1)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
        }
    }

    /// The chosen effect, said in full, and the "Try it" button that plays it.
    private var selectedEffect: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                IconBadge(symbol: SymbolCompat.resolve(lid.effect.symbol), tint: Theme.deepCyan, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(lid.effect.title)
                        .font(.system(size: 14, weight: .semibold))
                    Text(lid.effect.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button {
                    state.tryLidEffect()
                } label: {
                    Label(state.isLidDemoRunning ? "Playing…" : "Try it", systemImage: "play.fill")
                }
                .buttonStyle(GlowButtonStyle())
                .disabled(state.isLidDemoRunning)
                .help("Preview \(lid.effect.title) for 3 seconds")
            }
            Text(tryItHint)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
    }

    private func effectGroup(_ group: LidEffectGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(group.title.uppercased())
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(Self.groupTint(group))
                Text(Self.groupCaption(group))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .padding(.leading, 2)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: effectColumns, alignment: .leading, spacing: 10) {
                ForEach(group.effects, id: \.self) { effect in
                    EffectTile(symbol: SymbolCompat.resolve(effect.symbol), title: effect.title,
                               summary: effect.summary, selected: lid.effect == effect) {
                        state.settings.lid.effect = effect
                    }
                }
            }
        }
    }

    /// Four per row, whatever the window's width.
    private var effectColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 4)
    }

    /// A few words on what a group feels like, for someone choosing for the first time.
    static func groupCaption(_ group: LidEffectGroup) -> String {
        switch group {
        case .classic: return "Calm folds, fades and slides"
        case .sciFi: return "Bold, futuristic and glowing"
        case .playful: return "Fun, a little silly"
        }
    }

    static func groupTint(_ group: LidEffectGroup) -> Color {
        switch group {
        case .classic: return Theme.cyan
        case .sciFi: return Color(red: 0.62, green: 0.52, blue: 1.0)
        case .playful: return Color(red: 1.0, green: 0.55, blue: 0.70)
        }
    }

    /// Says what "Try it" will play: it previews the effective mode, so while Whole desktop waits
    /// for permission it plays on the wallpaper, and says so. Wallpaper-only previews fade Settings
    /// out for the demo (see `AppState.settingsStepsAside`).
    private var tryItHint: String {
        let stepAside = "Settings steps aside for 3 seconds so you can watch."
        if lid.mode == .fullDesktop {
            return state.screenCaptureAllowed
                ? "Try it plays the effect for 3 seconds over your built-in screen."
                : "Until Screen Recording is allowed, Try it plays on your wallpaper only. \(stepAside)"
        }
        return "Try it plays on your built-in screen's wallpaper. \(stepAside)"
    }

    // MARK: Fine-tune

    private var fineTuneSection: some View {
        SettingsSection("Fine-tune") {
            SettingRow(symbol: "pin.fill", tint: Color(red: 0.30, green: 0.50, blue: 0.95), title: "Fixed starting angle",
                       detail: lid.useFixedStart
                           ? "The effect begins when the lid passes the angle below."
                           : "The effect begins as soon as you start closing the lid. Turn on to pick the angle instead.") {
                Toggle("Fixed starting angle", isOn: Binding(get: { lid.useFixedStart },
                                                             set: { state.settings.lid.useFixedStart = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            if lid.useFixedStart {
                RowDivider()
                SettingRow(symbol: "angle", tint: Color(red: 0.36, green: 0.42, blue: 0.90),
                           title: "Starts at",
                           detail: "How far open the lid is when the effect begins. Higher starts sooner.") {
                    sliderControl(value: Binding(get: { lid.thresholdDegrees },
                                                 set: { state.settings.lid.thresholdDegrees = $0 }),
                                  draft: $draftThreshold, range: LidSettings.thresholdRange, step: 5,
                                  low: "60°", high: "140°", label: { "\(Int($0.rounded()))°" })
                }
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

/// One effect in the grid: its symbol, name and a short summary (up to three lines).
private struct EffectTile: View {
    let symbol: String
    let title: String
    let summary: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    IconBadge(symbol: symbol, tint: selected ? Theme.deepCyan : Color.gray.opacity(0.7), size: 28)
                    Spacer(minLength: 4)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(Theme.cyan)
                    }
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(summary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(3, reservesSpace: true)
            }
            .padding(10)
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
        .help(summary)
        .accessibilityLabel("\(title): \(summary)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
