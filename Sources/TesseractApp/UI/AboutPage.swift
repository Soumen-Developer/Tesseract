import AppKit
import SwiftUI
import TesseractCore

struct AboutPage: View {
    static let repository = URL(string: "https://github.com/Soumen-Developer/Tesseract")!

    static var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? TesseractCoreVersion.string
    }

    var body: some View {
        PageScroll {
            VStack(spacing: 10) {
                TesseractLogo(icon: true)
                    .frame(width: 128, height: 128)
                Text("Tesseract")
                    .font(.system(size: 28, weight: .bold))
                Text("Your desktop, in motion.")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                Text("Version \(Self.version)")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                Button {
                    NSWorkspace.shared.open(Self.repository)
                } label: {
                    Label("View on GitHub", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(GlowButtonStyle())
                .padding(.top, 6)
                .help(Self.repository.absoluteString)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 4)

            SettingsSection {
                SettingRow(symbol: "checkmark.seal.fill", tint: Color(red: 0.20, green: 0.62, blue: 0.36),
                           title: "Free and open source",
                           detail: "Licensed under the GNU General Public License v3.0 only (GPL-3.0-only). You're free to use, study, share and change it.") {
                    EmptyView()
                }
                RowDivider()
                SettingRow(symbol: "heart.fill", tint: Color(red: 0.90, green: 0.30, blue: 0.45), title: "Credits",
                           detail: "Built with SwiftUI, AVFoundation and SF Symbols. The open-source projects Tesseract learns from are credited in ATTRIBUTION.md.") {
                    EmptyView()
                }
            }

            Text("Copyright © 2026 the Tesseract contributors.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
        }
    }
}
