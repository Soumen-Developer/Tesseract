import Foundation
import TesseractCore

/// A system monitor behind one alert switch. Making one touches nothing; `start` registers with the
/// system and `stop` unregisters everything it registered. Both are safe to call twice.
@MainActor
public protocol IslandAlertMonitor: AnyObject {
    func start()
    func stop()
}

/// The Bluetooth monitor also reports whether Tesseract may use Bluetooth.
@MainActor
public protocol IslandBluetoothMonitoring: IslandAlertMonitor {
    var currentAccess: BluetoothMonitor.Access { get }
}

/// How `IslandController` makes its monitors. Each is made only when its switch is turned on (with
/// the island on) and dropped when it's turned off; tests pass fakes that never touch the system.
public struct IslandMonitors {
    public var power: @MainActor (_ onReading: @escaping (BatteryReading) -> Void) -> IslandAlertMonitor
    public var wifi: @MainActor (_ onChange: @escaping (Bool) -> Void) -> IslandAlertMonitor
    public var bluetooth: @MainActor (
        _ onEvent: @escaping (_ connected: Bool, _ name: String, _ major: UInt32, _ minor: UInt32) -> Void
    ) -> IslandBluetoothMonitoring

    public init(power: @escaping @MainActor (_ onReading: @escaping (BatteryReading) -> Void) -> IslandAlertMonitor,
                wifi: @escaping @MainActor (_ onChange: @escaping (Bool) -> Void) -> IslandAlertMonitor,
                bluetooth: @escaping @MainActor (
                    _ onEvent: @escaping (_ connected: Bool, _ name: String, _ major: UInt32, _ minor: UInt32) -> Void
                ) -> IslandBluetoothMonitoring) {
        self.power = power
        self.wifi = wifi
        self.bluetooth = bluetooth
    }

    /// The real monitors: IOKit power sources, `NWPathMonitor`, IOBluetooth.
    public static var system: IslandMonitors {
        IslandMonitors(power: { PowerSourceMonitor(onReading: $0) },
                       wifi: { WiFiMonitor(onChange: $0) },
                       bluetooth: { BluetoothMonitor(onEvent: $0) })
    }
}
