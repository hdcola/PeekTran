/// Whether Input Monitoring should read as granted.
///
/// `CGPreflightListenEventAccess()` can answer "no" while the key listener
/// works (observed: the app absent from System Settings' Input Monitoring list
/// and double ⌘C still heard). What the user cares about is whether the
/// listener can hear keys, so a live listener counts as granted — a working
/// feature is never shown as missing a permission.
public enum InputMonitoringStatus {
    public static func isGranted(preflight: Bool, listenerActive: Bool) -> Bool {
        preflight || listenerActive
    }

    /// Whether a change of the displayed permission state needs the listener
    /// restarted. A listener that is already running is left alone: restarting
    /// it would flip the state back and forth.
    public static func needsListenerRestart(listenerActive: Bool) -> Bool {
        !listenerActive
    }
}
