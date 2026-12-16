import OSLog
import SwiftUI
import TesseractCore

private let viewLog = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "island")

/// What every island panel shares, owned by `IslandController`: the presentation (for the content
/// that comes later) and the actions. The actions call back into the controller weakly, so the
/// panels never keep it alive.
@MainActor
final class IslandViewState: ObservableObject {
    @Published var presentation: IslandPresentation = .hidden

    var onHover: (Bool) -> Void = { _ in }
    var onClick: () -> Void = {}
    var onCollapse: () -> Void = {}
}

/// The island on one screen. It fills its panel, which is sized to the current shape, so the black
/// shape is the whole window. In this stage it draws only the shape; the content comes later.
/// The window's frame animation is the only motion (on a state change); the shape has no SwiftUI
/// animation of its own, so it always fills the window and never lags behind it.
struct IslandRootView: View {
    @ObservedObject var content: IslandPanelContent
    let actions: IslandViewState
    let layout: IslandLayout

    var body: some View {
        let state = content.shape
        let radii = layout.radii(for: state)
        let shape = IslandShape(topRadius: radii.top, bottomRadius: radii.bottom)
        ZStack(alignment: .bottom) {
            shape.fill(Color.black)
            if layout.isPill {
                shape.stroke(Color.white.opacity(0.18), lineWidth: 1)
            }
            if state == .expanded {
                placeholderButton
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(shape)
        .onTapGesture { actions.onClick() }
    }

    /// A stand-in hit area for the first-click check (gate G2): it closes the island at once.
    /// Replaced by the real controls in the next task.
    private var placeholderButton: some View {
        Button {
            viewLog.info("island placeholder clicked")
            actions.onCollapse()
        } label: {
            Image(systemName: "chevron.up")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.7))
                .frame(width: 44, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.bottom, 10)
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
