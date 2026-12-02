import AppKit

enum TabStyle: String { case list, gallery }

private let mutedRed = NSColor(srgbRed: 0.72, green: 0.36, blue: 0.33, alpha: 1)
private let amber = NSColor(srgbRed: 0.80, green: 0.62, blue: 0.36, alpha: 1)

private func siteColor(_ s: String, dark: Bool) -> NSColor {
    var h: UInt32 = 5381
    for u in s.unicodeScalars { h = h &* 33 &+ u.value }
    return NSColor(hue: CGFloat(h % 360) / 360, saturation: 0.30, brightness: dark ? 0.62 : 0.58, alpha: 1)
}

// MARK: - Tab list / gallery (one custom-drawn view: only visible rows are drawn, no per-row views)

final class TabListView: NSView {
    enum Item { case header(String, Int, String?), tab(TabEntry) }

    var style = TabStyle.list { didSet { relayout() } }
    private(set) var groups: [TabLogic.TabGroup] = []
    private(set) var flat: [TabEntry] = []
    private var headerTitles: [(String, Int, String?)] = []
    var selection = Set<String>() { didSet { needsDisplay = true } }
    var focus = 0 { didSet { if focus != oldValue { needsDisplay = true } } }
    private var hover = -1
    private var hoverClose = false
    private(set) var layoutInfo = TabListLayout(headerFrames: [], tabFrames: [], contentHeight: 0)
    var onJump: ((TabEntry) -> Void)?
    var onClose: (([TabEntry]) -> Void)?
    var onSelectionChange: (() -> Void)?
    private var lastWidth: CGFloat = 0
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    func setData(_ g: [TabLogic.TabGroup]) {
        let keepKey = flat.indices.contains(focus) ? flat[focus].tab.key : nil
        groups = g
        flat = g.flatMap(\.entries)
        headerTitles = g.map { grp in
            let m = TabLogic.windowMemory(grp.entries.map(\.tab))
            return (grp.title, grp.entries.count, TabLogic.memoryLabel(m))
        }
        if let k = keepKey, let i = flat.firstIndex(where: { $0.tab.key == k }) { focus = i } else { focus = min(focus, max(0, flat.count - 1)) }
        selection = selection.filter { k in flat.contains { $0.tab.key == k } }
        relayout()
    }

    func relayout() {
        let w = superview?.bounds.width ?? bounds.width
        let counts = groups.map { $0.entries.count }
        layoutInfo = style == .list
            ? TabListMath.list(counts: counts, width: w, rowHeight: 42, headerHeight: 30, gap: 3, inset: 22)
            : TabListMath.gallery(counts: counts, width: w, minCell: 250, cellHeight: 104, headerHeight: 30, gap: 12, inset: 22)
        lastWidth = w
        let h = max(layoutInfo.contentHeight, superview?.bounds.height ?? 0)
        if frame.size.width != w || frame.size.height != h { setFrameSize(NSSize(width: w, height: h)) }
        needsDisplay = true
    }
    override func layout() { super.layout(); if (superview?.bounds.width ?? 0) != lastWidth { relayout() } }

    // MARK: keyboard helpers (called by the panel)

    func move(_ d: GridMath.Direction) {
        guard !flat.isEmpty else { return }
        if style == .list {
            switch d { case .up, .left: focus = max(0, focus - 1); case .down, .right: focus = min(flat.count - 1, focus + 1) }
        } else {
            focus = GridMath.move(from: focus, d, frames: layoutInfo.tabFrames)
        }
        scrollToVisible(layoutInfo.tabFrames[focus].insetBy(dx: 0, dy: -40))
    }
    var focused: TabEntry? { flat.indices.contains(focus) ? flat[focus] : nil }
    func toggleFocus() { if let f = focused, f.tab.note == nil { toggle(f.tab.key) } }
    func selectAll() { selection = Set(flat.filter { $0.tab.note == nil }.map(\.tab.key)); onSelectionChange?() }
    func clearSelection() { selection = []; onSelectionChange?() }
    var selectedEntries: [TabEntry] { flat.filter { selection.contains($0.tab.key) } }
    private func toggle(_ k: String) { if selection.contains(k) { selection.remove(k) } else { selection.insert(k) }; onSelectionChange?() }

    // MARK: mouse

