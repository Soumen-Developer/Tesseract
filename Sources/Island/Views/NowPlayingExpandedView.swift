import SwiftUI
import TesseractCore

/// Which controls the open island shows, and how it writes times. Pure, so it's tested directly.
enum NowPlayingControls {
    /// Previous or next: only if the player lists it and it hasn't failed for this player.
    static func shows(_ command: NowPlayingCommand, for info: NowPlayingInfo,
                      hidden: Set<NowPlayingCommand>) -> Bool {
        info.commands.contains(command) && !hidden.contains(command)
    }

    /// The command behind the play/pause button: pause (or toggle) while playing, play (or toggle)
    /// while paused; nil hides the button.
    static func playPause(for info: NowPlayingInfo, hidden: Set<NowPlayingCommand>) -> NowPlayingCommand? {
        let candidates: [NowPlayingCommand] = info.isPlaying ? [.pause, .toggle] : [.play, .toggle]
        return candidates.first { shows($0, for: info, hidden: hidden) }
    }

    /// The seek bar takes drags only when the player can seek, seeking hasn't failed for it, and the
    /// length is known.
    static func canDrag(_ info: NowPlayingInfo, seekHidden: Bool) -> Bool {
        info.canSeek && !seekHidden && info.duration != nil
    }

    /// "3:07", or "1:02:03" from an hour up. Negative or non-finite values read as 0:00.
    static func time(_ seconds: Double) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// The open island: Now Playing below the notch (art, title, artist, controls, seek bar), or a
/// short "Nothing playing" line. With the timer switch on, the timer presets sit under "Nothing
/// playing"; a running timer shows a timer row instead, below Now Playing (the island is then
/// `expandedWithTimer`, a row taller) or below "Nothing playing". It's laid out at the open size and revealed by the window's own
/// resize, so it never reflows while the frame animates. Clicks anywhere below the notch stay here:
/// they don't close the island (leaving it does).
struct NowPlayingExpandedView: View {
    @ObservedObject var player: PlayerViewState
    @ObservedObject var timer: TimerViewState
    let actions: IslandViewState
    let layout: IslandLayout
    /// `.expanded`, or `.expandedWithTimer` with a track and a running timer.
    let shape: IslandShapeState

    var body: some View {
        let size = layout.size(for: shape)
        let running = timer.timer.endDate != nil
        VStack(spacing: 0) {
            // The notch strip: not hit-testable here, so a click on it reaches the island's own tap.
            Color.clear.frame(height: layout.base.height)
            Group {
                if let info = player.track {
                    VStack(spacing: 0) {
                        NowPlayingPanel(info: info, artwork: player.artwork, hidden: player.hiddenCommands,
                                        seekHidden: player.seekHidden, actions: actions)
                            .frame(height: IslandLayout.expandedDrop)
                        if running, shape == .expandedWithTimer {
                            TimerRow(timer: timer, onCancel: actions.onCancelTimer)
                                .frame(height: IslandLayout.timerRowHeight, alignment: .top)
                        }
                    }
                } else {
                    VStack(spacing: 12) {
                        nothingPlaying
                        if running {
                            TimerRow(timer: timer, onCancel: actions.onCancelTimer)
                        } else if timer.presetsShown {
                            TimerPresetsView(onStart: actions.onStartTimer)
                        }
                    }
                }
            }
            .frame(width: size.width, height: size.height - layout.base.height)
            .contentShape(Rectangle())
            .onTapGesture {}   // swallow: a click in the open island never closes it
        }
        .frame(width: size.width, height: size.height)
    }

    private var nothingPlaying: some View {
        VStack(spacing: 6) {
            Image(systemName: "music.note")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white.opacity(0.35))
            Text("Nothing playing")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white.opacity(0.6))
        }
    }
}

private struct NowPlayingPanel: View {
    static let artSide: CGFloat = 64

