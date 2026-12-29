import Foundation

/// Decides whether the translation panel should dismiss itself when it stops
/// being the key window ("click back into another app hides it").
///
/// It must not do so while the panel is still settling in (a non-activating
/// panel in an accessory app can lose key status right after it is shown), nor
/// while the user still needs to read something in it — a permission hint, an
/// error, or a recognition in progress — or the message would flash and
/// vanish before anyone saw it.
public struct PanelFocusPolicy: Equatable, Sendable {
    /// Ignore focus loss this soon after the panel was shown.
    public static let settleInterval: TimeInterval = 0.6

    public var shownAt: Date
    public var hasBeenKey: Bool
    public var isKey: Bool
    /// A notice the user has to read is up (permission, failure, recognizing).
    public var hasPendingNotice: Bool
    /// The translation failed or is still running.
    public var isBusyOrFailed: Bool

    public init(shownAt: Date, hasBeenKey: Bool, isKey: Bool, hasPendingNotice: Bool, isBusyOrFailed: Bool) {
        self.shownAt = shownAt
        self.hasBeenKey = hasBeenKey
        self.isKey = isKey
        self.hasPendingNotice = hasPendingNotice
        self.isBusyOrFailed = isBusyOrFailed
    }

    public func shouldHide(now: Date = Date()) -> Bool {
        if isKey { return false }
        if now.timeIntervalSince(shownAt) < Self.settleInterval { return false }
        if hasPendingNotice || isBusyOrFailed { return false }
        // Only a panel that really had focus can "lose" it.
        return hasBeenKey
    }
}