    private func index(at p: NSPoint) -> Int? { layoutInfo.tabFrames.firstIndex { $0.contains(p) } }
    private func closeRect(_ r: CGRect) -> NSRect { style == .list ? NSRect(x: r.maxX - 36, y: r.midY - 12, width: 26, height: 24) : NSRect(x: r.maxX - 32, y: r.minY + 6, width: 26, height: 24) }
    private func checkRect(_ r: CGRect) -> NSRect { style == .list ? NSRect(x: r.minX + 10, y: r.midY - 9, width: 18, height: 18) : NSRect(x: r.minX + 8, y: r.minY + 8, width: 18, height: 18) }

    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let i = index(at: p) ?? -1
        let c = i >= 0 && closeRect(layoutInfo.tabFrames[i]).contains(p)
        if i != hover || c != hoverClose { hover = i; hoverClose = c; if i >= 0 { focus = i }; needsDisplay = true }
    }
    override func mouseExited(with e: NSEvent) { hover = -1; needsDisplay = true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let i = index(at: p) else { return }
        let r = layoutInfo.tabFrames[i], entry = flat[i]
        focus = i
        if entry.tab.note != nil { onJump?(entry) }
        else if closeRect(r).contains(p) { onClose?([entry]) }
        else if checkRect(r).contains(p) || e.modifierFlags.contains(.command) { toggle(entry.tab.key) }
        else { onJump?(entry) }
    }

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        for (gi, hf) in layoutInfo.headerFrames.enumerated() where hf.intersects(dirty) && headerTitles.indices.contains(gi) {
            let (t, n, mem) = headerTitles[gi]
            var s = "\(n) tab\(n == 1 ? "" : "s")"
            if let mem { s += " · \(mem)" }
            (t as NSString).draw(at: NSPoint(x: hf.minX + 2, y: hf.minY + 6), withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor])
            let w = (t as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold)]).width
            (s as NSString).draw(at: NSPoint(x: hf.minX + 10 + w, y: hf.minY + 8), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor])
        }
        for (i, r) in layoutInfo.tabFrames.enumerated() where r.intersects(dirty) && flat.indices.contains(i) {
            drawTab(flat[i], r, i, dark)
        }
    }

    private func drawNote(_ e: TabEntry, _ r: CGRect, _ i: Int) {
        let amber = NSColor(srgbRed: 0.80, green: 0.62, blue: 0.36, alpha: 1)
        let bg = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
        NSColor.labelColor.withAlphaComponent(i == focus ? 0.10 : 0.04).setFill(); bg.fill()
        amber.withAlphaComponent(0.55).setStroke(); bg.lineWidth = 1; bg.stroke()
        let b = NSRect(x: r.minX + 14, y: style == .list ? r.midY - 14 : r.minY + 10, width: 28, height: 28)
        amber.withAlphaComponent(0.25).setFill(); NSBezierPath(roundedRect: b, xRadius: 8, yRadius: 8).fill()
        drawCentered("!", in: b, font: .systemFont(ofSize: 14, weight: .bold), color: amber)
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        let tx = b.maxX + 12
        (e.tab.title as NSString).draw(in: NSRect(x: tx, y: r.minY + (style == .list ? 5 : 12), width: r.width - tx + r.minX - 14, height: 17),
                                       withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
        ((e.tab.note ?? "") as NSString).draw(with: NSRect(x: tx, y: r.minY + (style == .list ? 23 : 30), width: r.width - tx + r.minX - 14, height: style == .list ? 16 : 60),
                                           options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                           attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: amber, .paragraphStyle: para])
    }

    private func drawTab(_ e: TabEntry, _ r: CGRect, _ i: Int, _ dark: Bool) {
        if e.tab.note != nil { drawNote(e, r, i); return }
        let t = e.tab
        let focused = i == focus, selected = selection.contains(t.key)
        let bg = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
        NSColor.labelColor.withAlphaComponent(selected ? 0.16 : (focused ? 0.11 : 0.05)).setFill(); bg.fill()
        if focused { NSColor.labelColor.withAlphaComponent(0.4).setStroke(); bg.lineWidth = 1.5; bg.stroke() }
        // checkbox
        let cb = checkRect(r)
        NSColor.labelColor.withAlphaComponent(selected ? 0.8 : 0.28).setStroke()
        let cp = NSBezierPath(ovalIn: cb.insetBy(dx: 1, dy: 1)); cp.lineWidth = 1.2
        if selected { NSColor.labelColor.withAlphaComponent(0.8).setFill(); cp.fill() } else { cp.stroke() }
        if selected, let g = tintedSymbol("checkmark", size: 9, color: dark ? .black : .white) {
            g.draw(in: NSRect(x: cb.midX - g.size.width / 2, y: cb.midY - g.size.height / 2, width: g.size.width, height: g.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let key = t.host ?? e.profileName
        let letter = String((t.title.trimmingCharacters(in: .whitespaces).first ?? "?")).uppercased()
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        let hovered = hover == i
        let closeR = closeRect(r)
        let mem = t.memoryMB.map { TabLogic.formatMB($0) } ?? t.heapMB.map { "JS heap " + TabLogic.formatMB($0) }
        let sub: String = {
            var parts: [String] = []
            if let h = t.host { parts.append(h) } else { parts.append(e.profileName) }
            if t.active { parts.append("active") }
            return parts.joined(separator: " · ")
        }()
        if style == .list {
            let b = NSRect(x: cb.maxX + 10, y: r.midY - 14, width: 28, height: 28)
            siteColor(key, dark: dark).setFill(); NSBezierPath(roundedRect: b, xRadius: 8, yRadius: 8).fill()
            drawCentered(letter, in: b, font: .systemFont(ofSize: 13, weight: .semibold), color: .white.withAlphaComponent(0.95))
            var right = r.maxX - (hovered ? 44 : 14)
            if let mem {
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium), .foregroundColor: t.memoryHigh ? amber : NSColor.secondaryLabelColor]
                let sz = (mem as NSString).size(withAttributes: a)
                (mem as NSString).draw(at: NSPoint(x: right - sz.width, y: r.midY - sz.height / 2), withAttributes: a)
                right -= sz.width + 14
            }
            right = drawMarkers(t, rightEdge: right, midY: r.midY)
            let tx = b.maxX + 12
            (t.title as NSString).draw(in: NSRect(x: tx, y: r.minY + 5, width: max(40, right - tx), height: 17), withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
            (sub as NSString).draw(in: NSRect(x: tx, y: r.minY + 23, width: max(40, right - tx), height: 15), withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para])
        } else {
            let b = NSRect(x: cb.maxX + 8, y: r.minY + 6, width: 24, height: 24)
            siteColor(key, dark: dark).setFill(); NSBezierPath(roundedRect: b, xRadius: 7, yRadius: 7).fill()
            drawCentered(letter, in: b, font: .systemFont(ofSize: 12, weight: .semibold), color: .white.withAlphaComponent(0.95))
            let tx = r.minX + 12
            (t.title as NSString).draw(with: NSRect(x: tx, y: r.minY + 38, width: r.width - 24, height: 34), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                       attributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .medium), .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
            (sub as NSString).draw(in: NSRect(x: tx, y: r.maxY - 22, width: r.width - 100, height: 15), withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para])
            if let mem {
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium), .foregroundColor: t.memoryHigh ? amber : NSColor.secondaryLabelColor]
                let sz = (mem as NSString).size(withAttributes: a)
                (mem as NSString).draw(at: NSPoint(x: r.maxX - 12 - sz.width, y: r.maxY - 22), withAttributes: a)
            }
            _ = drawMarkers(t, rightEdge: r.maxX - (hovered ? 44 : 14), midY: r.minY + 18)
        }
        if hovered {
            let c = hoverClose ? mutedRed : NSColor.labelColor.withAlphaComponent(0.15)
            c.setFill(); NSBezierPath(roundedRect: closeR, xRadius: 7, yRadius: 7).fill()
            if let g = tintedSymbol("xmark", size: 10, color: hoverClose ? .white : .secondaryLabelColor) {
                g.draw(in: NSRect(x: closeR.midX - g.size.width / 2, y: closeR.midY - g.size.height / 2, width: g.size.width, height: g.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
    }

    private func drawCentered(_ s: String, in r: NSRect, font: NSFont, color: NSColor) {
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let sz = (s as NSString).size(withAttributes: a)
        (s as NSString).draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2), withAttributes: a)
    }

    /// Small state glyphs right to left. Returns the new right edge.
    private func drawMarkers(_ t: TabInfo, rightEdge: CGFloat, midY: CGFloat) -> CGFloat {
        var x = rightEdge
        for (on, name) in [(t.pinned, "pin.fill"), (t.muted, "speaker.slash.fill"), (t.audible, "speaker.wave.2.fill")] where on {
            if let g = tintedSymbol(name, size: 10, color: .secondaryLabelColor) {
                x -= g.size.width
                g.draw(in: NSRect(x: x, y: midY - g.size.height / 2, width: g.size.width, height: g.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                x -= 8
            }
        }
        return x
    }
}

// MARK: - Processes

final class ProcListView: NSView {
    private enum Item { case header(String, Int, Double), row(ProcRow) }
    var available = true { didSet { needsDisplay = true } }
    var info = ""                       // identification status line
    var infoStale = false
    var profileColors: [String: UInt32] = [:]
    var onJump: ((ProcRow) -> Void)?
    var onCloseTab: ((ProcRow) -> Void)?
    private(set) var groups: [ProcGrouping.Group] = []
    private var allRows: [ProcRow] = []
    private var items: [(Item, CGRect)] = []
    private var hover = -1
    private var hoverClose = false
    private static let rowH: CGFloat = 52, headH: CGFloat = 32, top: CGFloat = 156
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    func setData(rows: [ProcRow], groups g: [ProcGrouping.Group]) {
        allRows = rows; groups = g
        relayout()
    }

    func relayout() {
        let w = superview?.bounds.width ?? bounds.width
        var y = Self.top
        items = []
        for g in groups {
            if groups.count > 1 || g.title != "All processes" {
                items.append((.header(g.title, g.rows.count, g.totalMB), CGRect(x: 22, y: y, width: w - 44, height: Self.headH))); y += Self.headH + 2
            }
            for r in g.rows { items.append((.row(r), CGRect(x: 22, y: y, width: w - 44, height: Self.rowH - 4))); y += Self.rowH }
            y += 10
        }
        let h = max(y + 20, superview?.bounds.height ?? 0)
        if frame.size.width != w || frame.size.height != h { setFrameSize(NSSize(width: w, height: h)) }
        needsDisplay = true
    }
    override func layout() { super.layout(); relayout() }

    private func row(at p: NSPoint) -> (Int, ProcRow)? {
        for (i, it) in items.enumerated() { if case .row(let r) = it.0, it.1.contains(p) { return (i, r) } }
        return nil
    }
    private func closeRect(_ r: CGRect) -> NSRect { NSRect(x: r.maxX - 120, y: r.midY - 12, width: 26, height: 24) }

    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let h = row(at: p)
        let c = h.map { $0.1.isTab && closeRect(items[$0.0].1).contains(p) } ?? false
        if (h?.0 ?? -1) != hover || c != hoverClose { hover = h?.0 ?? -1; hoverClose = c; needsDisplay = true }
    }
    override func mouseExited(with e: NSEvent) { hover = -1; needsDisplay = true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let (i, r) = row(at: p) else { return }
        if r.isTab && closeRect(items[i].1).contains(p) { onCloseTab?(r) }
        else if r.identity?.windowID != nil { onJump?(r) }
    }

    private func chipColor(_ c: Confidence, dark: Bool) -> NSColor {
        switch c {
        case .matched: return NSColor(srgbRed: 0.42, green: 0.64, blue: 0.50, alpha: 1)
        case .probable: return NSColor(srgbRed: 0.45, green: 0.58, blue: 0.75, alpha: 1)
        case .ambiguous: return NSColor(srgbRed: 0.80, green: 0.62, blue: 0.36, alpha: 1)
        case .unknown: return NSColor.secondaryLabelColor
        }
    }

    private func pill(_ text: String, at x: CGFloat, y: CGFloat, color: NSColor, font: NSFont = .systemFont(ofSize: 10.5, weight: .semibold), fill: Bool = true) -> CGFloat {
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fill ? color : color]
        let sz = (text as NSString).size(withAttributes: a)
        let r = NSRect(x: x, y: y, width: sz.width + 14, height: 18)
        color.withAlphaComponent(0.16).setFill(); NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9).fill()
        (text as NSString).draw(at: NSPoint(x: r.minX + 7, y: r.midY - sz.height / 2), withAttributes: a)
        return r.maxX
    }

    override func draw(_ dirty: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let w = bounds.width, inset: CGFloat = 22
        let procs = allRows.map(\.proc)
        guard available, !procs.isEmpty else {
            ("Process memory is not available." as NSString).draw(at: NSPoint(x: inset, y: 40), withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.labelColor])
            ("macOS did not return memory for any Chrome process." as NSString).draw(at: NSPoint(x: inset, y: 66), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor])
            return
        }
        let totals = ProcessClassifier.totals(procs)
        ("Chrome memory " as NSString).draw(at: NSPoint(x: inset, y: 14), withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.labelColor])
        let tw = ("Chrome memory " as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold)]).width
        (TabLogic.formatMB(totals.total) as NSString).draw(at: NSPoint(x: inset + tw, y: 14), withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor])
        let barR = NSRect(x: inset, y: 44, width: w - 2 * inset, height: 12)
        NSColor.labelColor.withAlphaComponent(0.06).setFill(); NSBezierPath(roundedRect: barR, xRadius: 6, yRadius: 6).fill()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: barR, xRadius: 6, yRadius: 6).addClip()
        var x = barR.minX
        var legend: [(String, NSColor, Double)] = []
        for (i, (name, mb)) in totals.byBucket.enumerated() {
            let c = NSColor(hue: CGFloat(i) * 0.17 + 0.55, saturation: 0.28, brightness: dark ? 0.62 : 0.6, alpha: 1)
            let seg = barR.width * CGFloat(mb / max(totals.total, 1))
            c.setFill(); NSRect(x: x, y: barR.minY, width: seg, height: barR.height).fill()
            x += seg
            legend.append((name, c, mb))
        }
        NSGraphicsContext.restoreGraphicsState()
        var lx = inset
        for (name, c, mb) in legend {
            c.setFill(); NSBezierPath(ovalIn: NSRect(x: lx, y: 66, width: 9, height: 9)).fill()
            let s = "\(name) \(TabLogic.formatMB(mb))"
            (s as NSString).draw(at: NSPoint(x: lx + 14, y: 63), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor])
            lx += 14 + (s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width + 18
        }
        let ident = allRows.filter { $0.identity != nil && $0.confidence != .unknown }.count
        let unknown = allRows.filter { $0.confidence == .unknown }.count
        let status = "\(ident) of \(allRows.count) processes identified" + (unknown > 0 ? ", \(unknown) unknown" : "") + (info.isEmpty ? "" : "  ·  " + info)
        (status as NSString).draw(in: NSRect(x: inset, y: 88, width: w - 2 * inset, height: 16),
                                  withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: infoStale ? NSColor(srgbRed: 0.80, green: 0.62, blue: 0.36, alpha: 1) : NSColor.secondaryLabelColor])
        let note = "Chrome does not say which tab a renderer process serves. “Identify processes” reads Chrome's own Task Manager once (it opens for a moment) and matches its rows; probable matches come from comparing memory with Chrome's per-tab figures. Nothing is ever guessed silently, and processes are never killed."
        (note as NSString).draw(with: NSRect(x: inset, y: 108, width: w - 2 * inset, height: 36), options: [.usesLineFragmentOrigin],
                                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor])
        let maxMB = procs.map(\.footprintMB).max() ?? 1
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        for (i, it) in items.enumerated() where it.1.intersects(dirty) {
            let r = it.1
            switch it.0 {
            case .header(let t, let n, let mb):
                (t as NSString).draw(at: NSPoint(x: r.minX + 2, y: r.minY + 7), withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor])
                let tw = (t as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold)]).width
                ("\(n) process\(n == 1 ? "" : "es") · \(TabLogic.formatMB(mb))" as NSString).draw(at: NSPoint(x: r.minX + 10 + tw, y: r.minY + 9), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor])
            case .row(let pr):
                let hovered = i == hover
                NSColor.labelColor.withAlphaComponent(hovered ? 0.10 : 0.045).setFill(); NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
                let kind = pr.typeLabel
                let kc: NSColor = pr.isTab ? NSColor(srgbRed: 0.45, green: 0.58, blue: 0.75, alpha: 1) : NSColor.secondaryLabelColor
                var x = pill(kind, at: r.minX + 12, y: r.minY + 8, color: kc)
                x += 8
                let nameFont = NSFont.systemFont(ofSize: 13, weight: .medium)
                let nameMax = max(80, r.maxX - 300 - x)
                (pr.name as NSString).draw(in: NSRect(x: x, y: r.minY + 8, width: nameMax, height: 17), withAttributes: [.font: nameFont, .foregroundColor: pr.confidence == .unknown ? NSColor.secondaryLabelColor : NSColor.labelColor, .paragraphStyle: para])
                var cx = x + min(nameMax, (pr.name as NSString).size(withAttributes: [.font: nameFont]).width) + 8
                if let p = pr.profile {
                    let col = (profileColors[p].map { Palette.muted($0, dark: dark) }) ?? NSColor.secondaryLabelColor
                    cx = pill(p, at: cx, y: r.minY + 8, color: col)
                }
                // second line: where it lives, or why it is unknown; pid on hover
                var second = pr.detail
                if hovered { second += (second.isEmpty ? "" : "  ·  ") + "pid \(pr.proc.pid)" }
                (second as NSString).draw(in: NSRect(x: r.minX + 12, y: r.minY + 28, width: r.width - 330, height: 15),
                                          withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para])
                // right side: confidence badge, bar, memory
                let m = TabLogic.formatMB(pr.proc.footprintMB)
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium), .foregroundColor: NSColor.labelColor]
                let msz = (m as NSString).size(withAttributes: a)
                (m as NSString).draw(at: NSPoint(x: r.maxX - 14 - msz.width, y: r.minY + 8), withAttributes: a)
                let bw = 120 * CGFloat(pr.proc.footprintMB / maxMB)
                NSColor.labelColor.withAlphaComponent(0.16).setFill()
                NSBezierPath(roundedRect: NSRect(x: r.maxX - 14 - max(3, bw), y: r.minY + 32, width: max(3, bw), height: 6), xRadius: 3, yRadius: 3).fill()
                _ = pill(pr.confidence.label, at: r.maxX - 112 - 52, y: r.minY + 8, color: chipColor(pr.confidence, dark: dark), font: .systemFont(ofSize: 10, weight: .medium))
                if hovered && pr.isTab {
                    let c = closeRect(r)
                    (hoverClose ? NSColor(srgbRed: 0.72, green: 0.36, blue: 0.33, alpha: 1) : NSColor.labelColor.withAlphaComponent(0.15)).setFill()
                    NSBezierPath(roundedRect: c, xRadius: 7, yRadius: 7).fill()
                    if let g = tintedSymbol("xmark", size: 10, color: hoverClose ? .white : .secondaryLabelColor) {
                        g.draw(in: NSRect(x: c.midX - g.size.width / 2, y: c.midY - g.size.height / 2, width: g.size.width, height: g.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    }
                }
            }
        }
    }
}

