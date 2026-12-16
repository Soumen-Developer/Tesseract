import CoreBluetooth
import Foundation
import IOBluetooth

/// A registered notification that can be withdrawn (`IOBluetoothUserNotification`, or a test fake).
protocol BluetoothNotificationToken: AnyObject {
    func unregister()
}

extension IOBluetoothUserNotification: BluetoothNotificationToken {}

/// Bluetooth devices connecting and disconnecting, through IOBluetooth user notifications: one for
/// connections, and one disconnect notification per connected device. Making a monitor touches
/// nothing; the first IOBluetooth call is in `start`, which is what makes macOS 14+ ask for Bluetooth
/// access, so the controller makes and starts one only when Bluetooth alerts are switched on. Every
/// returned notification is kept and unregistered on `stop`.
///
/// Devices already connected are reported (as connected) right after `start`, possibly from inside
/// the register call itself; the controller's `BluetoothAlertGate` keeps those quiet. Device names are
/// handed on for the pop-up only.
@MainActor
public final class BluetoothMonitor: NSObject, IslandBluetoothMonitoring {
    public enum Access: Equatable { case allowed, denied, unknown }

    /// What the monitor needs from one device.
    struct Device {
        let key: String
        let name: String
        let major: UInt32
        let minor: UInt32
    }

    typealias RegisterConnect = @MainActor (BluetoothMonitor) -> BluetoothNotificationToken?

    private let onEvent: (_ connected: Bool, _ name: String, _ major: UInt32, _ minor: UInt32) -> Void
    private let registerConnect: RegisterConnect
    /// Set before registering, so devices reported from inside the register call are handled.
    private var running = false
    private var connectNotification: BluetoothNotificationToken?
    /// Disconnect notifications by device address.
    private var disconnectNotifications: [String: BluetoothNotificationToken] = [:]

    public convenience init(onEvent: @escaping (_ connected: Bool, _ name: String, _ major: UInt32, _ minor: UInt32) -> Void) {
        self.init(onEvent: onEvent, registerConnect: { monitor in
            IOBluetoothDevice.register(forConnectNotifications: monitor,
                                       selector: #selector(BluetoothMonitor.deviceConnected(_:device:)))
        })
    }

    /// `registerConnect` registers for connect notifications (tests pass a fake that never touches
    /// Bluetooth).
    init(onEvent: @escaping (_ connected: Bool, _ name: String, _ major: UInt32, _ minor: UInt32) -> Void,
         registerConnect: @escaping RegisterConnect) {
        self.onEvent = onEvent
        self.registerConnect = registerConnect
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

    /// Test hook: how many devices have a disconnect notification.
    var disconnectRegistrationCount: Int { disconnectNotifications.count }

    public func start() {
        guard !running else { return }
        running = true
        connectNotification = registerConnect(self)
    }

    public func stop() {
        running = false
        connectNotification?.unregister()
        connectNotification = nil
        for notification in disconnectNotifications.values { notification.unregister() }
        disconnectNotifications = [:]
    }

    @objc private func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        connected(Self.device(device)) {
            device.register(forDisconnectNotification: self, selector: #selector(self.deviceDisconnected(_:device:)))
        }
    }

    @objc private func deviceDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        note.unregister()
        disconnected(Self.device(device))
    }

    /// A device connected: register its disconnect notification (once per device), then report it.
    func connected(_ device: Device, registerDisconnect: () -> BluetoothNotificationToken?) {
        guard running else { return }
        if disconnectNotifications[device.key] == nil, let notification = registerDisconnect() {
            disconnectNotifications[device.key] = notification
        }
        onEvent(true, device.name, device.major, device.minor)
    }

    /// A device disconnected; its notification has fired (and was unregistered by the caller).
    func disconnected(_ device: Device) {
        guard running else { return }
        disconnectNotifications[device.key] = nil
        onEvent(false, device.name, device.major, device.minor)
    }

    private static func device(_ device: IOBluetoothDevice) -> Device {
        Device(key: device.addressString ?? String(describing: ObjectIdentifier(device)),
               name: device.name ?? "Bluetooth device",
               major: device.deviceClassMajor, minor: device.deviceClassMinor)
    }
}
