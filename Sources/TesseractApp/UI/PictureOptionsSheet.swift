import AppKit
import SwiftUI
import TesseractCore
import Wallpaper

/// The glass sheet behind a picture's "Picture options…": a live preview in the current screen's
/// aspect, the six options and "Reset to defaults". The options are a draft until Done (changes
/// apply on close, not on every slider tick: each apply re-bakes the wallpaper).
struct PictureOptionsSheet: View {
    let item: VideoItem
    let pictureURL: URL
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var draft = PictureOptions()
    @State private var loaded = false
    @State private var source: CGImage?
    @State private var preview: CGImage?

    /// The screen the Settings window is on (its aspect shapes the preview).
    private let screen = NSApp.keyWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
    private static let previewWidth: CGFloat = 400

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                IconBadge(symbol: "photo.fill", tint: Color(red: 0.95, green: 0.55, blue: 0.20), size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Picture Options")
                        .font(.system(size: 17, weight: .bold))
                    Text(item.name)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            previewView
            VStack(spacing: 0) {
                placementRow
                if draft.hasBars {
                    RowDivider()
                    backdropRow
                }
                RowDivider()
                sliderRow(symbol: "moon.fill", tint: Color(red: 0.35, green: 0.40, blue: 0.85), title: "Dim",
                          value: $draft.dim, range: PictureOptions.dimRange, step: 0.05,
                          label: "\(Int((draft.dim * 100).rounded())) %")
                RowDivider()
                sliderRow(symbol: "drop.fill", tint: Color(red: 0.20, green: 0.65, blue: 0.85), title: "Blur",
                          value: $draft.blur, range: PictureOptions.blurRange, step: 1,
                          label: "\(Int(draft.blur.rounded())) pt")
                RowDivider()
                tintRow
                RowDivider()
                motionRow
            }
            .glassCard()
            HStack {
                Button("Reset to Defaults") { draft = PictureOptions() }
                    .buttonStyle(SubtleButtonStyle())
                    .disabled(draft == PictureOptions())
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(SubtleButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Done") {
                    state.setPictureOptions(draft, for: item.id)
                    dismiss()
                }
                .buttonStyle(GlowButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(TesseractBackdrop())
        .preferredColorScheme(.dark)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            draft = state.settings.options(for: item.id)
        }
        .task { await loadSource() }
        .task(id: draft) { await renderPreview() }
    }

    // MARK: Preview

    private var aspect: CGFloat {
        guard let size = screen?.frame.size, size.height > 0 else { return 16 / 10 }
        return size.width / size.height
    }

    private var previewView: some View {
        ZStack {
            Color.black
            if let preview {
                Image(decorative: preview, scale: 1)
                    .resizable()
                    .scaleEffect(draft.motion == .off ? 1 : CGFloat(draft.motion.scale))
                    .animation(.easeInOut(duration: 0.4), value: draft.motion)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: Self.previewWidth, height: Self.previewWidth / aspect)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Preview")
    }

    /// The picture, decoded once at a size big enough for the preview (tiles and centre included).
    private func loadSource() async {
        let url = pictureURL
        let maxPixels = Int(Self.previewWidth * 4)
        source = await Task.detached(priority: .userInitiated) {
            StillFrameSource.downsampledImage(at: url, maxPixelSize: maxPixels)
        }.value
        await renderPreview()
    }

    /// The preview is baked the way the wallpaper is (`PictureCompositor`), at preview scale: the
    /// screen's pixel width maps to the preview's, so centre, tile and blur look as they will.
    /// Resizing and baking both run off the main thread.
    private func renderPreview() async {
        guard let source, let screen else { return }
        let options = draft
        let screenWidth = screen.frame.width * screen.backingScaleFactor
        let screenHeight = screen.frame.height * screen.backingScaleFactor
        let width = Int(Self.previewWidth * 2)
        let height = Int((Self.previewWidth * 2 / aspect).rounded())
        let factor = CGFloat(width) / max(screenWidth, 1)
        // Centre and tile show the picture at the size the wallpaper decodes it to: its own pixel
        // size, capped at twice the screen's long side (as `WallpaperController` does).
        let cap = 2 * max(screenWidth, screenHeight)
        let longSide = CGFloat(max(item.pixelWidth, item.pixelHeight, 1))
        let decoded = min(1, cap / longSide)
        let shownWidth = max(1, Int((CGFloat(item.pixelWidth) * decoded * factor).rounded()))
        let shownHeight = max(1, Int((CGFloat(item.pixelHeight) * decoded * factor).rounded()))
        let scale = screen.backingScaleFactor * factor
        let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let scaled = Self.resized(source, width: shownWidth, height: shownHeight) else { return nil }
            return PictureCompositor.render(scaled, options: options, width: width, height: height, scale: scale)
        }.value
        if !Task.isCancelled { preview = image }
    }

    private nonisolated static func resized(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    // MARK: Rows

    private var placementRow: some View {
        SettingRow(symbol: "aspectratio.fill", tint: Color(red: 0.85, green: 0.35, blue: 0.55), title: "Placement") {
            Picker("Placement", selection: $draft.placement) {
                Text("Fill").tag(PicturePlacement.fill)
                Text("Fit").tag(PicturePlacement.fit)
                Text("Stretch").tag(PicturePlacement.stretch)
                Text("Centre").tag(PicturePlacement.center)
                Text("Tile").tag(PicturePlacement.tile)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
    }

    private var backdropRow: some View {
        SettingRow(symbol: "rectangle.inset.filled", tint: Color.gray, title: "Around the picture") {
            Picker("Around the picture", selection: $draft.backdrop) {
                Text("Blurred").tag(PictureBackdrop.blurredFill)
                Text("Black").tag(PictureBackdrop.black)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
    }

    private func sliderRow(symbol: String, tint: Color, title: String, value: Binding<Double>,
                           range: ClosedRange<Double>, step: Double, label: String) -> some View {
        SettingRow(symbol: symbol, tint: tint, title: title) {
            HStack(spacing: 10) {
                Slider(value: value, in: range, step: step)
                    .controlSize(.small)
                    .frame(width: 170)
                Text(label)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .frame(width: 44, alignment: .trailing)
            }
        }
    }

    private var tintRow: some View {
        SettingRow(symbol: "paintpalette.fill", tint: Color(red: 0.55, green: 0.35, blue: 0.95), title: "Tint") {
            HStack(spacing: 10) {
                Toggle("Tint", isOn: Binding(
                    get: { draft.tint != nil },
                    set: { draft.tint = $0 ? (draft.tint ?? TesseractCore.RGBColor(red: 0.25, green: 0.55, blue: 0.95)) : nil }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                ColorPicker("Tint colour", selection: Binding(
                    get: { draft.tint.map { Color(.sRGB, red: $0.red, green: $0.green, blue: $0.blue) } ?? .blue },
                    set: { draft.tint = Self.rgb($0) }), supportsOpacity: false)
                    .labelsHidden()
                    .disabled(draft.tint == nil)
                Slider(value: $draft.tintStrength, in: PictureOptions.tintStrengthRange, step: 0.05)
                    .controlSize(.small)
                    .frame(width: 90)
                    .disabled(draft.tint == nil)
                Text("\(Int((draft.tintStrength * 100).rounded())) %")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .frame(width: 38, alignment: .trailing)
                    .foregroundStyle(draft.tint == nil ? .tertiary : .primary)
            }
        }
    }

    private var motionRow: some View {
        SettingRow(symbol: "arrow.up.left.and.arrow.down.right", tint: Theme.deepCyan, title: "Gentle motion",
                   detail: "A slow zoom and pan. Pauses with the video pause rules.") {
            Picker("Gentle motion", selection: $draft.motion) {
                Text("Off").tag(PictureMotion.off)
                Text("Subtle").tag(PictureMotion.subtle)
                Text("Medium").tag(PictureMotion.medium)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
    }

    private static func rgb(_ color: Color) -> TesseractCore.RGBColor? {
        guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        return TesseractCore.RGBColor(red: Double(srgb.redComponent), green: Double(srgb.greenComponent),
                        blue: Double(srgb.blueComponent))
    }
}

/// "Choose items…" for the slideshow: a checklist of the library. None ticked means the whole
/// library. Applies on Done.
struct SlideshowItemsSheet: View {
    @ObservedObject var library: VideoLibrary
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<UUID> = []
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                IconBadge(symbol: "rectangle.stack.fill", tint: Color(red: 0.55, green: 0.35, blue: 0.95), size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Slideshow Items")
                        .font(.system(size: 17, weight: .bold))
                    Text(chosen.isEmpty ? "None chosen: the whole library plays in turn."
                         : "\(chosen.count) of \(library.items.count) chosen.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(library.items) { item in
                        if item.id != library.items.first?.id { RowDivider() }
                        Toggle(isOn: Binding(get: { chosen.contains(item.id) },
                                             set: { on in if on { chosen.insert(item.id) } else { chosen.remove(item.id) } })) {
                            HStack(spacing: 10) {
                                ThumbnailImage(url: library.thumbnailURL(for: item), isPicture: item.isPicture)
                                    .frame(width: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                                    Text(item.caption).font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                }
            }
            .frame(height: 300)
            .glassCard()
            HStack {
                Button("Use Whole Library") { chosen = [] }
                    .buttonStyle(SubtleButtonStyle())
                    .disabled(chosen.isEmpty)
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(SubtleButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Done") {
                    var s = state.settings
                    // Library order, so "in order" follows the grid.
                    s.slideshow.items = library.items.map(\.id).filter { chosen.contains($0) }
                    state.settings = s
                    dismiss()
                }
                .buttonStyle(GlowButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(TesseractBackdrop())
        .preferredColorScheme(.dark)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let present = Set(library.items.map(\.id))
            chosen = Set(state.settings.slideshow.items.filter { present.contains($0) })
        }
    }
}
