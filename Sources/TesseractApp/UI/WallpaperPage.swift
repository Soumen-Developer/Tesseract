import AppKit
import SwiftUI
import TesseractCore
import Wallpaper

struct WallpaperPage: View {
    @ObservedObject var library: VideoLibrary
    @EnvironmentObject private var state: AppState
    @State private var screens: [NSScreen] = NSScreen.screens
    @State private var choosingSlideshowItems = false

    var body: some View {
        PageScroll {
            PageHeader(symbol: SettingsPage.wallpaper.symbol, tint: SettingsPage.wallpaper.tint, title: "Wallpaper",
                       subtitle: "Pick a video or picture for your desktop and choose how it shows.")

            SettingsSection {
                SettingRow(symbol: "sparkles.tv.fill", tint: Theme.deepCyan, title: "Live wallpaper",
                           detail: "Show your video or picture on the desktop. Turn it off to get your normal wallpaper back.") {
                    Toggle("Live wallpaper", isOn: Binding(get: { state.settings.wallpaperEnabled },
                                                           set: { state.setWallpaperEnabled($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
            }

            LibrarySection(library: library, screens: screens)
            screensSection
            playbackSection
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens
        }
    }

    // MARK: Screens

    private var screensSection: some View {
        SettingsSection("Screens") {
            SettingRow(symbol: "display.2", tint: Color(red: 0.30, green: 0.45, blue: 0.95), title: "Wallpaper on each screen",
                       detail: state.settings.assignment.usePerScreen
                           ? "Each screen shows the wallpaper you pick for it below."
                           : "Every screen shows the selected wallpaper.") {
                Picker("Wallpaper on each screen", selection: Binding(get: { state.settings.assignment.usePerScreen },
                                                                  set: setPerScreen)) {
                    Text("Same on all screens").tag(false)
                    Text("Choose per screen").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            if state.settings.assignment.usePerScreen {
                ForEach(screens, id: \.self) { screen in
                    RowDivider()
                    screenRow(screen)
                }
            }
        }
    }

    private func screenRow(_ screen: NSScreen) -> some View {
        let key = WallpaperController.screenKey(screen)
        let selection = Binding<UUID?>(
            get: {
                guard let id = state.settings.assignment.resolve(screenKey: key),
                      library.items.contains(where: { $0.id == id }) else { return nil }
                return id
            },
            set: { id in if let id { state.select(id, screenKey: key) } }
        )
        let size = screen.frame.size
        return SettingRow(symbol: Self.isBuiltIn(screen) ? "laptopcomputer" : "display", tint: Color.gray,
                          title: screen.localizedName,
                          detail: "\(Int(size.width * screen.backingScaleFactor)) × \(Int(size.height * screen.backingScaleFactor))") {
            Picker(screen.localizedName, selection: selection) {
                if selection.wrappedValue == nil {
                    Text("Choose a wallpaper").tag(UUID?.none)
                }
                ForEach(library.items) { item in
                    Text(item.name).tag(UUID?.some(item.id))
                }
            }
            .labelsHidden()
            .frame(width: 200)
            .disabled(library.items.isEmpty)
        }
    }

    private static func isBuiltIn(_ screen: NSScreen) -> Bool {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number.map { CGDisplayIsBuiltin(CGDirectDisplayID($0.uint32Value)) != 0 } ?? false
    }

    private func setPerScreen(_ on: Bool) {
        var s = state.settings
        s.assignment.usePerScreen = on
        state.settings = s
    }

    // MARK: Playback

    private var playbackSection: some View {
        SettingsSection("Playback") {
            SettingRow(symbol: "aspectratio.fill", tint: Color(red: 0.85, green: 0.35, blue: 0.55), title: "Fit",
                       detail: "Fill covers the whole screen; Fit shows the whole video. "
                           + "Pictures have their own placement in Picture Options.") {
                Picker("Fit", selection: Binding(get: { state.settings.fit }, set: { state.settings.fit = $0 })) {
                    Text("Fill").tag(FitMode.fill)
                    Text("Fit").tag(FitMode.fit)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            RowDivider()
            SettingRow(symbol: SymbolCompat.resolve("gauge.with.dots.needle.67percent"), tint: Color(red: 0.95, green: 0.55, blue: 0.15),
                       title: "Speed", detail: "Slow the video down or speed it up.") {
                HStack(spacing: 12) {
                    VStack(spacing: 2) {
                        TickSlider(value: Binding(get: { state.settings.speed }, set: { state.settings.speed = $0 }),
                                   range: TesseractSettings.speedRange, step: 0.25)
                            .frame(width: 190)
                        HStack {
                            Text("0.5×")
                            Spacer()
                            Text("2×")
                        }
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .frame(width: 186)
                    }
                    Text(Self.speedLabel(state.settings.speed))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .frame(width: 46, alignment: .trailing)
                }
            }
            RowDivider()
            SettingRow(symbol: "shuffle", tint: Color(red: 0.55, green: 0.35, blue: 0.95), title: "Change wallpaper every",
                       detail: "A slideshow: move on to the next video or picture on a timer.") {
                Picker("Change wallpaper every", selection: Binding(get: { Self.snapRotate(state.settings.rotateMinutes) },
                                                                    set: { state.settings.rotateMinutes = $0 })) {
                    Text("Off").tag(0)
                    Divider()
                    ForEach(Self.rotateChoices.dropFirst(), id: \.self) { minutes in
                        Text(minutes == 1 ? "1 minute" : "\(minutes) minutes").tag(minutes)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
            }
            if state.settings.rotateMinutes > 0 {
                slideshowRows
            }
            RowDivider()
            SettingRow(symbol: "lock.display", tint: Color(red: 0.25, green: 0.55, blue: 0.85), title: "Match lock screen",
                       detail: "Use a still from the video, or the picture itself, as your lock screen and desktop picture. "
                           + "Turning this off puts your original wallpaper back. "
                           + "Dynamic and Aerial wallpapers come back as a still picture.") {
                Toggle("Match lock screen", isOn: Binding(get: { state.settings.matchLockScreen },
                                                          set: { state.settings.matchLockScreen = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }
    }

    /// Shuffle, transition and the item choice, under "Change wallpaper every" while it is on.
    @ViewBuilder
    private var slideshowRows: some View {
        RowDivider()
        SettingRow(symbol: "shuffle.circle.fill", tint: Color(red: 0.55, green: 0.35, blue: 0.95), title: "Shuffle",
                   detail: "Every item once, in a random order, before any repeats.") {
            Toggle("Shuffle", isOn: Binding(get: { state.settings.slideshow.shuffle },
                                            set: { state.settings.slideshow.shuffle = $0 }))
                .labelsHidden()
                .toggleStyle(.switch)
        }
        RowDivider()
        SettingRow(symbol: "square.on.square", tint: Color(red: 0.55, green: 0.35, blue: 0.95), title: "Transition",
                   detail: "Used for every wallpaper change, not only the slideshow's.") {
            Picker("Transition", selection: Binding(get: { state.settings.slideshow.transition },
                                                    set: { state.settings.slideshow.transition = $0 })) {
                Text("Crossfade").tag(SlideTransition.crossfade)
                Text("None").tag(SlideTransition.none)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
        RowDivider()
        SettingRow(symbol: "rectangle.stack.fill", tint: Color(red: 0.55, green: 0.35, blue: 0.95), title: "Items",
                   detail: slideshowItemsDetail) {
            Button("Choose Items…") { choosingSlideshowItems = true }
                .buttonStyle(SubtleButtonStyle())
                .disabled(library.items.isEmpty)
        }
        .sheet(isPresented: $choosingSlideshowItems) {
            SlideshowItemsSheet(library: library).environmentObject(state)
        }
    }

    private var slideshowItemsDetail: String {
        let present = Set(library.items.map(\.id))
        let count = state.settings.slideshow.items.filter { present.contains($0) }.count
        return count == 0 ? "The whole library." : count == 1 ? "1 chosen item." : "\(count) chosen items."
    }

    static let rotateChoices = SlideshowSettings.intervalChoices

    /// A stored value outside the offered choices shows as the nearest one.
    static func snapRotate(_ minutes: Int) -> Int {
        rotateChoices.min { abs($0 - minutes) < abs($1 - minutes) } ?? 0
    }

    /// 1 → "1×", 1.25 → "1.25×", 0.5 → "0.5×".
    static func speedLabel(_ speed: Double) -> String {
        var text = String(format: "%.2f", speed)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "×"
    }
}

// MARK: - Library

private struct LibrarySection: View {
    @ObservedObject var library: VideoLibrary
    let screens: [NSScreen]
    @EnvironmentObject private var state: AppState
    @State private var dropTargeted = false
    @State private var renamingID: UUID?
    @State private var pendingRemoval: VideoItem?
    @State private var optionsFor: VideoItem?
    @State private var filter: LibraryFilter = .all

    enum LibraryFilter: Hashable { case all, videos, pictures }

    private var shownItems: [VideoItem] {
        switch filter {
        case .all: return library.items
        case .videos: return library.items.filter { !$0.isPicture }
        case .pictures: return library.items.filter(\.isPicture)
        }
    }

    private let columns = [GridItem(.adaptive(minimum: 180), spacing: 16)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Library")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 6)
            VStack(alignment: .leading, spacing: 14) {
                toolbar
                if let progress = state.importProgress {
                    ProgressView(value: progress) {
                        Text("Adding… \(Int((progress * 100).rounded()))%")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .progressViewStyle(.linear)
                }
                if let error = state.lastError {
                    ErrorBanner(message: error) { state.lastError = nil }
                }
                if library.items.isEmpty {
                    emptyState
                } else {
                    // Shown while both kinds exist, or while a filter is on (so it can be turned off).
                    if filter != .all
                        || (library.items.contains(where: \.isPicture) && library.items.contains(where: { !$0.isPicture })) {
                        Picker("Show", selection: $filter) {
                            Text("All").tag(LibraryFilter.all)
                            Text("Videos").tag(LibraryFilter.videos)
                            Text("Pictures").tag(LibraryFilter.pictures)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                        ForEach(shownItems) { item in
                            VideoTile(item: item, thumbnail: library.thumbnailURL(for: item),
                                      isCurrent: currentIDs.contains(item.id), screens: screens,
                                      renamingID: $renamingID, pendingRemoval: $pendingRemoval,
                                      optionsFor: $optionsFor)
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Theme.cyan, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .opacity(dropTargeted ? 0.9 : 0)
            )
            .onChange(of: library.items.map(\.kind)) { kinds in
                // The filtered kind ran out (its last item removed): show everything again.
                if filter == .videos && !kinds.contains(.video) || filter == .pictures && !kinds.contains(.image) {
                    filter = .all
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                VideoFiles.load(from: providers, into: state) { urls in add(urls) }
            }
        }
        .sheet(item: $optionsFor) { item in
            PictureOptionsSheet(item: item, pictureURL: library.fileURL(for: item)).environmentObject(state)
        }
        .alert(item: $pendingRemoval) { item in
            Alert(title: Text("Remove \u{201C}\(item.name)\u{201D}?"),
                  message: Text("Tesseract deletes its copy of this \(item.isPicture ? "picture" : "video"). "
                                + "Your original file isn't touched."),
                  primaryButton: .destructive(Text("Remove")) { state.removeItem(item.id) },
                  secondaryButton: .cancel())
        }
    }

    /// The items on screen right now: the shared one, or each screen's own pick.
    private var currentIDs: Set<UUID> {
        let assignment = state.settings.assignment
        guard assignment.usePerScreen else { return Set([assignment.allScreensVideoID].compactMap { $0 }) }
        return Set(screens.compactMap { assignment.resolve(screenKey: WallpaperController.screenKey($0)) })
    }

    private var toolbar: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(countText)
                    .font(.system(size: 13, weight: .medium))
                Text("Drop videos or pictures here. Right-click one for more.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button {
                VideoFiles.choose(multiple: true) { urls in add(urls) }
            } label: {
                Label("Add Videos or Pictures", systemImage: "plus")
            }
            .buttonStyle(GlowButtonStyle())
            .disabled(state.importProgress != nil)
        }
    }

    /// "3 videos · 2 pictures".
    private var countText: String {
        let pictures = library.items.filter(\.isPicture).count
        let videos = library.items.count - pictures
        guard videos + pictures > 0 else { return "Nothing here yet" }
        var parts: [String] = []
        if videos > 0 { parts.append(videos == 1 ? "1 video" : "\(videos) videos") }
        if pictures > 0 { parts.append(pictures == 1 ? "1 picture" : "\(pictures) pictures") }
        return parts.joined(separator: " · ")
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 30, weight: .light))
                .foregroundColor(Theme.cyan)
            Text("Drop a video or picture here to get started")
                .font(.system(size: 14, weight: .medium))
            Text("MOV, MP4, JPEG, PNG, HEIC and more work. Tesseract makes a battery-friendly copy.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
        )
    }

    private func add(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task { await state.addItems(urls) }
    }
}

private struct VideoTile: View {
    let item: VideoItem
    let thumbnail: URL
    let isCurrent: Bool
    let screens: [NSScreen]
    @Binding var renamingID: UUID?
    @Binding var pendingRemoval: VideoItem?
    @Binding var optionsFor: VideoItem?
    @EnvironmentObject private var state: AppState
    @State private var hovering = false
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                ThumbnailImage(url: thumbnail, isPicture: item.isPicture)
                if hovering && renamingID != item.id {
                    Color.black.opacity(0.4)
                    Button {
                        setAsWallpaper()
                    } label: {
                        Label(hoverTitle, systemImage: isCurrent && !perScreen ? "checkmark" : "play.fill")
                    }
                    .buttonStyle(GlowButtonStyle())
                    .disabled(isCurrent && !perScreen)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isCurrent ? Theme.cyan : Color.white.opacity(0.12), lineWidth: isCurrent ? 2.5 : 0.5)
            )
            .overlay(alignment: .bottomTrailing) {
                if item.isPicture {
                    Image(systemName: "photo.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(5)
                        .background(Circle().fill(Color.black.opacity(0.55)))
                        .padding(7)
                        .accessibilityLabel("Picture")
                }
            }
            .overlay(alignment: .topLeading) {
                if isCurrent {
                    Label("Current", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                        .padding(8)
                }
            }
            .shadow(color: isCurrent ? Theme.cyan.opacity(0.45) : .black.opacity(0.25), radius: isCurrent ? 10 : 4, y: 2)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { setAsWallpaper() }

            VStack(alignment: .leading, spacing: 1) {
                if renamingID == item.id {
                    TextField("Name", text: $draftName)
                        .textFieldStyle(.roundedBorder)
                        .focused($nameFocused)
                        .onSubmit(commitRename)
                        .onExitCommand { renamingID = nil }
                        .onChange(of: nameFocused) { focused in
                            // Clicking elsewhere also commits (Esc clears renamingID first, so it doesn't).
                            if !focused, renamingID == item.id { commitRename() }
                        }
                } else {
                    Text(item.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(item.caption)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
        .onHover { hovering = $0 }
        .contextMenu {
            if perScreen {
                ForEach(screens, id: \.self) { screen in
                    Button("Show on \(screen.localizedName)") {
                        state.select(item.id, screenKey: WallpaperController.screenKey(screen))
                    }
                }
                Button("Show on All Screens") { showOnAllScreens() }
            } else {
                Button("Set as Wallpaper") { setAsWallpaper() }
                    .disabled(isCurrent)
            }
            Divider()
            if item.isPicture {
                Button("Picture Options…") { optionsFor = item }
            }
            Button("Rename…") { beginRename() }
            Button("Remove…") { pendingRemoval = item }
        }
    }

    private var perScreen: Bool { state.settings.assignment.usePerScreen }

    private var hoverTitle: String {
        if perScreen { return "Show on this screen" }
        return isCurrent ? "Showing now" : "Set as wallpaper"
    }

    /// Same-video mode: shows this video everywhere. Per-screen mode: shows it on the screen the
    /// settings window is on (the main screen if that can't be told).
    private func setAsWallpaper() {
        if perScreen, let screen = NSApp.keyWindow?.screen ?? NSScreen.main {
            state.select(item.id, screenKey: WallpaperController.screenKey(screen))
        } else {
            state.select(item.id, screenKey: nil)
        }
    }

    private func showOnAllScreens() {
        var s = state.settings
        s.assignment.usePerScreen = false
        s.assignment.allScreensVideoID = item.id
        state.settings = s
    }

    private func beginRename() {
        draftName = item.name
        renamingID = item.id
        DispatchQueue.main.async { nameFocused = true }
    }

    /// Renames once, on Return (never per keystroke: each rename saves and re-applies).
    private func commitRename() {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, name != item.name {
            state.rename(item.id, to: name)
        }
        renamingID = nil
    }
}

// MARK: - Tick slider

/// NSSlider with tick marks that only stops on tick values (SwiftUI's Slider has no ticks on macOS 13).
/// By default every tick moved writes `value`. With `commitsOnRelease`, a drag only reports
/// `onLiveChange` (for a live label) and writes `value` once, when the mouse is released; keyboard
/// and accessibility changes write at once.
struct TickSlider: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var commitsOnRelease = false
    var onLiveChange: ((Double?) -> Void)?

    func makeNSView(context: Context) -> TrackingSlider {
        let slider = TrackingSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound,
                                    target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.numberOfTickMarks = Int(((range.upperBound - range.lowerBound) / step).rounded()) + 1
        slider.allowsTickMarkValuesOnly = true
        slider.tickMarkPosition = .below
        slider.isContinuous = true
        slider.controlSize = .small
        slider.onRelease = { [weak coordinator = context.coordinator] slider in coordinator?.released(slider) }
        return slider
    }

    func updateNSView(_ slider: TrackingSlider, context: Context) {
        context.coordinator.parent = self
        // Mid-drag the stored value is deliberately behind the knob: don't snap it back.
        if !slider.isTracking, slider.doubleValue != value { slider.doubleValue = value }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Knows when the mouse is down on it: `mouseDown` runs the whole drag and returns on release.
    final class TrackingSlider: NSSlider {
        private(set) var isTracking = false
        var onRelease: ((TrackingSlider) -> Void)?

        override func mouseDown(with event: NSEvent) {
            isTracking = true
            super.mouseDown(with: event)
            isTracking = false
            onRelease?(self)
        }
    }

    final class Coordinator: NSObject {
        var parent: TickSlider

        init(_ parent: TickSlider) { self.parent = parent }

        @objc func changed(_ sender: NSSlider) {
            if parent.commitsOnRelease, (sender as? TrackingSlider)?.isTracking == true {
                parent.onLiveChange?(sender.doubleValue)
                return
            }
            write(sender.doubleValue)
        }

        func released(_ sender: NSSlider) {
            guard parent.commitsOnRelease else { return }
            write(sender.doubleValue)
            parent.onLiveChange?(nil)
        }

        /// Only write real changes: every write saves the settings and re-applies.
        private func write(_ newValue: Double) {
            if newValue != parent.value { parent.value = newValue }
        }
    }
}
