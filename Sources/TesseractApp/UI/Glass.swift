import AppKit
import SwiftUI
import TesseractCore
import UniformTypeIdentifiers

// Glass building blocks shared by the settings window and the first-run guide: the brand palette,
// an NSVisualEffectView wrapper, the `glassCard` modifier (Liquid Glass on macOS 26+, a blurred
// material elsewhere), the deep-space backdrop, setting rows and the logo view.

enum Theme {
    static let cyan = Color(cgColor: TesseractMark.cyan)
    static let violet = Color(cgColor: TesseractMark.violet)
    /// A deeper cyan used for filled controls, so white text and knobs stay readable on it.
    static let deepCyan = Color(red: 0.10, green: 0.66, blue: 0.82)
    static let brandGradient = LinearGradient(colors: [deepCyan, Color(red: 0.45, green: 0.30, blue: 0.95)],
                                              startPoint: .leading, endPoint: .trailing)
}

// MARK: - Snapshot mode

private struct SnapshotModeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while `--render-screenshots` draws the windows offscreen. Blur and Liquid Glass don't
    /// survive `cacheDisplay`, so glass is drawn as a flat tint and the backdrop is fully opaque.
    var snapshotMode: Bool {
        get { self[SnapshotModeKey.self] }
        set { self[SnapshotModeKey.self] = newValue }
    }
}

// MARK: - Glass

/// `NSVisualEffectView` for SwiftUI: the blur behind glass cards and windows.
struct GlassBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State

    init(_ material: NSVisualEffectView.Material = .hudWindow,
         blendingMode: NSVisualEffectView.BlendingMode = .withinWindow,
         state: NSVisualEffectView.State = .active) {
        self.material = material
        self.blendingMode = blendingMode
        self.state = state
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.isEmphasized = false
        update(view)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        update(view)
    }

    private func update(_ view: NSVisualEffectView) {
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
    }
}

private struct GlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat
    @Environment(\.snapshotMode) private var snapshotMode

    func body(content: Content) -> some View {
        if snapshotMode {
            content
                .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.white.opacity(0.07)))
                .overlay(rim)
        } else {
            glass(content)
        }
    }

    @ViewBuilder
    private func glass(_ content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content
            .background(GlassBackground(.hudWindow))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(rim)
    }

    private var rim: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5)
    }
}

extension View {
    /// A frosted-glass panel: Liquid Glass on macOS 26 and later, a blurred HUD material before that.
    func glassCard(cornerRadius: CGFloat = 16) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius))
    }
}

// MARK: - Backdrop

/// The deep-space gradient behind every Tesseract window, with soft violet and cyan glows for the
/// glass to pick up. Over a behind-window blur it lets a hint of the desktop through.
struct TesseractBackdrop: View {
    @Environment(\.snapshotMode) private var snapshotMode

    var body: some View {
        ZStack {
            if !snapshotMode {
                GlassBackground(.underWindowBackground, blendingMode: .behindWindow, state: .followsWindowActiveState)
            }
            ZStack {
                LinearGradient(colors: [Color(red: 0.08, green: 0.06, blue: 0.19), Color(red: 0.02, green: 0.02, blue: 0.07)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [Theme.violet.opacity(0.32), .clear],
                               center: UnitPoint(x: 0.92, y: 0.0), startRadius: 0, endRadius: 460)
                RadialGradient(colors: [Theme.cyan.opacity(0.16), .clear],
                               center: UnitPoint(x: 0.05, y: 1.0), startRadius: 0, endRadius: 420)
            }
            .opacity(snapshotMode ? 1 : 0.86)
        }
        .ignoresSafeArea()
    }
}

// MARK: - SF Symbols

/// SF Symbols newer than macOS 13, swapped for an older look-alike there. Checked against the
/// system's `name_availability.plist`: `macbook` and `gauge.with.dots.needle.67percent` are
/// SF Symbols 5 (macOS 14); `laptopcomputer` and `speedometer` are macOS 11.
enum SymbolCompat {
    private static let macOS13Fallbacks = [
        "macbook": "laptopcomputer",
        "gauge.with.dots.needle.67percent": "speedometer",
    ]

    static func resolve(_ name: String) -> String {
        if #available(macOS 14, *) { return name }
        return macOS13Fallbacks[name] ?? name
    }
}

// MARK: - Page structure

/// The top of every page: a coloured symbol tile, a title and one plain sentence.
struct PageHeader: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 16) {
            IconBadge(symbol: symbol, tint: tint, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 24, weight: .bold))
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 4)
    }
}

/// A titled glass group of rows.
struct SettingsSection<Content: View>: View {
    let title: String?
    @ViewBuilder var content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6)
            }
            VStack(spacing: 0) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
        }
    }
}

/// One setting: symbol tile, title, one-line explanation and its control on the right.
struct SettingRow<Accessory: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String?
    @ViewBuilder var accessory: Accessory

    init(symbol: String, tint: Color, title: String, detail: String? = nil,
         @ViewBuilder accessory: () -> Accessory) {
        self.symbol = symbol
        self.tint = tint
        self.title = title
        self.detail = detail
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 14) {
            IconBadge(symbol: symbol, tint: tint, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                if let detail {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 16)
            accessory
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

/// Hairline between rows, indented past the symbol tile like System Settings.
struct RowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 0.5)
            .padding(.leading, 60)
    }
}

