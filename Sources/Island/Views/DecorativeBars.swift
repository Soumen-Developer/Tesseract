import SwiftUI

/// Four little bars beside the title. They are decorative (3a has no audio analysis) and move only
/// while the island is open and the music plays; otherwise they sit still and dim. Paused or closed,
/// the moving version leaves the hierarchy, so its repeating animation stops with it.
struct DecorativeBars: View {
    let isAnimating: Bool

    static let barWidth: CGFloat = 2.5
    static let spacing: CGFloat = 2
    static let height: CGFloat = 14
    static let width: CGFloat = 4 * barWidth + 3 * spacing

    var body: some View {
        Group {
            if isAnimating {
                MovingBars()
            } else {
                HStack(alignment: .bottom, spacing: Self.spacing) {
                    ForEach(0..<4, id: \.self) { _ in Bar(scale: 0.3) }
                }
                .opacity(0.45)
            }
        }
        .frame(width: Self.width, height: Self.height, alignment: .bottom)
        .accessibilityHidden(true)
    }
}

/// Each bar has its own range and speed, so they never move in step.
private struct MovingBars: View {
    private static let low: [CGFloat] = [0.30, 0.45, 0.25, 0.40]
    private static let high: [CGFloat] = [0.95, 0.70, 1.00, 0.60]
    private static let durations: [Double] = [0.42, 0.55, 0.36, 0.48]

    @State private var up = false

    var body: some View {
        HStack(alignment: .bottom, spacing: DecorativeBars.spacing) {
            ForEach(0..<4, id: \.self) { i in
                Bar(scale: up ? Self.high[i] : Self.low[i])
                    .animation(.easeInOut(duration: Self.durations[i]).repeatForever(autoreverses: true), value: up)
            }
        }
        .onAppear { up = true }
    }
}

private struct Bar: View {
    let scale: CGFloat

    var body: some View {
        Capsule()
            .fill(Color.white.opacity(0.85))
            .frame(width: DecorativeBars.barWidth, height: DecorativeBars.height)
            .scaleEffect(x: 1, y: scale, anchor: .bottom)
    }
}
