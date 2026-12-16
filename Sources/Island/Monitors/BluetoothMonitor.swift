import CoreBluetooth
import Foundation
import IOBluetooth

/// Bluetooth devices connecting and disconnecting, through IOBluetooth user notifications: one for
/// connections, and one disconnect notification per connected device. Making a monitor touches
/// nothing; the first IOBluetooth call is in `start`, which is what makes macOS 14+ ask for Bluetooth
/// access, so the controller makes and starts one only when Bluetooth alerts are switched on. Every
/// returned notification is kept and unregistered on `stop`.
///
/// Devices already connected are reported (as connected) right after `start`; the controller's
/// `BluetoothAlertGate` keeps those quiet. Device names are handed on for the pop-up only.
@MainActor
public final class BluetoothMonitor: NSObject, IslandBluetoothMonitoring {
    public enum Access: Equatable { case allowed, denied, unknown }

    private let onEvent: (_ connected: Bool, _ name: String, _ major: UInt32, _ minor: UInt32) -> Void
    private var connectNotification: IOBluetoothUserNotification?
    /// Disconnect notifications by device address.
    private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]

    public init(onEvent: @escaping (_ connected: Bool, _ name: String, _ major: UInt32, _ minor: UInt32) -> Void) {
        self.onEvent = onEvent
        super.init()
    }

    deinit {
        connectNotification?.unregister()
        for notification in disconnectNotifications.values { notification.unregister() }
    }

    /// From `CBManager.authorization` (a class property, which never asks): `.denied` and `.restricted`
    /// are denied; `.notDetermined` is unknown (on macOS 13 alerts may work while it reads so).
    public static var access: Access {
        switch CBManager.authorization {
        case .allowedAlways: return .allowed
        case .denied, .restricted: return .denied
        case .notDetermined: return .unknown
        @unknown default: return .unknown
        }
    }

    public var currentAccess: Access { Self.access }

    public func start() {
        guard connectNotification == nil else { return }
        connectNotification = IOBluetoothDevice.register(forConnectNotifications: self,
                                                         selector: #selector(deviceConnected(_:device:)))
    }

    public func stop() {
        connectNotification?.unregister()
        connectNotification = nil
        for notification in disconnectNotifications.values { notification.unregister() }
        disconnectNotifications = [:]
    }

    @objc private func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard connectNotification != nil else { return }
        let key = Self.key(for: device)
        if disconnectNotifications[key] == nil,
           let notification = device.register(forDisconnectNotification: self,
                                               selector: #selector(deviceDisconnected(_:device:))) {
            disconnectNotifications[key] = notification
        }
        report(device, connected: true)
    }

    @objc private func deviceDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard connectNotification != nil else { return }
        note.unregister()
        disconnectNotifications[Self.key(for: device)] = nil
        report(device, connected: false)
    }

    private func report(_ device: IOBluetoothDevice, connected: Bool) {
        onEvent(connected, device.name ?? "Bluetooth device", device.deviceClassMajor, device.deviceClassMinor)
    }

    private static func key(for device: IOBluetoothDevice) -> String {
        device.addressString ?? String(describing: ObjectIdentifier(device))
    }
}
