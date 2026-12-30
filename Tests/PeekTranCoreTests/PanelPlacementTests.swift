import Foundation
import Testing
@testable import PeekTranCore

@Suite("PanelPlacement")
struct PanelPlacementTests {
    let size = CGSize(width: 560, height: 400)
    let screenA = CGRect(x: 0, y: 0, width: 1440, height: 875)
    // A second display to the right and higher up, different resolution.
    let screenB = CGRect(x: 1440, y: 200, width: 2560, height: 1400)

    @Test("round-trips on the same screen")
    func roundTrip() {
        let frame = CGRect(x: 300, y: 250, width: size.width, height: size.height)
        let placement = PanelPlacement(frame: frame, in: screenA)
        let origin = placement.origin(for: size, in: screenA)
        #expect(abs(origin.x - 300) < 0.001)
        #expect(abs(origin.y - 250) < 0.001)
    }

    @Test("maps to the corresponding place on another screen")
    func otherScreen() {
        // Flush top-left of A → flush top-left of B.
        let frame = CGRect(x: 0, y: screenA.maxY - size.height, width: size.width, height: size.height)
        let origin = PanelPlacement(frame: frame, in: screenA).origin(for: size, in: screenB)
        #expect(origin.x == screenB.minX)
        #expect(origin.y == screenB.maxY - size.height)
        // Centre maps to centre.
        let centre = PanelPlacement(horizontal: 0.5, vertical: 0.5).origin(for: size, in: screenB)
        #expect(abs(centre.x + size.width / 2 - screenB.midX) < 0.001)
        #expect(abs(centre.y + size.height / 2 - screenB.midY) < 0.001)
    }

    @Test("a position off the old screen is clamped on screen")
    func clampsOffScreen() {
        let frame = CGRect(x: 5000, y: -900, width: size.width, height: size.height)
        let p = PanelPlacement(frame: frame, in: screenA)
        #expect(p.horizontal == 1 && p.vertical == 1)
        let origin = p.origin(for: size, in: screenA)
        #expect(screenA.contains(CGRect(origin: origin, size: size)))
    }

    @Test("stays on screen after a smaller resolution")
    func smallerScreen() {
        let small = CGRect(x: 0, y: 0, width: 800, height: 600)
        let origin = PanelPlacement(horizontal: 1, vertical: 1).origin(for: size, in: small)
        #expect(small.contains(CGRect(origin: origin, size: size)))
    }

    @Test("a panel bigger than the screen is pinned top-left")
    func tooBig() {
        let tiny = CGRect(x: 10, y: 20, width: 300, height: 200)
        let origin = PanelPlacement(horizontal: 0.7, vertical: 0.3).origin(for: size, in: tiny)
        #expect(origin.x == 10)
        #expect(origin.y == tiny.maxY - size.height)
    }

    @Test("garbage values are sanitized")
    func sanitized() {
        let p = PanelPlacement(horizontal: .nan, vertical: -4)
        #expect(p.horizontal == 0.5 && p.vertical == 0)
    }

    @Test("store: nothing before a drag, survives a new store instance, clear resets")
    func store() throws {
        let suite = "org.hdcola.peektran.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(PanelPlacementStore(defaults: defaults).load() == nil)
        let saved = PanelPlacement(horizontal: 0.25, vertical: 0.75)
        PanelPlacementStore(defaults: defaults).save(saved)
        #expect(PanelPlacementStore(defaults: defaults).load() == saved)
        PanelPlacementStore(defaults: defaults).clear()
        #expect(PanelPlacementStore(defaults: defaults).load() == nil)
    }

    @Test("store: unreadable data is treated as never dragged")
    func corrupt() throws {
        let suite = "org.hdcola.peektran.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("nope".utf8), forKey: PanelPlacementStore.key)
        #expect(PanelPlacementStore(defaults: defaults).load() == nil)
    }
}
