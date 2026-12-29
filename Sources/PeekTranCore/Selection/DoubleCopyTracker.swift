import Foundation

/// The decision logic behind "translate on double ⌘C", free of any event
/// source so it can run on whichever thread hears the keystrokes and be tested.
public struct DoubleCopyTracker: Sendable {
    private var detector = DoubleCopyDetector()
    private var lastFrontmost: Int32?

    public init() {}

    /// Feeds one key-down. `isCopy` is whether it was a plain ⌘C. Returns true
    /// when it completes a double.
    ///
    /// Any other key between two ⌘C presses breaks the sequence, and so does
    /// switching application: two copies in different applications are not a
    /// double.
    public mutating func handle(isCopy: Bool, frontmostProcess: Int32?, time: TimeInterval) -> Bool {
        guard isCopy else {
            detector.reset()
            return false
        }
        if frontmostProcess != lastFrontmost {
            detector.reset()
            lastFrontmost = frontmostProcess
        }
        return detector.registerCopy(at: time)
    }

    public mutating func reset() {
        detector.reset()
    }
}

/// Whether a key press is the "c" of ⌘C.
public enum CopyKey {
    public static let ansiCKeyCode = 8

    /// On a layout whose letters aren't Latin (Russian, ...) the key's
    /// character isn't "c", so the physical C key counts there; on a Latin
    /// layout the character decides, which keeps Dvorak right.
    public static func matches(characters: String, keyCode: Int) -> Bool {
        guard !characters.isEmpty else { return false }
        if characters.lowercased() == "c" { return true }
        return !characters.allSatisfy(\.isASCII) && keyCode == ansiCKeyCode
    }
}