    let info: NowPlayingInfo
    let artwork: NSImage?
    let hidden: Set<NowPlayingCommand>
    let seekHidden: Bool
    let actions: IslandViewState

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                art
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(info.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                        DecorativeBars(isAnimating: info.isPlaying)
                    }
                    if let subtitle = info.artist ?? info.album {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.6))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                    controls
                }
                .frame(height: Self.artSide)
            }
            if let duration = info.duration {
                SeekRow(info: info, duration: duration,
                        draggable: NowPlayingControls.canDrag(info, seekHidden: seekHidden),
                        onDragActive: { actions.onSeekDrag($0) }) { seconds in
                    actions.onSeek(seconds)
                }
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var art: some View {
        let image = ArtworkView(image: artwork, side: Self.artSide, radius: 12)
        if info.bundleID != nil {
            Button(action: actions.onOpenPlayer) { image }
                .buttonStyle(IslandPressStyle())
                .accessibilityLabel("Open the player")
        } else {
            image
        }
    }

    private var controls: some View {
        HStack(spacing: 6) {
            if NowPlayingControls.shows(.previous, for: info, hidden: hidden) {
                control("backward.fill", size: 14, label: "Previous", command: .previous)
            }
            if let command = NowPlayingControls.playPause(for: info, hidden: hidden) {
                control(info.isPlaying ? "pause.fill" : "play.fill", size: 18,
                        label: info.isPlaying ? "Pause" : "Play", command: command)
            }
            if NowPlayingControls.shows(.next, for: info, hidden: hidden) {
                control("forward.fill", size: 14, label: "Next", command: .next)
            }
        }
        .padding(.leading, -8)   // lines the first glyph up with the text above
    }

    private func control(_ symbol: String, size: CGFloat, label: String, command: NowPlayingCommand) -> some View {
        Button { actions.onCommand(command) } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 32, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .accessibilityLabel(label)
    }
}

/// Elapsed time, the seek bar and the length. It owns the drag state (`SeekScrub`) outside the
/// timeline, so neither the 1 Hz tick nor a play/pause switch resets it. While dragging, or after
/// a release until the player reports back, the bar and the elapsed label show the chosen spot.
private struct SeekRow: View {
    let info: NowPlayingInfo
    let duration: Double
    let draggable: Bool
    /// The drag started (true) or ended (false), so the island stays open while the knob is dragged
    /// past its edge.
    let onDragActive: (Bool) -> Void
    let onSeek: (Double) -> Void

    @State private var scrub = SeekScrub()

    var body: some View {
        Group {
            if info.isPlaying {
                // Ticks once a second, and only here: open and playing.
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    row(now: context.date)
                }
            } else {
                row(now: Date())
            }
        }
        .font(.system(size: 10, weight: .medium).monospacedDigit())
        .foregroundColor(.white.opacity(0.55))
        .onChange(of: SeekScrub.Reading(info)) { scrub.readingChanged($0) }
        .onChange(of: draggable) { _ in
            if scrub.dragging != nil { onDragActive(false) }
            scrub.reset()
        }
        .onDisappear {
            if scrub.dragging != nil { onDragActive(false) }
        }
    }

    private func row(now: Date) -> some View {
        let fraction = min(1, max(0, (info.elapsed(at: now) ?? 0) / duration))
        let shown = scrub.shown(fraction)
        return HStack(spacing: 8) {
            Text(NowPlayingControls.time(shown * duration))
                .frame(width: 40, alignment: .trailing)
            SeekBar(fraction: shown, draggable: draggable,
                    onDrag: { fraction in
                        if scrub.dragging == nil { onDragActive(true) }
                        scrub.drag(to: fraction)
                    },
                    onRelease: release)
            Text(NowPlayingControls.time(duration))
                .frame(width: 40, alignment: .leading)
        }
    }

    private func release(_ fraction: Double) {
        let f = scrub.release(at: fraction, reading: SeekScrub.Reading(info), now: Date())
        onDragActive(false)
        onSeek(f * duration)
        // A one-shot, only after a release: drop the spot if the player never reports back.
        DispatchQueue.main.asyncAfter(deadline: .now() + SeekScrub.pendingLimit) {
            scrub.expire(now: Date())
        }
    }
}

/// A thin progress line. When the player can seek it shows a knob and follows a drag (the first
/// click works: the panel accepts first mouse). It draws the fraction it's given; `SeekRow` decides
/// whether that's the player's position or the user's.
private struct SeekBar: View {
    let fraction: Double
    let draggable: Bool
    let onDrag: (Double) -> Void
    let onRelease: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2))
                    .frame(height: 4)
                Capsule().fill(Color.white.opacity(0.9))
                    .frame(width: max(4, width * fraction), height: 4)
                if draggable {
                    Circle().fill(Color.white)
                        .frame(width: 10, height: 10)
                        .offset(x: min(max(0, width * fraction - 5), width - 10))
                }
            }
            .frame(width: width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { onDrag($0.location.x / width) }
                        .onEnded { onRelease($0.location.x / width) },
                     including: draggable ? .all : .subviews)
        }
        .frame(height: 16)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

/// Dims and shrinks a little while pressed; no animation, so nothing runs afterwards.
struct IslandPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
    }
}
