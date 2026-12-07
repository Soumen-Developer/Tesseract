import Foundation

/// Pure math for the MacBook lid angle: report decoding, fold progress, smoothing.
public enum LidMath {
    /// Decodes the lid-angle HID feature report (ID 1, little-endian degrees in bytes 1...2); layout credited to Sam Henri Gold's LidAngleSensor (Apache-2.0).
    public static func decodeReport(_ bytes: [UInt8]) -> Double? {
        guard bytes.count >= 3, bytes[0] == 1 else { return nil }
        let value = Int(bytes[1]) | (Int(bytes[2]) << 8)
        guard (0...180).contains(value) else { return nil }
        return Double(value)
    }

    /// Smoothstep progress from `threshold` (0) down to 5 degrees (1). Threshold is clamped to 60...140.
    public static func progress(angle: Double, threshold: Double) -> Double {
        guard angle.isFinite, threshold.isFinite else { return 0 }
        let th = min(140, max(60, threshold))
        let t = min(1, max(0, (th - angle) / (th - 5)))
        return t * t * (3 - 2 * t)
    }

    /// Exponential approach (time constant 0.045 s); snaps to the target when within 0.0001.
    public static func smooth(current: Double, target: Double, dt: Double) -> Double {
        guard current.isFinite, target.isFinite, dt.isFinite else { return 0 }
        let alpha = 1 - exp(-max(0, dt) / 0.045)
        let next = current + (target - current) * alpha
        return abs(target - next) < 0.0001 ? target : next
    }
}
