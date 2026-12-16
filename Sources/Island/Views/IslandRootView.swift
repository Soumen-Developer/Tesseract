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

    var onHover: (Bool) -> Void = { _ in }
    var onClick: () -> Void = {}
    var onCollapse: () -> Void = {}
    var onCommand: (NowPlayingCommand) -> Void = { _ in }
    /// Seek to this many seconds.
    var onSeek: (Double) -> Void = { _ in }
    /// Bring the player app to the front.
    var onOpenPlayer: () -> Void = {}
}

/// The island on one screen. It fills its panel, which is sized to the current shape, so the black
/// shape is the whole window. The window's frame animation is the only motion on a state change;
/// the shape has no SwiftUI animation of its own, so it always fills the window. The content is
/// laid out at its shape's full size, pinned to the top centre and clipped by the shape, so a
/// growing window reveals it instead of squeezing it.
struct IslandRootView: View {
    @ObservedObject var content: IslandPanelContent
    @ObservedObject var state: IslandViewState
    let layout: IslandLayout

    var body: some View {
        let shapeState = content.shape
        let radii = layout.radii(for: shapeState)
        let shape = IslandShape(topRadius: radii.top, bottomRadius: radii.bottom)
        shape.fill(Color.black)
            .overlay(alignment: .top) { inner(shapeState) }
            .overlay {
                if layout.isPill {
                    shape.stroke(Color.white.opacity(0.18), lineWidth: 1)
                }
            }
            .clipShape(shape)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(shape)
            // The notch, compact and pop-up shapes; in the open island only its notch strip, as the
            // content below the notch takes its own clicks.
            .onTapGesture { state.onClick() }
    }

    @ViewBuilder private func inner(_ shapeState: IslandShapeState) -> some View {
        switch shapeState {
        case .compact:
            if state.presentation == .compact(.nowPlaying), let track = state.compactTrack {
                NowPlayingCompactView(track: track, layout: layout)
            }
        case .expanded:
            NowPlayingExpandedView(player: state.player, actions: state, layout: layout)
        case .popup:
            if case let .popup(alert) = state.presentation {
                AlertView(alert: alert, batteryPercent: state.batteryPercent, layout: layout)
            }
        case .none, .notch:
            EmptyView()
        }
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
