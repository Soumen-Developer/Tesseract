import AppKit
import SwiftUI
import TesseractCore

/// What compact Now Playing shows. Elapsed time isn't part of it, so a position-only update
/// (a seek, a new reading) doesn't redraw the compact island.
struct CompactTrack: Equatable {
    var title: String
    var isPlaying: Bool
    /// The scaled artwork; compared by identity (`ArtworkCache` hands back the same image per track).
    var artwork: NSImage?

    static func == (a: CompactTrack, b: CompactTrack) -> Bool {
        a.title == b.title && a.isPlaying == b.isPlaying && a.artwork === b.artwork
    }
}

/// What the open island's player shows. Only the expanded view observes it, so its frequent updates
/// (every helper reading) never reach the compact or hidden island.
@MainActor
final class PlayerViewState: ObservableObject {
    /// The current track, without its raw artwork bytes (those become `artwork`).
    @Published var track: NowPlayingInfo?
    /// The track's artwork, scaled down by `ArtworkCache`; nil shows a placeholder.
    @Published var artwork: NSImage?
    /// Controls that failed for the current player.
    @Published var hiddenCommands: Set<NowPlayingCommand> = []
    /// Seeking failed for the current player.
    @Published var seekHidden = false
}

/// The timer as the island draws it. Only the timer views observe it: the minutes change once a
/// minute while compact shows them, and `ringEpoch` changes only on wake (the ring then restarts from
/// the end date).
@MainActor
final class TimerViewState: ObservableObject {
    /// The running timer (no end date while none runs).
    @Published var timer = IslandTimer()
    /// The remaining whole minutes ("5m"), set by the controller when the timer starts, at each minute
    /// boundary while compact shows it, and on wake.
    @Published var minutes = "0m"
    /// Bumped to restart the ring's animation from the wall-clock end date.
    @Published var ringEpoch = 0
    /// The timer switch is on: the open island offers the presets while nothing plays or runs.
    @Published var presetsShown = false
    /// The controller's clock.
    var clock: () -> Date = Date.init
}

/// What every island panel shares, owned by `IslandController`: the presentation, what Now Playing
/// shows, and the actions. The views see the music service only through this: the controller copies
/// the track, its art and the hidden controls in (each published only when it changes), and the
/// actions call back into the controller weakly, so the panels never keep it alive.
@MainActor
final class IslandViewState: ObservableObject {
    @Published var presentation: IslandPresentation = .hidden
    /// Compact Now Playing; nil with no track.
    @Published var compactTrack: CompactTrack?
    /// The battery's percent from the last reading (battery alerts on), for the low-battery pop-up;
    /// nil without a reading. Published only when the percent changes.
    @Published var batteryPercent: Int?
    /// The open island's player, observed separately.
    let player = PlayerViewState()
    /// The timer, observed separately.
    let timerState = TimerViewState()

    var onHover: (Bool) -> Void = { _ in }
    var onClick: () -> Void = {}
    var onCommand: (NowPlayingCommand) -> Void = { _ in }
    /// Seek to this many seconds.
    var onSeek: (Double) -> Void = { _ in }
    /// A seek drag started (true) or ended (false); the island doesn't close on hover-out meanwhile.
    var onSeekDrag: (Bool) -> Void = { _ in }
    /// Bring the player app to the front.
    var onOpenPlayer: () -> Void = {}
    /// Start a timer of this many seconds (a preset in the open island).
    var onStartTimer: (TimeInterval) -> Void = { _ in }
    var onCancelTimer: () -> Void = {}
}

/// The island on one screen: a black shape hanging from the top centre of its panel. Outside a
/// transition the panel is exactly the shape; during one the panel covers both shapes and the shape
/// springs inside it (`IslandWindowController`), its size and corners animated together. The content
/// is laid out at its shape's full size, pinned to the top centre and clipped by the shape, so the
/// growing shape reveals it instead of squeezing it; new content fades in from a blur and a slightly
/// smaller scale a beat after the shape starts moving, and old content fades out quickly. Nothing
/// animates outside a transition.
struct IslandRootView: View {
    @ObservedObject var content: IslandPanelContent
    @ObservedObject var state: IslandViewState
    let layout: IslandLayout