// MARK: - Confirmation sheet and undo toast

final class ConfirmSheetView: NSView {
    private let plan: ConfirmPlan
    private let onConfirm: () -> Void
    private let onCancel: () -> Void
    private var targets: [BlockTarget] = []

    init(plan: ConfirmPlan, onConfirm: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.plan = plan; self.onConfirm = onConfirm; self.onCancel = onCancel
        super.init(frame: .zero)
        wantsLayer = true
        func button(_ title: String, destructive: Bool, _ block: @escaping () -> Void) -> NSButton {
            let b = NSButton(title: title, target: nil, action: nil)
            b.bezelStyle = .rounded; b.controlSize = .large
            if destructive {
                b.bezelColor = mutedRed
                b.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
            }
            let t = BlockTarget(block); targets.append(t); b.target = t; b.action = #selector(BlockTarget.fire)
            b.sizeToFit(); b.frame.size.width = max(b.frame.width + 14, 96)
            return b
        }
        let cancel = button("Cancel", destructive: false) { [weak self] in self?.onCancel() }
        cancel.keyEquivalent = "\r"                      // Return cancels; the destructive button is never the default
        let ok = button(plan.destructive, destructive: true) { [weak self] in self?.onConfirm() }
        addSubview(cancel); addSubview(ok)
        self.cancelButton = cancel; self.okButton = ok
    }
    required init?(coder: NSCoder) { fatalError() }
    private var cancelButton: NSButton!
    private var okButton: NSButton!