/// A rounded tile with a white SF Symbol on a tinted gradient.
struct IconBadge: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 30

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.7)], startPoint: .top, endPoint: .bottom))
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
            )
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundColor(.white)
            )
            .frame(width: size, height: size)
            .accessibilityHidden(true)   // decorative: the row's title says what it is
    }
}

/// An inline warning with a dismiss button.
struct ErrorBanner: View {
    let message: String
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
                .font(.system(size: 14))
            Text(message)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.borderless)
                .help("Dismiss")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.5))
    }
}

/// The main call-to-action: a cyan→violet capsule with white text.
struct GlowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Capsule().fill(Theme.brandGradient))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5))
            .shadow(color: Theme.cyan.opacity(isEnabled ? 0.28 : 0), radius: 8, y: 2)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .contentShape(Capsule())
    }
}

/// A quiet glassy capsule button for secondary actions.
struct SubtleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.10)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
            .contentShape(Capsule())
    }
}

// MARK: - Logo

/// The vector brand mark (`icon: false`) or the full app-icon tile (`icon: true`), drawn with Core Graphics.
struct TesseractLogo: NSViewRepresentable {
    var icon = false

    func makeNSView(context: Context) -> LogoView {
        let view = LogoView()
        view.icon = icon
        return view
    }

    func updateNSView(_ view: LogoView, context: Context) {
        if view.icon != icon {
            view.icon = icon
            view.needsDisplay = true
        }
    }

    final class LogoView: NSView {
        var icon = false

        override var isOpaque: Bool { false }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            if icon {
                TesseractMark.drawIcon(in: bounds, ctx: ctx)
            } else {
                // Leave room for the neon glow, which spreads past the strokes.
                let inset = min(bounds.width, bounds.height) * 0.12
                TesseractMark.draw(in: bounds.insetBy(dx: inset, dy: inset), ctx: ctx, monochrome: false)
            }
        }
    }
}

// MARK: - Video and picture picking and dropping

enum VideoFiles {
    /// Shows an open panel for movies and pictures (as a sheet on the key window when there is one).
    @MainActor
    static func choose(multiple: Bool, completion: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .image]
        panel.allowsMultipleSelection = multiple
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = multiple ? "Add" : "Choose"
        panel.message = multiple ? "Choose videos or pictures to add to Tesseract."
            : "Choose a video or picture for your desktop."
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            completion(panel.urls)
        }
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }

    /// Resolves dropped file URLs, keeping only local movie and picture files, and hands them over on the main
    /// actor. When nothing usable was dropped, `state.lastError` explains why instead.
    @MainActor
    static func load(from providers: [NSItemProvider], into state: AppState,
                     completion: @escaping @MainActor ([URL]) -> Void) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        var rejected: [String] = []
        for provider in fileProviders {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                defer { group.leave() }
                guard let url, url.isFileURL else { return }
                lock.lock()
                if isMovie(url) || VideoLibrary.isPicture(url) {
                    urls.append(url)
                } else {
                    rejected.append(url.lastPathComponent)
                }
                lock.unlock()
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated {
                if !urls.isEmpty {
                    completion(urls)
                } else if rejected.count == 1 {
                    state.lastError = "\u{201C}\(rejected[0])\u{201D} isn't a video or picture Tesseract can show."
                } else {
                    state.lastError = "That file isn't a video or picture Tesseract can show."
                }
            }
        }
        return true
    }

    private static func isMovie(_ url: URL) -> Bool {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        return type?.conforms(to: .movie) ?? false
    }
}

// MARK: - Thumbnails

/// A 16:9 thumbnail loaded off the main thread and cached in memory.
struct ThumbnailImage: View {
    let url: URL
    var isPicture = false
    @State private var image: NSImage?

    private static let cache = NSCache<NSURL, NSImage>()

    var body: some View {
        Color.black.opacity(0.35)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay(
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(systemName: isPicture ? "photo" : "film")
                            .font(.system(size: 22))
                            .foregroundStyle(.tertiary)
                    }
                }
            )
            .clipped()
            .task(id: url) { await load() }
    }

    private func load() async {
        if let cached = Self.cache.object(forKey: url as NSURL) {
            image = cached
            return
        }
        let url = url
        let data = await Task.detached(priority: .utility) { try? Data(contentsOf: url) }.value
        guard let data, let loaded = NSImage(data: data) else { return }
        Self.cache.setObject(loaded, forKey: url as NSURL)
        image = loaded
    }
}

extension VideoItem {
    /// "0:12 · 4K" style caption ("Picture · 4K" for a picture).
    var caption: String {
        let seconds = Int(duration.rounded())
        let time = isPicture ? "Picture" : String(format: "%d:%02d", seconds / 60, seconds % 60)
        let longSide = max(pixelWidth, pixelHeight)
        let quality: String
        switch longSide {
        case 5000...: quality = "\(longSide / 1000)K"
        case 3800...: quality = "4K"
        case 2500...: quality = "1440p"
        case 1900...: quality = "1080p"
        case 1200...: quality = "720p"
        default: quality = "\(min(pixelWidth, pixelHeight))p"
        }
        return "\(time) · \(quality)"
    }
}
