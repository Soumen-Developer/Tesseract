import Island
import SwiftUI
import TesseractCore

struct AdvancedPage: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var navigation: SettingsNavigation
    @StateObject private var monitor = ResourceMonitor()

    var body: some View {
        PageScroll {
            PageHeader(symbol: SettingsPage.advanced.symbol, tint: SettingsPage.advanced.tint, title: "Advanced",
                       subtitle: "Choose when Tesseract rests to save power, and see what it costs your Mac.")

            SettingsSection("Pause automatically") {
                pauseRow(\.whenCovered, symbol: "macwindow.on.rectangle", tint: Color(red: 0.30, green: 0.50, blue: 0.95),
                         title: "When the desktop is covered",
                         detail: "Pauses while windows or a full-screen app hide the wallpaper.")
                RowDivider()
                pauseRow(\.whenAsleep, symbol: "moon.fill", tint: Color(red: 0.40, green: 0.33, blue: 0.85),
                         title: "When the Mac sleeps or locks",
                         detail: "Pauses while the screen is off or the lock screen is showing.")
                RowDivider()
                pauseRow(\.inLowPower, symbol: "leaf.fill", tint: Color(red: 0.85, green: 0.65, blue: 0.10),
                         title: "In Low Power Mode",
                         detail: "Pauses while macOS is saving energy.")
                RowDivider()
                pauseRow(\.onBattery, symbol: "battery.50", tint: Color(red: 0.20, green: 0.65, blue: 0.35),
                         title: "On battery power",
                         detail: "Pauses whenever your Mac isn't plugged in.")
            }

            SettingsSection("New videos") {
                SettingRow(symbol: "wand.and.stars", tint: Color(red: 0.85, green: 0.35, blue: 0.60),
                           title: "Optimize new videos (recommended)",
                           detail: "Makes a smaller copy sized for your screen that uses less battery. Your original stays as it is.") {
                    Toggle("Optimize new videos", isOn: Binding(get: { state.settings.optimizeOnImport },
                                                                set: { state.settings.optimizeOnImport = $0 }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }

            SettingsSection("Resource use") {
                HStack(spacing: 14) {
                    MeterTile(symbol: "cpu", tint: Theme.cyan, title: "CPU",
                              value: monitor.hasReading ? String(format: "%.1f%%", monitor.cpuPercent) : "–",
                              history: monitor.cpuHistory)
                    MeterTile(symbol: "memorychip", tint: Theme.violet, title: "Memory",
                              value: monitor.hasReading ? "\(Int(monitor.memoryMB.rounded())) MB" : "–",
                              history: monitor.memoryHistory)
                }
                .padding(16)
                if let helperMB = monitor.helperMB {
                    HStack(spacing: 6) {
                        Image(systemName: "music.note")
                        Text("Music helper: \(Int(helperMB.rounded())) MB")
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
                }
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                    Text("Tesseract only, measured once a second while this page is open.")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
            }
        }
        // Sample only while this page is on screen (not closed, switched away or minimized).
        .onAppear {
            // The music helper runs as its own process: its memory is shown while it runs.
            monitor.helperPID = { [weak island = state.island] in island?.nowPlaying.helperPID }
            if !navigation.isMiniaturized { monitor.start() }
        }
        .onDisappear { monitor.stop() }
        .onReceive(navigation.$isMiniaturized.dropFirst()) { minimized in
            minimized ? monitor.stop() : monitor.start()
        }
    }

    private func pauseRow(_ rule: WritableKeyPath<PauseRules, Bool>, symbol: String, tint: Color,
                          title: String, detail: String) -> some View {
        SettingRow(symbol: symbol, tint: tint, title: title, detail: detail) {
            Toggle(title, isOn: Binding(get: { state.settings.pause[keyPath: rule] },
                                        set: { state.settings.pause[keyPath: rule] = $0 }))
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

/// Samples `ResourceSampler` once a second between `start()` and `stop()` (and the music helper's
/// memory, while it runs).
@MainActor
final class ResourceMonitor: ObservableObject {
    @Published private(set) var cpuPercent = 0.0
    @Published private(set) var memoryMB = 0.0
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var memoryHistory: [Double] = []
    /// False until two samples exist (CPU % is measured between samples).
    @Published private(set) var hasReading = false
    /// The music helper's memory footprint, nil while it isn't running.
    @Published private(set) var helperMB: Double?
    /// Where to find the music helper's process, read at each sample.
    var helperPID: () -> pid_t? = { nil }

    private let sampler = ResourceSampler()
    private var timer: Timer?
    private static let historyLength = 60

    func start() {
        guard timer == nil else { return }
        _ = sampler.sample()   // baseline for the first CPU reading
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.tick()
            }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let sample = sampler.sample()
        cpuPercent = sample.cpuPercent
        memoryMB = Double(sample.residentBytes) / 1_048_576
        cpuHistory = Array((cpuHistory + [cpuPercent]).suffix(Self.historyLength))
        memoryHistory = Array((memoryHistory + [memoryMB]).suffix(Self.historyLength))
        hasReading = true
        let helper = helperPID().flatMap { sampler.residentBytes(pid: $0) }.map { Double($0) / 1_048_576 }
        if helper != helperMB { helperMB = helper }
    }
}

private struct MeterTile: View {
    let symbol: String
    let tint: Color
    let title: String
    let value: String
    let history: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .foregroundColor(tint)
                Text(title)
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 12, weight: .medium))
            Text(value)
                .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit())
            Sparkline(values: history, tint: tint)
                .frame(height: 30)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
    }
}

/// A small line chart of the last minute, scaled to its own peak.
private struct Sparkline: View {
    let values: [Double]
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let peak = max(values.max() ?? 0, 0.0001)
            let step = geo.size.width / CGFloat(59)
            let points = values.enumerated().map { index, value in
                CGPoint(x: geo.size.width - CGFloat(values.count - 1 - index) * step,
                        y: geo.size.height * (1 - CGFloat(value / peak) * 0.9))
            }
            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 0, y: geo.size.height - 0.5))
                    path.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height - 0.5))
                }
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
                if points.count > 1 {
                    Path { path in path.addLines(points) }
                        .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .shadow(color: tint.opacity(0.6), radius: 3)
                }
            }
        }
    }
}