    func confirm() { onConfirm() }
    func cancel() { onCancel() }

    private var cardRect: NSRect {
        let w: CGFloat = 460
        let mh = ceil((plan.message as NSString).boundingRect(with: NSSize(width: w - 56, height: 600), options: [.usesLineFragmentOrigin], attributes: [.font: NSFont.systemFont(ofSize: 13)]).height)
        let h = 24 + 26 + 10 + mh + 22 + 40 + 22
        return NSRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    override func mouseDown(with event: NSEvent) { if !cardRect.contains(convert(event.locationInWindow, from: nil)) { onCancel() } }

    override func layout() {
        super.layout()
        let c = cardRect
        okButton.frame.origin = NSPoint(x: c.maxX - 24 - okButton.frame.width, y: c.minY + 22)
        cancelButton.frame.origin = NSPoint(x: okButton.frame.minX - 10 - cancelButton.frame.width, y: c.minY + 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.38).setFill(); bounds.fill()
        let c = cardRect
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor(white: 0.20, alpha: 1) : NSColor(white: 0.97, alpha: 1)).setFill()
        let p = NSBezierPath(roundedRect: c, xRadius: 16, yRadius: 16); p.fill()
        NSColor.labelColor.withAlphaComponent(0.15).setStroke(); p.lineWidth = 1; p.stroke()
        // non-flipped: top is maxY
        (plan.title as NSString).draw(at: NSPoint(x: c.minX + 28, y: c.maxY - 24 - 22), withAttributes: [.font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: NSColor.labelColor])
        let mh = c.height - (24 + 26 + 10 + 22 + 40 + 22)
        (plan.message as NSString).draw(with: NSRect(x: c.minX + 28, y: c.maxY - 24 - 26 - 10 - mh, width: c.width - 56, height: mh), options: [.usesLineFragmentOrigin],
                                        attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor])
        let hint = "Return cancels   ⌘⏎ confirms"
        (hint as NSString).draw(at: NSPoint(x: c.minX + 28, y: c.minY + 32), withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor])
    }
}

