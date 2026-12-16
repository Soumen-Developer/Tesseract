import Foundation
import Network

/// Whether Wi-Fi has a usable path: `NWPathMonitor` limited to Wi-Fi, on a private queue, each update
/// handed on (main) as connected or not, and only when that changes. No network name is read. A cancelled `NWPathMonitor` can't be
/// restarted, so each `start` makes a new one; updates from a stopped one are ignored.
@MainActor
public final class WiFiMonitor: IslandAlertMonitor {
    private let onChange: (Bool) -> Void
    private let queue = DispatchQueue(label: "io.github.soumen-developer.tesseract.wifi")
    private var monitor: NWPathMonitor?
    /// The last status handed on; updates that don't change it (DNS, gateway, address) stop here.
    private var lastConnected: Bool?

    public init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
    }

    deinit {
        monitor?.cancel()
    }

    public func start() {
        guard monitor == nil else { return }
        let made = NWPathMonitor(requiredInterfaceType: .wifi)
        let id = ObjectIdentifier(made)
        made.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let current = self.monitor, ObjectIdentifier(current) == id else { return }
                    self.pathUpdated(connected: connected)
                }
            }
        }
        monitor = made
        lastConnected = nil   // the first update after a start is always handed on (the baseline)
        made.start(queue: queue)
    }

    public func stop() {
        monitor?.cancel()
        monitor = nil
    }

    /// One path update from the current monitor: handed on only when the status changed.
    func pathUpdated(connected: Bool) {
        guard connected != lastConnected else { return }
        lastConnected = connected
        onChange(connected)
    }
}
