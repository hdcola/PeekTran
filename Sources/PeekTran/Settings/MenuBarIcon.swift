import AppKit

/// The menu bar icon: a "peek" mark — screenshot-viewfinder corner brackets
/// around an eye — drawn as a single-colour template image, so macOS tints it
/// for light/dark menu bars, wallpapers and the pressed state. It is
/// deliberately not an SF Symbol: the old `character.bubble` was a speech
/// bubble with an "A" that looked like the system input-source icon.
enum MenuBarIcon {
    static let size = NSSize(width: 18, height: 18)

    static let image: NSImage = {
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.set()

            // Viewfinder corners.
            let corners = NSBezierPath()
            let inset: CGFloat = 1.5, arm: CGFloat = 4.5
            let lo = inset, hi = 18 - inset
            for (x, y, dx, dy) in [(lo, lo, 1.0, 1.0), (hi, lo, -1.0, 1.0),
                                   (lo, hi, 1.0, -1.0), (hi, hi, -1.0, -1.0)] {
                corners.move(to: NSPoint(x: x + dx * arm, y: y))
                corners.line(to: NSPoint(x: x, y: y))
                corners.line(to: NSPoint(x: x, y: y + dy * arm))
            }
            corners.lineWidth = 1.6
            corners.lineCapStyle = .round
            corners.lineJoinStyle = .round
            corners.stroke()

            // Eye: almond outline plus pupil.
            let eye = NSBezierPath()
            eye.move(to: NSPoint(x: 4.8, y: 9))
            eye.curve(to: NSPoint(x: 13.2, y: 9),
                      controlPoint1: NSPoint(x: 7, y: 12.4), controlPoint2: NSPoint(x: 11, y: 12.4))
            eye.curve(to: NSPoint(x: 4.8, y: 9),
                      controlPoint1: NSPoint(x: 11, y: 5.6), controlPoint2: NSPoint(x: 7, y: 5.6))
            eye.close()
            eye.lineWidth = 1.3
            eye.lineJoinStyle = .round
            eye.stroke()
            NSBezierPath(ovalIn: NSRect(x: 7.4, y: 7.4, width: 3.2, height: 3.2)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