final class ToastView: NSView {
    var text = "" { didSet { needsDisplay = true } }
    var onUndo: (() -> Void)?
    private let undoButton = NSButton(title: "Undo", target: nil, action: nil)
    private var target: BlockTarget?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        undoButton.bezelStyle = .rounded; undoButton.controlSize = .small
        let t = BlockTarget { [weak self] in self?.onUndo?() }
        target = t; undoButton.target = t; undoButton.action = #selector(BlockTarget.fire)
        addSubview(undoButton)
    }
    required init?(coder: NSCoder) { fatalError() }

    var idealWidth: CGFloat {
        min(560, (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width + 24 + 80 + 28)
    }
    override func layout() {
        super.layout()
        undoButton.sizeToFit()
        undoButton.frame.origin = NSPoint(x: bounds.width - undoButton.frame.width - 12, y: (bounds.height - undoButton.frame.height) / 2)
    }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor(white: 0.26, alpha: 0.98) : NSColor(white: 0.12, alpha: 0.94)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(in: NSRect(x: 20, y: (bounds.height - 17) / 2, width: max(0, undoButton.frame.minX - 28), height: 17),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white, .paragraphStyle: para])
    }
}

// MARK: - Links (Recently closed, Most visited, History)

enum LinkKind { case closed, visited, history }

