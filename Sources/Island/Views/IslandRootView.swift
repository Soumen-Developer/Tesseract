import OSLog
import SwiftUI
import TesseractCore

private let viewLog = Logger(subsystem: "io.github.soumen-developer.tesseract", category: "island")

/// What every island panel shows, owned by `IslandController`. The actions call back into the
/// controller weakly, so the panels never keep it alive.
@MainActor
final class IslandViewState: ObservableObject {
    @Published var presentation: IslandPresentation = .hidden
    /// Screens (by `IslandScreen.id`) showing a full-screen app.
    @Published var fullScreenIDs: Set<String> = []

    var onHover: (Bool) -> Void = { _ in }
    var onClick: () -> Void = {}
    var onCollapse: () -> Void = {}
}

/// The island on one screen. In this stage it draws only the black shape for each state; the content
/// comes later. Nothing animates while Hidden or Compact: the spring runs only on a state change.
struct IslandRootView: View {
    @ObservedObject var state: IslandViewState
    let layout: IslandLayout

    private var shapeState: IslandShapeState {
        IslandShapeState.drawn(state.presentation, isPill: layout.isPill,
                               fullScreen: state.fullScreenIDs.contains(layout.screenID))
    }

    var body: some View {
        let shapeState = self.shapeState
        let size = layout.size(for: shapeState)
        let radii = layout.radii(for: shapeState)
        let shape = IslandShape(topRadius: radii.top, bottomRadius: radii.bottom)
        VStack(spacing: 0) {
            if shapeState != .none {
                ZStack(alignment: .bottom) {
                    shape.fill(Color.black)
                    if layout.isPill {
                        shape.stroke(Color.white.opacity(0.18), lineWidth: 1)
                    }
                    if shapeState == .expanded {
                        placeholderButton
                    }
                }
                .frame(width: size.width, height: size.height)
                .contentShape(shape)
                .onHover { inside in state.onHover(inside) }
                .onTapGesture { state.onClick() }
            }
            Spacer(minLength: 0)
        }
        .frame(width: layout.panelFrame.width, height: layout.panelFrame.height, alignment: .top)
        .animation(.spring(response: 0.35, dampingFraction: 0.82), value: shapeState)
    }

    /// A stand-in hit area for the first-click check (gate G2): it closes the island at once.
    /// Replaced by the real controls in the next task.
    private var placeholderButton: some View {
        Button {
            viewLog.log("island placeholder clicked")
            state.onCollapse()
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
