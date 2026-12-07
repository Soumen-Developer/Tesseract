import SwiftUI
import TesseractCore

struct GeneralPage: View {
    let showOnboarding: () -> Void
    @EnvironmentObject private var state: AppState
    @State private var openAtLogin = LoginItem.isEnabled || LoginItem.needsApproval
    @State private var loginError: String?

    var body: some View {
        PageScroll {
            PageHeader(symbol: SettingsPage.general.symbol, tint: SettingsPage.general.tint, title: "General",
                       subtitle: "The basics: turn the live wallpaper on or off and choose how Tesseract starts.")

            SettingsSection("Wallpaper") {
                SettingRow(symbol: "sparkles.tv.fill", tint: Theme.deepCyan, title: "Live wallpaper",
                           detail: "Play your video on the desktop. Turn it off to get your normal wallpaper back.") {
                    Toggle("Live wallpaper", isOn: Binding(get: { state.settings.wallpaperEnabled },
                                                           set: { state.setWallpaperEnabled($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                RowDivider()
                SettingRow(symbol: state.isUserPaused ? "pause.fill" : "play.fill",
                           tint: state.isUserPaused ? .orange : .green,
                           title: state.isUserPaused ? "Paused" : "Playing",
                           detail: state.isUserPaused
                               ? "The video is frozen until you press Play."
                               : "Tesseract also pauses by itself when no one can see the desktop.") {
                    Button(state.isUserPaused ? "Play" : "Pause") { state.togglePause() }
                        .buttonStyle(SubtleButtonStyle())
                }
                .disabled(!state.settings.wallpaperEnabled)
                .opacity(state.settings.wallpaperEnabled ? 1 : 0.5)
            }

            SettingsSection("Startup") {
                SettingRow(symbol: "power", tint: Color(red: 0.20, green: 0.62, blue: 0.36), title: "Open at login",
                           detail: "Start Tesseract automatically when you log in to your Mac.") {
                    Toggle("Open at login", isOn: Binding(get: { openAtLogin }, set: setOpenAtLogin))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                if let loginError {
                    ErrorBanner(message: loginError) { self.loginError = nil }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
                RowDivider()
                SettingRow(symbol: "hand.wave.fill", tint: Color(red: 0.93, green: 0.55, blue: 0.20),
                           title: "Setup guide",
                           detail: "Walk through the short welcome guide again.") {
                    Button("Show Guide", action: showOnboarding)
                        .buttonStyle(SubtleButtonStyle())
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "menubar.arrow.up.rectangle")
                    .foregroundStyle(.secondary)
                Text("Tesseract lives in the menu bar. Click its icon any time to pause, skip or open Settings.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
        }
        .onAppear { openAtLogin = LoginItem.isEnabled || LoginItem.needsApproval }
    }

    private func setOpenAtLogin(_ on: Bool) {
        do {
            try LoginItem.set(on)
            loginError = on && LoginItem.needsApproval
                ? "Almost there: allow Tesseract in System Settings › General › Login Items."
                : nil
        } catch {
            loginError = "Couldn't change this setting: \(error.localizedDescription)"
        }
        openAtLogin = LoginItem.isEnabled || LoginItem.needsApproval
    }
}
