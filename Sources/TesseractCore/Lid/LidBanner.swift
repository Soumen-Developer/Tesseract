import Foundation

/// Why the last full-desktop lid session fell back to wallpaper-only.
public enum LidCaptureFailure: Equatable {
    /// Screen Recording was denied (or isn't in effect yet).
    case permission
    /// Anything else (the stream couldn't start or stopped).
    case error
}

/// What the Lid Effects page warns about, derived from the requested mode, the Screen Recording
/// preflight and the last capture failure. Nothing to say unless Whole desktop is requested.
public enum LidBanner: Equatable {
    case none
    /// Whole desktop is chosen but runs as wallpaper-only until Screen Recording is allowed (or,
    /// when macOS already says it is allowed, until it takes effect after a relaunch).
    case needsScreenRecording
    /// Whole desktop is allowed but couldn't start: the last session used the wallpaper instead.
    case captureFailed

    public static func make(requested: LidMode, screenCaptureAllowed: Bool, failure: LidCaptureFailure?) -> LidBanner {
        guard requested == .fullDesktop else { return .none }
        guard screenCaptureAllowed else { return .needsScreenRecording }
        switch failure {
        case .permission: return .needsScreenRecording
        case .error: return .captureFailed
        case nil: return .none
        }
    }

    /// Whether a recorded capture failure still applies after a lid apply: it is dropped once the
    /// requested mode no longer needs capture, or when Screen Recording has just become allowed.
    public static func keepsFailure(requested: LidMode, wasAllowed: Bool, isAllowed: Bool) -> Bool {
        requested == .fullDesktop && !(isAllowed && !wasAllowed)
    }
}