final class LinkListView: NSView {
    var kind = LinkKind.history { didSet { needsDisplay = true } }
    var visitedActivity = false
    private(set) var rows: [LinkRow] = []
    var emptyText = ""
    var focus = 0 { didSet { if focus != oldValue { needsDisplay = true } } }
    private var hover = -1
    private var hoverButton = 0           // 1 open, 2 copy
    var onOpen: ((LinkRow) -> Void)?
    var onCopy: ((LinkRow) -> Void)?
    var profileColors: [String: UInt32] = [:]
    private static let rowH: CGFloat = 50
    private static let dateFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MMM d, HH:mm"; return f }()
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    func setRows(_ r: [LinkRow]) { rows = r; focus = min(focus, max(0, r.count - 1)); relayout() }

    func relayout() {
        let w = superview?.bounds.width ?? bounds.width
        let h = max(CGFloat(rows.count) * Self.rowH + 30, superview?.bounds.height ?? 0)
        if frame.size.width != w || frame.size.height != h { setFrameSize(NSSize(width: w, height: h)) }
        needsDisplay = true
    }
    override func layout() { super.layout(); relayout() }

    private func rect(_ i: Int) -> NSRect { NSRect(x: 22, y: 14 + CGFloat(i) * Self.rowH, width: bounds.width - 44, height: Self.rowH - 4) }
    private func buttonRects(_ r: NSRect) -> (NSRect, NSRect) { (NSRect(x: r.maxX - 76, y: r.midY - 12, width: 28, height: 24), NSRect(x: r.maxX - 44, y: r.midY - 12, width: 28, height: 24)) }

