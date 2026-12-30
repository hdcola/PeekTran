import CoreGraphics
import Foundation

/// Where the user left the translation panel, as a position *relative to the
/// screen it was on* (0...1 of the room the panel has to move in), so it can be
/// put back at the corresponding place on any screen — another display, or the
/// same one after a resolution change — and never ends up off screen.
public struct PanelPlacement: Equatable, Codable, Sendable {
    /// 0 = flush with the left edge of the visible area, 1 = flush right.
    public var horizontal: Double
    /// 0 = flush with the top of the visible area, 1 = flush bottom.
    public var vertical: Double

    public init(horizontal: Double, vertical: Double) {
        self.horizontal = Self.clamp(horizontal)
        self.vertical = Self.clamp(vertical)
    }

    /// Captures a panel `frame` (AppKit coordinates, y up) sitting on a screen
    /// whose usable area is `visible`.
    public init(frame: CGRect, in visible: CGRect) {
        let roomX = visible.width - frame.width
        let roomY = visible.height - frame.height
        self.init(
            horizontal: roomX > 0 ? (frame.minX - visible.minX) / roomX : 0.5,
            vertical: roomY > 0 ? (visible.maxY - frame.maxY) / roomY : 0.5
        )
    }

    /// The panel origin (AppKit coordinates) for a panel of `size` on `visible`.
    /// A panel larger than the screen is pinned to its top-left corner.
    public func origin(for size: CGSize, in visible: CGRect) -> CGPoint {
        let roomX = max(visible.width - size.width, 0)
        let roomY = max(visible.height - size.height, 0)
        return CGPoint(
            x: visible.minX + horizontal * roomX,
            y: visible.maxY - size.height - vertical * roomY
        )
    }

    private static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0.5
    }
}

/// Persists the panel position in UserDefaults (`org.hdcola.peektran.panelPlacement`).
public struct PanelPlacementStore {
    public static let key = "org.hdcola.peektran.panelPlacement"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// `nil` when the user never dragged the panel (or the value is unreadable).
    public func load() -> PanelPlacement? {
        guard let data = defaults.data(forKey: Self.key) else { return nil }
        return try? JSONDecoder().decode(PanelPlacement.self, from: data)
    }

    public func save(_ placement: PanelPlacement) {
        if let data = try? JSONEncoder().encode(placement) {
            defaults.set(data, forKey: Self.key)
        }
    }

    public func clear() {
        defaults.removeObject(forKey: Self.key)
    }
}
