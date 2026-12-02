// Renders the ChromeScope app icon (1024 master PNG, iconset, SVG logo is hand-written in assets/logo.svg).
// usage: swift scripts/make-icon.swift assets/AppIcon-1024.png [--mark assets/logo-mark.png]
import AppKit

func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}

func draw(size: Int, tile: Bool) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    let s = CGFloat(size) / 1024
    c.scaleBy(x: s, y: s)
    c.setAllowsAntialiasing(true)

    if tile {
        // macOS icon grid: 824 square centred in 1024, soft shadow
        let r = CGRect(x: 100, y: 100, width: 824, height: 824)
        let path = CGPath(roundedRect: r, cornerWidth: 185, cornerHeight: 185, transform: nil)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: rgb(0x000000, 0.28))
        c.addPath(path); c.setFillColor(rgb(0x2F3A4A)); c.fillPath()
        c.restoreGState()
        c.saveGState()
        c.addPath(path); c.clip()
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [rgb(0x46566B), rgb(0x2B3544)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(g, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
        c.restoreGState()
    }

    // three overlapping window cards, muted profile palette
    struct Card { var x, y, w, h: CGFloat; var accent: UInt32; var body: UInt32 }
    let cards = [
        Card(x: 214, y: 470, w: 400, h: 290, accent: 0x8FA9C4, body: 0xE9EDF1),   // back left: slate blue
        Card(x: 410, y: 520, w: 400, h: 290, accent: 0xC4A98F, body: 0xF0ECE6),   // back right: sand
        Card(x: 312, y: 262, w: 420, h: 300, accent: 0x93B5A0, body: 0xF6F8F6),   // front: sage
    ]
    for card in cards {
        let r = CGRect(x: card.x, y: card.y, width: card.w, height: card.h)
        let p = CGPath(roundedRect: r, cornerWidth: 34, cornerHeight: 34, transform: nil)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: rgb(0x000000, 0.30))
        c.addPath(p); c.setFillColor(rgb(card.body)); c.fillPath()
        c.restoreGState()
        c.saveGState()
        c.addPath(p); c.clip()
        // title bar
        c.setFillColor(rgb(card.accent))
        c.fill(CGRect(x: r.minX, y: r.maxY - 70, width: r.width, height: 70))
        // window dots
        for (i, col) in [0xF4F1EC, 0xF4F1EC, 0xF4F1EC].enumerated() {
            c.setFillColor(rgb(UInt32(col), 0.8))
            c.fillEllipse(in: CGRect(x: r.minX + 28 + CGFloat(i) * 32, y: r.maxY - 46, width: 18, height: 18))
        }
        // content lines
        c.setFillColor(rgb(card.accent, 0.45))
        for i in 0..<3 {
            let w = r.width - 60 - CGFloat(i) * 70
            c.addPath(CGPath(roundedRect: CGRect(x: r.minX + 30, y: r.maxY - 125 - CGFloat(i) * 42, width: w, height: 18), cornerWidth: 9, cornerHeight: 9, transform: nil))
            c.fillPath()
        }
        c.restoreGState()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func write(_ rep: NSBitmapImageRep, _ path: String) {
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let args = CommandLine.arguments
write(draw(size: 1024, tile: true), args.count > 1 ? args[1] : "AppIcon-1024.png")
if let i = args.firstIndex(of: "--mark"), i + 1 < args.count { write(draw(size: 512, tile: false), args[i + 1]) }