    var body: some View {
        let shape = IslandShape(topRadius: content.topRadius, bottomRadius: content.bottomRadius)
        // Hidden (the notch shape) draws nothing once its shrink has settled (`content.clear`): the
        // real notch is already black, and a black block would show in screenshots, recordings, screen
        // sharing and mirroring. Hover still works (the hosting view's tracking area doesn't depend on
        // drawing) and so do clicks (the window server delivers them over the panel's clear pixels,
        // gate G2; `contentShape` below covers SwiftUI).
        shape.fill(content.clear ? Color.clear : Color.black)
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    inner(content.shape)
                        .id(content.contentKey)
                        .transition(Self.contentTransition(content.motion))
                }
            }
            .overlay {
                if layout.isPill {
                    shape.stroke(Color.white.opacity(0.18), lineWidth: 1)
                }
            }
            .frame(width: content.size.width, height: content.size.height)
            .clipShape(shape)
            .contentShape(shape)
            // The notch, compact and pop-up shapes; in the open island only its notch strip, as the
            // content below the notch takes its own clicks.
            .onTapGesture { state.onClick() }
            .opacity(content.opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// In: from transparent, blurred and a little small, after the shape has started; out: a quick
    /// fade with a slight blur. Reduce Motion: fades only.
    static func contentTransition(_ motion: IslandMotion) -> AnyTransition {
        let shown = IslandContentEffect(opacity: 1, blur: 0, scale: 1)
        return .asymmetric(
            insertion: .modifier(active: IslandContentEffect(opacity: 0, blur: motion.contentBlur, scale: motion.contentScale),
                                 identity: shown)
                .animation(motion.contentInAnimation),
            removal: .modifier(active: IslandContentEffect(opacity: 0, blur: motion.contentBlur / 2, scale: 1),
                               identity: shown)
                .animation(motion.contentOut.animation))
    }

    @ViewBuilder private func inner(_ shapeState: IslandShapeState) -> some View {
        switch shapeState {
        case .compact:
            if content.presentation == .compact(.nowPlaying), let track = state.compactTrack {
                NowPlayingCompactView(track: track, layout: layout)
            } else if content.presentation == .compact(.timer) {
                TimerCompactView(timer: state.timerState, layout: layout)
            }
        case .expanded, .expandedWithTimer:
            NowPlayingExpandedView(player: state.player, timer: state.timerState, actions: state,
                                   layout: layout, shape: shapeState)
        case .popup:
            if case let .popup(alert) = content.presentation {
                AlertView(alert: alert, batteryPercent: state.batteryPercent, layout: layout)
            }
        case .none, .notch:
            EmptyView()
        }
    }
}

/// The content's state in its fade: at rest it is fully opaque, sharp and full size.
struct IslandContentEffect: ViewModifier {
    let opacity: Double
    let blur: CGFloat
    let scale: CGFloat

    func body(content: Content) -> some View {
        content
            .blur(radius: blur)
            .scaleEffect(scale, anchor: .top)
            .opacity(opacity)
    }
}

/// A rectangle with separate top and bottom corner radii (`UnevenRoundedRectangle` is macOS 14+).
struct IslandShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let t = min(topRadius, rect.width / 2, rect.height / 2)
        let b = min(bottomRadius, rect.width / 2, rect.height / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + t, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - t, y: rect.minY))
        if t > 0 {
            p.addArc(center: CGPoint(x: rect.maxX - t, y: rect.minY + t), radius: t,
                     startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        }
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - b))
        if b > 0 {
            p.addArc(center: CGPoint(x: rect.maxX - b, y: rect.maxY - b), radius: b,
                     startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        }
        p.addLine(to: CGPoint(x: rect.minX + b, y: rect.maxY))
        if b > 0 {
            p.addArc(center: CGPoint(x: rect.minX + b, y: rect.maxY - b), radius: b,
                     startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        }
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + t))
        if t > 0 {
            p.addArc(center: CGPoint(x: rect.minX + t, y: rect.minY + t), radius: t,
                     startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        }
        p.closeSubpath()
        return p
    }
}
