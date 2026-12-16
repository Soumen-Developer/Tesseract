import SwiftUI
import TesseractCore

/// One pop-up: a symbol and one short line, white on black. On a notch it sits in the strip the
/// pop-up drops below the notch (the notch itself hides whatever is drawn level with it); on a pill
/// it fills the pill. Nothing in it moves.
struct AlertView: View {
    struct Content: Equatable {
        var symbol: String
        var text: String
    }

    let alert: IslandAlert
    /// The battery's current percent, from the last reading; nil without one.
    let batteryPercent: Int?
    let layout: IslandLayout

    var body: some View {
        let content = Self.content(for: alert, batteryPercent: batteryPercent)
        let size = layout.size(for: .popup)
        let rowHeight = layout.isPill ? layout.base.height : IslandLayout.popupDrop
        HStack(spacing: 7) {
            Image(systemName: content.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
            Text(content.text)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 14)
        .frame(width: size.width, height: rowHeight)
        .frame(width: size.width, height: size.height, alignment: .bottom)
        .accessibilityElement(children: .combine)
    }

    /// The symbol and the line for an alert. Low battery shows the current percent (the alert carries
    /// the threshold it crossed). All symbols are from SF Symbols 3 or earlier (macOS 12+).
    static func content(for alert: IslandAlert, batteryPercent: Int?) -> Content {
        switch alert {
        case let .pluggedIn(percent):
            return Content(symbol: "battery.100.bolt", text: "Charging · \(percent) %")
        case let .unplugged(percent):
            return Content(symbol: batterySymbol(percent), text: "On battery · \(percent) %")
        case .fullyCharged:
            return Content(symbol: "battery.100", text: "Fully charged")
        case let .lowBattery(threshold):
            let percent = batteryPercent ?? threshold
            return Content(symbol: batterySymbol(percent), text: "Battery low · \(percent) %")
        case let .bluetoothConnected(name, kind):
            return Content(symbol: symbol(for: kind), text: "\(name) connected")
        case let .bluetoothDisconnected(name, kind):
            return Content(symbol: symbol(for: kind), text: "\(name) disconnected")
        case .wifiConnected:
            return Content(symbol: "wifi", text: "Wi-Fi connected")
        case .wifiDisconnected:
            return Content(symbol: "wifi.slash", text: "Wi-Fi disconnected")
        case .timerDone:
            return Content(symbol: "timer", text: "Timer done")
        }
    }

    private static func batterySymbol(_ percent: Int) -> String {
        switch percent {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }

    private static func symbol(for kind: BluetoothKind) -> String {
        switch kind {
        case .headphones: return "headphones"
        case .speaker: return "hifispeaker.fill"
        case .keyboard: return "keyboard"
        case .mouse: return "computermouse.fill"
        case .gameController: return "gamecontroller.fill"
        case .generic: return "dot.radiowaves.left.and.right"
        }
    }
}
