import Foundation

public enum BluetoothKind: Equatable { case headphones, speaker, keyboard, mouse, gameController, generic }

public enum IslandAlertKind { case battery, bluetooth, wifi, timer }

public enum IslandAlert: Equatable {
    case pluggedIn(percent: Int), unplugged(percent: Int), fullyCharged, lowBattery(percent: Int)
    case bluetoothConnected(name: String, kind: BluetoothKind), bluetoothDisconnected(name: String, kind: BluetoothKind)
    case wifiConnected, wifiDisconnected, timerDone

    public var kind: IslandAlertKind {
        switch self {
        case .pluggedIn, .unplugged, .fullyCharged, .lowBattery: return .battery
        case .bluetoothConnected, .bluetoothDisconnected: return .bluetooth
        case .wifiConnected, .wifiDisconnected: return .wifi
        case .timerDone: return .timer
        }
    }

    /// How long the pop-up stays up: 30 s for the timer, else 3 s.
    public var duration: TimeInterval { self == .timerDone ? 30 : 3 }
}

public enum IslandCompact: Equatable { case nowPlaying, timer }

public enum IslandPresentation: Equatable { case hidden, compact(IslandCompact), expanded, popup(IslandAlert) }

/// Pure island state machine. No timers: the host applies hover delays, schedules one
/// one-shot timer for `pausedGraceDeadline`, and calls `popupFinished()` when a pop-up's
/// `duration` elapses or it is clicked.
public struct IslandModel {
    public static let maxQueuedAlerts = 3
    public static let pausedGrace: TimeInterval = 10

    public private(set) var presentation: IslandPresentation = .hidden
    public private(set) var pausedGraceDeadline: Date?

    private var hasTrack = false
    private var isPlaying = false
    private var timerRunning = false
    private var expandable = false
    private var expanded = false
    private var current: IslandAlert?
    private var queue: [IslandAlert] = []   // waiting alerts only

    public init() {}

    public mutating func setNowPlaying(hasTrack: Bool, isPlaying: Bool, now: Date) {
        let wasPlaying = self.isPlaying && self.hasTrack
        if !hasTrack {
            pausedGraceDeadline = nil
        } else if isPlaying {
            pausedGraceDeadline = nil
        } else if wasPlaying {
            pausedGraceDeadline = now.addingTimeInterval(Self.pausedGrace)
        }
        self.hasTrack = hasTrack
        self.isPlaying = hasTrack && isPlaying
        refresh()
    }

    public mutating func pausedGraceEnded(now: Date) {
        guard let deadline = pausedGraceDeadline, now >= deadline else { return }
        pausedGraceDeadline = nil
        refresh()
    }

    public mutating func setTimerRunning(_ running: Bool) {
        timerRunning = running
        refresh()
    }

    public mutating func setExpandable(_ canExpand: Bool) {
        expandable = canExpand
        if !canExpand, expanded {
            expanded = false
            advance()
        }
        refresh()
    }

    public mutating func enqueue(_ alert: IslandAlert) {
        if current == nil && !expanded {
            current = alert
        } else {
            queue.append(alert)
            if queue.count > Self.maxQueuedAlerts { queue.removeFirst() }
        }
        refresh()
    }

    public mutating func popupFinished() {
        guard current != nil else { return }
        current = nil
        advance()
        refresh()
    }

    public mutating func setExpanded(_ expanded: Bool) {
        if expanded {
            guard expandable, !self.expanded else { return }
            if let shown = current {
                queue.insert(shown, at: 0)
                current = nil
            }
            self.expanded = true
        } else {
            guard self.expanded else { return }
            self.expanded = false
            advance()
        }
        refresh()
    }

    public mutating func dropAlerts(of kind: IslandAlertKind) {
        queue.removeAll { $0.kind == kind }
        if let shown = current, shown.kind == kind {
            current = nil
            advance()
        }
        refresh()
    }

    // MARK: - Private

    private mutating func advance() {
        guard !expanded, current == nil, !queue.isEmpty else { return }
        current = queue.removeFirst()
    }

    private var nowPlayingVisible: Bool {
        hasTrack && (isPlaying || pausedGraceDeadline != nil)
    }

    private mutating func refresh() {
        if expanded {
            presentation = .expanded
        } else if let alert = current {
            presentation = .popup(alert)
        } else if nowPlayingVisible {
            presentation = .compact(.nowPlaying)
        } else if timerRunning {
            presentation = .compact(.timer)
        } else {
            presentation = .hidden
        }
    }
}
