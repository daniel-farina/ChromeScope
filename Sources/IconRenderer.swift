import AppKit

enum Palette {
    /// Profile colours are often saturated; the UI uses calmer versions of them.
    static func muted(_ argb: UInt32, dark: Bool = false) -> NSColor {
        let r = CGFloat((argb >> 16) & 0xFF) / 255, g = CGFloat((argb >> 8) & 0xFF) / 255, b = CGFloat(argb & 0xFF) / 255
        let c = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        let s2 = min(s, 0.55) * 0.8
        let v2 = dark ? min(max(v, 0.62), 0.82) : min(max(v, 0.42), 0.72)
        return NSColor(hue: h, saturation: s2, brightness: v2, alpha: 1)
    }

    static let fallback: [UInt32] = [0xFF6F8FAF, 0xFF8FA98B, 0xFFC49A7C, 0xFFA48DB5]
}

/// The status item icon: a small cascade of window outlines whose title bars use muted versions of the
/// user's Chrome profile colours. Drawn with a drawing handler so it stays sharp at any scale and adapts
/// to a light or dark menu bar.
enum IconRenderer {
    static func make(colors: [UInt32], colour: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { rect in
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            draw(in: rect, colors: colors, colour: colour, dark: dark)
            return true
        }
        img.isTemplate = !colour
        img.accessibilityDescription = "Chrome windows"
        return img
    }

    static func draw(in rect: NSRect, colors: [UInt32], colour: Bool, dark: Bool) {
        let accents = (colors.isEmpty ? Palette.fallback : colors) + Palette.fallback
        let w: CGFloat = 12, h: CGFloat = 9, bar: CGFloat = 3
        let origins = [CGPoint(x: 1.5, y: 8.5), CGPoint(x: 4, y: 5), CGPoint(x: 6.5, y: 1.5)]
        let fill = dark ? NSColor(white: 0.24, alpha: 1) : NSColor(white: 0.98, alpha: 1)
        let line = dark ? NSColor(white: 1, alpha: 0.55) : NSColor(white: 0, alpha: 0.5)
        for (i, o) in origins.enumerated() {
            let r = NSRect(x: o.x, y: o.y, width: w, height: h)
            let path = NSBezierPath(roundedRect: r, xRadius: 2.2, yRadius: 2.2)
            if colour {
                fill.setFill(); path.fill()
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                Palette.muted(accents[i], dark: dark).setFill()
                NSRect(x: r.minX, y: r.maxY - bar, width: w, height: bar).fill()
                NSGraphicsContext.restoreGraphicsState()
                line.setStroke()
            } else {
                // template: knock out what lies behind, then draw outline and title bar in black
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current?.compositingOperation = .clear
                path.fill()
                NSGraphicsContext.restoreGraphicsState()
                NSColor.black.setFill()
                NSGraphicsContext.saveGraphicsState()
                path.addClip()
                NSRect(x: r.minX, y: r.maxY - bar, width: w, height: bar).fill()
                NSGraphicsContext.restoreGraphicsState()
                NSColor.black.setStroke()
            }
            path.lineWidth = colour ? 0.9 : 1.1
            path.stroke()
        }
    }
}
