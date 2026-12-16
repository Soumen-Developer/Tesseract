import AppKit
import SwiftUI
import TesseractCore

/// What every island panel shares, owned by `IslandController`: the presentation, what Now Playing
/// shows, and the actions. The views see the music service only through this: the controller copies
/// the track, its art and the hidden controls in, and the actions call back into the controller
/// weakly, so the panels never keep it alive.
@MainActor
final class IslandViewState: ObservableObject {
    @Published var presentation: IslandPresentation = .hidden
    /// The current track, without its raw artwork bytes (those become `artwork`).
    @Published var track: NowPlayingInfo?
    /// The track's artwork, scaled down by `ArtworkCache`; nil shows a placeholder.
    @Published var artwork: NSImage?
    /// Controls that failed for the current player.
    @Published var hiddenCommands: Set<NowPlayingCommand> = []
    /// Seeking failed for the current player.
    @Published var seekHidden = false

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
            if state.presentation == .compact(.nowPlaying), let info = state.track {
                NowPlayingCompactView(info: info, artwork: state.artwork, layout: layout)
            }
        case .expanded:
            NowPlayingExpandedView(state: state, layout: layout)
        case .none, .notch, .popup:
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
