import AppKit
import QuartzCore
import SwiftUI
import TesseractCore

/// Compact timer: the remaining minutes left of the notch and the countdown ring on its right. On a
/// pill (no notch) the same two sit at the pill's ends, with "Timer" in the middle. The minutes are
/// text set by the controller once a minute; the ring is the only thing that moves.
struct TimerCompactView: View {
    static let ringSide: CGFloat = 16

    @ObservedObject var timer: TimerViewState
    let layout: IslandLayout

    var body: some View {
        let side = IslandLayout.compactSide
        HStack(spacing: 0) {
            Text(timer.minutes)
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundColor(.white.opacity(0.9))
                .lineLimit(1)
                .frame(width: side, height: layout.base.height)
                .accessibilityLabel("\(timer.minutes) left")
            middle
                .frame(width: layout.base.width, height: layout.base.height)
            TimerRingView(timer: timer.timer, epoch: timer.ringEpoch, clock: timer.clock)
                .frame(width: Self.ringSide, height: Self.ringSide)
                .frame(width: side, height: layout.base.height)
                .accessibilityLabel("Timer")
        }
        .frame(width: layout.size(for: .compact).width, height: layout.base.height)
    }

    @ViewBuilder private var middle: some View {
        if layout.isPill {
            Text("Timer")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white.opacity(0.85))
        } else {
            Color.clear   // the notch itself
        }
    }
}

/// The countdown ring: a `CAShapeLayer` whose `strokeEnd` runs one Core Animation animation from the
/// timer's progress now down to 0 over the time left, so the app does no work per frame (SwiftUI's
/// `.trim` under a long animation would recompute every frame on macOS 13). The animation restarts
/// from the wall-clock end date when the view (re)appears and when `epoch` changes (after wake: Core
/// Animation's clock may stop during sleep).
struct TimerRingView: NSViewRepresentable {
    let timer: IslandTimer
    let epoch: Int
    let clock: () -> Date

    func makeNSView(context: Context) -> TimerRingNSView {
        let view = TimerRingNSView(frame: .zero)
        view.clock = clock
        view.update(timer: timer, epoch: epoch)
        return view
    }

    func updateNSView(_ view: TimerRingNSView, context: Context) {
        view.clock = clock
        view.update(timer: timer, epoch: epoch)
    }
}

final class TimerRingNSView: NSView {
    static let animationKey = "countdown"
    static let lineWidth: CGFloat = 2.5

    var clock: () -> Date = Date.init
    /// The moving ring (tests read its animation).
    let ringLayer = CAShapeLayer()
    private let trackLayer = CAShapeLayer()
    private var timer = IslandTimer()
    private var epoch: Int?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for (shape, alpha) in [(trackLayer, 0.22), (ringLayer, 0.95)] {
            shape.fillColor = nil
            shape.strokeColor = NSColor.white.withAlphaComponent(alpha).cgColor
            shape.lineWidth = Self.lineWidth
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
        ringLayer.strokeEnd = 0
        layoutRing()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Restarts the animation when the timer or the epoch changed; the same values again leave the
    /// running animation alone.
    func update(timer: IslandTimer, epoch: Int) {
        guard timer != self.timer || epoch != self.epoch else { return }
        self.timer = timer
        self.epoch = epoch
        restart()
    }

    override func layout() {
        super.layout()
        layoutRing()
    }

    /// Shown again (a new window, or back on screen): start again from the end date.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateContentsScale()
        if window != nil { restart() }
    }

    /// Moved to a screen with another scale (Retina and not).
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateContentsScale()
    }

    /// Hand-added layers don't follow the window's scale by themselves: without this the ring is
    /// drawn at 1× and looks blurry on Retina.
    private func updateContentsScale() {
        guard let scale = window?.backingScaleFactor else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [trackLayer, ringLayer] where shape.contentsScale != scale {
            shape.contentsScale = scale
        }
        CATransaction.commit()
    }

    private func layoutRing() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let inset = Self.lineWidth / 2
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let radius = max(0, min(rect.width, rect.height) / 2)
        let path = CGMutablePath()
        // From 12 o'clock, clockwise on screen (the layer's y axis points up).
        path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: radius,
                    startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for shape in [trackLayer, ringLayer] {
            shape.frame = bounds
            shape.path = path
        }
        CATransaction.commit()
    }

    private func restart() {
        ringLayer.removeAnimation(forKey: Self.animationKey)
        let now = clock()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ringLayer.strokeEnd = 0   // the model value: where the animation ends
        CATransaction.commit()
        guard let remaining = timer.remaining(at: now), remaining > 0 else { return }
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = timer.progress(at: now)
        animation.toValue = 0.0
        animation.duration = remaining
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        animation.isRemovedOnCompletion = false
        animation.fillMode = .forwards
        ringLayer.add(animation, forKey: Self.animationKey)
    }
}
