import Foundation

/// Whether "translate on double ⌘C" is on, for a user who may never have
/// touched the switch. `stored` is the saved choice (nil = never chosen).
/// Until there is one the feature follows the Input Monitoring permission:
/// granting it can only mean the user wants the feature.
public enum DoubleCopyPreference {
    public static func isEnabled(stored: Bool?, hasPermission: Bool) -> Bool {
        stored ?? hasPermission
    }

    /// Whether a change of the permission should switch the feature on now.
    public static func shouldEnable(stored: Bool?, permissionGranted: Bool) -> Bool {
        stored == nil && permissionGranted
    }
}