    func move(_ d: Int) {
        guard !rows.isEmpty else { return }
        focus = min(max(0, focus + d), rows.count - 1)
        scrollToVisible(rect(focus).insetBy(dx: 0, dy: -30))
    }
    var focused: LinkRow? { rows.indices.contains(focus) ? rows[focus] : nil }

    private func index(at p: NSPoint) -> Int? { let i = Int((p.y - 14) / Self.rowH); return rows.indices.contains(i) && rect(i).contains(p) ? i : nil }

    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let i = index(at: p) ?? -1
        var b = 0
        if i >= 0 { let (o, c) = buttonRects(rect(i)); b = o.contains(p) ? 1 : (c.contains(p) ? 2 : 0) }
        if i != hover || b != hoverButton { hover = i; hoverButton = b; if i >= 0 { focus = i }; needsDisplay = true }
    }
    override func mouseExited(with e: NSEvent) { hover = -1; needsDisplay = true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let i = index(at: p) else { return }
        let (o, c) = buttonRects(rect(i))
        if c.contains(p) { onCopy?(rows[i]) } else { _ = o; onOpen?(rows[i]) }
    }

    private func rightText(_ r: LinkRow) -> String {
        switch kind {
        case .closed: return r.date.map { "closed " + RelativeTime.ago($0, now: Date()) } ?? "closed recently"
        case .history: return r.date.map { Self.dateFmt.string(from: $0) } ?? ""
        case .visited:
            let c = r.count ?? 0
            let base = "\(c.formatted()) visit\(c == 1 ? "" : "s")"
            if visitedActivity, let s = r.seconds, s > 0 { return RelativeTime.duration(s) + "  ·  " + base }
            return base
        }
    }

    override func draw(_ dirty: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if rows.isEmpty {
            (emptyText as NSString).draw(with: NSRect(x: 30, y: 50, width: bounds.width - 60, height: 80), options: [.usesLineFragmentOrigin],
                                         attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.secondaryLabelColor])
            return
        }
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        for (i, row) in rows.enumerated() {
            let r = rect(i)
            guard r.intersects(dirty) else { continue }
            let focused = i == focus
            NSColor.labelColor.withAlphaComponent(focused ? 0.11 : 0.045).setFill(); NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10).fill()
            let b = NSRect(x: r.minX + 12, y: r.midY - 15, width: 30, height: 30)
            siteColorFor(row.host, dark: dark).setFill(); NSBezierPath(roundedRect: b, xRadius: 8, yRadius: 8).fill()
            let letter = String((row.host.first(where: { $0.isLetter || $0.isNumber }) ?? "?")).uppercased()
            let la: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.95)]
            let lsz = (letter as NSString).size(withAttributes: la)
            (letter as NSString).draw(at: NSPoint(x: b.midX - lsz.width / 2, y: b.midY - lsz.height / 2), withAttributes: la)
            let tx = b.maxX + 12
            let rt = rightText(row)
            let ra: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor]
            let rw = (rt as NSString).size(withAttributes: ra).width
            let hovered = i == hover
            let rightEdge = r.maxX - 14 - (hovered ? 76 : 0)
            (rt as NSString).draw(at: NSPoint(x: rightEdge - rw, y: r.midY - 8), withAttributes: ra)
            let maxW = max(60, rightEdge - rw - 20 - tx)
            let title = row.title.isEmpty ? row.url : row.title
            (title as NSString).draw(in: NSRect(x: tx, y: r.minY + 7, width: maxW, height: 17), withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
            // second line: host, then the profile chip
            let hostA: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para]
            let hw = min(maxW * 0.6, (row.host as NSString).size(withAttributes: hostA).width)
            (row.host as NSString).draw(in: NSRect(x: tx, y: r.minY + 26, width: hw + 2, height: 15), withAttributes: hostA)
            let pa: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: (profileColors[row.profileName].map { Palette.muted($0, dark: dark) }) ?? NSColor.secondaryLabelColor]
            let pw = (row.profileName as NSString).size(withAttributes: pa).width + 14
            let pr = NSRect(x: tx + hw + 10, y: r.minY + 25, width: pw, height: 17)
            if pr.maxX < rightEdge - rw - 10 {
                ((pa[.foregroundColor] as! NSColor).withAlphaComponent(0.16)).setFill(); NSBezierPath(roundedRect: pr, xRadius: 8.5, yRadius: 8.5).fill()
                (row.profileName as NSString).draw(at: NSPoint(x: pr.minX + 7, y: pr.minY + 1.5), withAttributes: pa)
            }
            if hovered {
                let (o, c) = buttonRects(r)
                for (rect, sym, hot) in [(o, "arrow.up.forward", hoverButton == 1), (c, "doc.on.doc", hoverButton == 2)] {
                    NSColor.labelColor.withAlphaComponent(hot ? 0.22 : 0.10).setFill(); NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
                    if let g = tintedSymbol(sym, size: 11, color: .labelColor) {
                        g.draw(in: NSRect(x: rect.midX - g.size.width / 2, y: rect.midY - g.size.height / 2, width: g.size.width, height: g.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    }
                }
            }
        }
    }

    private func siteColorFor(_ s: String, dark: Bool) -> NSColor {
        var h: UInt32 = 5381
        for u in s.unicodeScalars { h = h &* 33 &+ u.value }
        return NSColor(hue: CGFloat(h % 360) / 360, saturation: 0.30, brightness: dark ? 0.62 : 0.58, alpha: 1)
    }
}
