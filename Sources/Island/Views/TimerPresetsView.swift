import SwiftUI
import TesseractCore

/// The timer presets in the open island, under "Nothing playing": 1, 5, 10 and 25 minutes. A press
/// starts the timer; the island stays open (leaving it closes it as usual).
struct TimerPresetsView: View {
    let onStart: (TimeInterval) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(IslandTimer.presets, id: \.self) { duration in
                Button { onStart(duration) } label: {
                    Text(Self.title(duration))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                        .contentShape(Capsule())
                }
                .buttonStyle(IslandPressStyle())
                .accessibilityLabel("Start a \(Int(duration / 60))-minute timer")
            }
        }
    }

    /// "1 min", "5 min", "10 min", "25 min".
    static func title(_ duration: TimeInterval) -> String { "\(Int(duration / 60)) min" }
}

/// The running timer in the open island: a timer glyph, the remaining minutes and Cancel. The minutes
/// update at each minute boundary of the timer (an explicit timeline, so nothing ticks in between),
/// and only while this row is on screen.
struct TimerRow: View {
    @ObservedObject var timer: TimerViewState
    let onCancel: () -> Void

    var body: some View {
        let now = timer.clock()
        HStack(spacing: 8) {
            Image(systemName: "timer")   // SF Symbols 1 (macOS 11)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
            TimelineView(.explicit(Self.boundaries(of: timer.timer, after: now))) { context in
                Text(timer.timer.minutesLabel(at: context.date))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundColor(.white)
            }
            Text("left")
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.55))
            Spacer(minLength: 0)
            Button(action: onCancel) {
                Text("Cancel")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
                    .contentShape(Capsule())
            }
            .buttonStyle(IslandPressStyle())
            .accessibilityLabel("Cancel the timer")
        }
        .padding(.horizontal, 20)
        .accessibilityElement(children: .contain)
    }

    /// Every date the minutes label changes from `now` until the timer's last minute.
    static func boundaries(of timer: IslandTimer, after now: Date) -> [Date] {
        var dates: [Date] = []
        var next = timer.nextMinuteBoundary(after: now)
        while let date = next {
            dates.append(date)
            next = timer.nextMinuteBoundary(after: date)
        }
        return dates
    }
}
