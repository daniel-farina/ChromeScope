import AppKit

// MARK: - Helpers

final class BlockTarget: NSObject {
    let block: () -> Void
    init(_ b: @escaping () -> Void) { block = b }
    @objc func fire() { block() }
}

func menuItem(_ title: String, checked: Bool = false, enabled: Bool = true, _ block: @escaping () -> Void) -> NSMenuItem {
    let t = BlockTarget(block)
    let i = NSMenuItem(title: title, action: #selector(BlockTarget.fire), keyEquivalent: "")
    i.target = t
    i.representedObject = t          // NSMenuItem does not retain its target
    i.state = checked ? .on : .off
    i.isEnabled = enabled
    return i
}

func tintedSymbol(_ name: String, size: CGFloat, color: NSColor) -> NSImage? {
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .medium)) else { return nil }
    return NSImage(size: base.size, flipped: false) { r in
        base.draw(in: r); color.set(); r.fill(using: .sourceAtop); return true
    }
}

func appIcon(pid: Int32, bundleID: String? = nil) -> NSImage? {
    if let app = NSRunningApplication(processIdentifier: pid), let url = app.bundleURL {
        return NSWorkspace.shared.icon(forFile: url.path)
    }
    return NSRunningApplication(processIdentifier: pid)?.icon
}

// MARK: - Card

final class CardView: NSView {
    var item: WindowItem
    var index = -1
    var selected = false { didSet { if selected != oldValue { needsDisplay = true } } }
    var preview: NSImage? { didSet { needsDisplay = true } }
    var previewHidden = false { didSet { if previewHidden != oldValue { needsDisplay = true } } }
    var placeholderColor: UInt32?
    var placeholderInitial = "?"
    var iconOverride: NSImage?
    var onClick: (() -> Void)?
    var onHover: (() -> Void)?
    var onEye: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var onTabs: (() -> Void)?
    var onCloseWindow: (() -> Void)?
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var iconCache: NSImage?
    private var icon: NSImage? {
        if let o = iconOverride { return o }
        if iconCache == nil { iconCache = appIcon(pid: item.pid) }
        return iconCache
    }

    init(item: WindowItem) {
        self.item = item
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true; onHover?() }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseMoved(with event: NSEvent) { hovering = true; if !selected { onHover?() } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    private var previewRect: NSRect {
        NSRect(x: CardMetrics.pad, y: CardMetrics.pad, width: bounds.width - 2 * CardMetrics.pad, height: CardMetrics.previewHeight(bounds.width))
    }
    private var eyeRect: NSRect { let p = previewRect; return NSRect(x: p.maxX - 34, y: p.minY + 6, width: 28, height: 24) }
    private var closeRect: NSRect { let e = eyeRect; return NSRect(x: e.minX - 32, y: e.minY, width: 28, height: 24) }
    private var hasTabsPill: Bool { item.kind == .browser && (item.tabCount != nil || item.tabsUnreadable) }
    private var pillText: String { item.tabCount.map { "Tabs (\($0))" } ?? "Tabs ?" }
    private var pillWidth: CGFloat { let k = CardMetrics.scale(bounds.width); return ceil((pillText as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11 * k, weight: .medium)]).width) + 18 }
    private var tabsRect: NSRect {
        let k = CardMetrics.scale(bounds.width), pw = pillWidth
        return NSRect(x: bounds.width - CardMetrics.pad - 3 - pw, y: previewRect.maxY + 8 + 17 * k + 3, width: pw, height: 19 * k)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if (hovering || previewHidden) && eyeRect.contains(pt) { onEye?() }
        else if hovering && closeRect.contains(pt) { onCloseWindow?() }
        else if hasTabsPill && tabsRect.contains(pt) { onTabs?() }
        else { onClick?() }
    }

    var subtitle: String {
        var parts: [String] = []
        if let n = item.tabCount { parts.append(n == 1 ? "1 tab" : "\(n) tabs") }
        if item.minimized { parts.append("minimized") } else if !item.onScreen { parts.append("other Space") }
        if item.profileRemembered { parts.append("profile remembered") }
        else if item.profileFromSession { parts.append(item.profileMatchWeak ? "profile via older session data (weak)" : "profile via session data") }
        if item.tabsUnreadable { parts.append("tabs not readable") }
        else if item.kind == .browser, item.profileDir == nil, item.profileLabel == nil, let n = item.profileNote { parts.append("profile: \(n)") }
        if let mb = item.memoryMB { parts.append((item.memoryComplete ? "" : "≥ ") + TabLogic.formatMB(mb)) }
        return parts.joined(separator: " · ")
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width, k = CardMetrics.scale(w)
        let r = bounds.insetBy(dx: 1, dy: 1)
        let bg = NSBezierPath(roundedRect: r, xRadius: 12 * k, yRadius: 12 * k)
        NSColor.labelColor.withAlphaComponent(selected ? 0.13 : 0.06).setFill()
        bg.fill()
        NSColor.labelColor.withAlphaComponent(selected ? 0.5 : 0.08).setStroke()
        bg.lineWidth = selected ? 2 : 1
        bg.stroke()

        let pr = backingAlignedRect(previewRect, options: .alignAllEdgesNearest)      // whole device pixels: no soft edges
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: pr, xRadius: 7 * k, yRadius: 7 * k).addClip()
        if let img = preview, !previewHidden, img.size.width > 0, img.size.height > 0 {
            // aspect fill, anchored at the top so the tab strip stays visible
            let scale = max(pr.width / img.size.width, pr.height / img.size.height)
            let sw = pr.width / scale, sh = pr.height / scale
            let src = NSRect(x: 0, y: img.size.height - sh, width: sw, height: sh)
            img.draw(in: pr, from: src, operation: .sourceOver, fraction: item.minimized ? 0.6 : 1, respectFlipped: true,
                     hints: [.interpolation: NSImageInterpolation.high.rawValue])
        } else {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            pr.fill()
            let s = min(pr.height * 0.5, 120)
            let c = NSRect(x: pr.midX - s / 2, y: pr.midY - s / 2 - (previewHidden ? 6 : 0), width: s, height: s)
            if item.kind == .app || !previewHidden || placeholderColor == nil {
                icon?.draw(in: c, from: .zero, operation: .sourceOver, fraction: 0.92, respectFlipped: true, hints: nil)
            } else {
                // previewHidden preview of a profile window: the profile's initial instead of any content
                let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                Palette.muted(placeholderColor!, dark: dark).setFill()
                NSBezierPath(ovalIn: c).fill()
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: s * 0.42, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.95)]
                let sz = (placeholderInitial as NSString).size(withAttributes: a)
                (placeholderInitial as NSString).draw(at: NSPoint(x: c.midX - sz.width / 2, y: c.midY - sz.height / 2), withAttributes: a)
            }
            if previewHidden {
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11 * k), .foregroundColor: NSColor.tertiaryLabelColor]
                let t = "preview hidden"
                let sz = (t as NSString).size(withAttributes: a)
                (t as NSString).draw(at: NSPoint(x: pr.midX - sz.width / 2, y: c.maxY + 8), withAttributes: a)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.labelColor.withAlphaComponent(0.1).setStroke()
        let pb = NSBezierPath(roundedRect: pr.insetBy(dx: 0.5, dy: 0.5), xRadius: 7 * k, yRadius: 7 * k); pb.lineWidth = 1; pb.stroke()

        // number badge
        if index >= 0 && index < 9 {
            let s = "\(index + 1)"
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11 * k, weight: .semibold), .foregroundColor: NSColor.white]
            let sz = (s as NSString).size(withAttributes: attrs)
            let br = NSRect(x: pr.minX + 6, y: pr.minY + 6, width: 20 * k, height: 18 * k)
            NSColor.black.withAlphaComponent(0.55).setFill()
            NSBezierPath(roundedRect: br, xRadius: 6, yRadius: 6).fill()
            (s as NSString).draw(at: NSPoint(x: br.midX - sz.width / 2, y: br.midY - sz.height / 2), withAttributes: attrs)
        }
        // eye button: on hover, and always on cards whose preview is previewHidden
        if hovering || previewHidden {
            let e = eyeRect
            NSColor.black.withAlphaComponent(hovering ? 0.55 : 0.35).setFill()
            NSBezierPath(roundedRect: e, xRadius: 7, yRadius: 7).fill()
            if let g = tintedSymbol(previewHidden ? "eye.slash" : "eye", size: 12, color: .white) {
                g.draw(in: NSRect(x: e.midX - g.size.width / 2, y: e.midY - g.size.height / 2, width: g.size.width, height: g.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }

        if hovering {
            let c = closeRect
            NSColor.black.withAlphaComponent(0.55).setFill()
            NSBezierPath(roundedRect: c, xRadius: 7, yRadius: 7).fill()
            if let g = tintedSymbol("xmark", size: 11, color: .white) {
                g.draw(in: NSRect(x: c.midX - g.size.width / 2, y: c.midY - g.size.height / 2, width: g.size.width, height: g.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
        if hasTabsPill {
            let t = tabsRect
            NSColor.labelColor.withAlphaComponent(hovering ? 0.16 : 0.09).setFill()
            NSBezierPath(roundedRect: t, xRadius: t.height / 2, yRadius: t.height / 2).fill()
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11 * k, weight: .medium), .foregroundColor: NSColor.labelColor]
            let sz = (pillText as NSString).size(withAttributes: a)
            (pillText as NSString).draw(at: NSPoint(x: t.midX - sz.width / 2, y: t.midY - sz.height / 2), withAttributes: a)
        }

        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        let tx = CardMetrics.pad + 3, tw = w - 2 * tx
        var y = pr.maxY + 8
        let line1H = 17 * k
        let isApp = item.kind == .app
        let title = item.pageTitle.isEmpty ? (isApp ? item.appName : "Untitled") : item.pageTitle
        if isApp {
            // the app's own name, prominently, with its real icon
            var nx = tx
            if let icon {
                let s = 17 * k
                icon.draw(in: NSRect(x: tx, y: y, width: s, height: s), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                nx += s + 6
            }
            (item.appName as NSString).draw(in: NSRect(x: nx, y: y, width: w - nx - tx, height: line1H),
                withAttributes: [.font: NSFont.systemFont(ofSize: 13 * k, weight: .semibold), .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
            y += line1H + 3
            var second = title == item.appName ? "" : title
            let sub = subtitle
            if !sub.isEmpty { second += (second.isEmpty ? "" : " · ") + sub }
            if !second.isEmpty {
                (second as NSString).draw(in: NSRect(x: tx, y: y, width: tw, height: 15 * k),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 11 * k), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para])
            }
        } else {
            (title as NSString).draw(in: NSRect(x: tx, y: y, width: tw, height: line1H),
                withAttributes: [.font: NSFont.systemFont(ofSize: 12.5 * k, weight: .medium), .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
            let sub = subtitle
            if !sub.isEmpty {
                (sub as NSString).draw(in: NSRect(x: tx, y: y + line1H + 2, width: tw - (hasTabsPill ? pillWidth + 8 : 0), height: 15 * k),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 11 * k), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para])
            }
        }
    }

    func refreshAccessibility() { setAccessibilityLabel((item.kind == .app ? item.appName + ", " : "") + item.pageTitle + (subtitle.isEmpty ? "" : ", " + subtitle)) }
}

// MARK: - Group header

final class HeaderView: NSView {
    var group: WindowGroup { didSet { needsDisplay = true } }
    init(group: WindowGroup) { self.group = group; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let k = bounds.height / 32
        let d: CGFloat = 24 * k
        let c = NSRect(x: 2, y: (bounds.height - d) / 2, width: d, height: d)
        let colour = group.colorARGB.map { Palette.muted($0, dark: dark) } ?? NSColor.secondaryLabelColor.withAlphaComponent(0.5)
        colour.setFill()
        NSBezierPath(ovalIn: c).fill()
        let ia: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12 * k, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.95)]
        let isz = (group.initial as NSString).size(withAttributes: ia)
        (group.initial as NSString).draw(at: NSPoint(x: c.midX - isz.width / 2, y: c.midY - isz.height / 2), withAttributes: ia)
        let ta: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15 * k, weight: .semibold), .foregroundColor: NSColor.labelColor]
        let tsz = (group.title as NSString).size(withAttributes: ta)
        (group.title as NSString).draw(at: NSPoint(x: c.maxX + 10, y: (bounds.height - tsz.height) / 2), withAttributes: ta)
        var extra = "\(group.items.count)"
        if let s = group.subtitle { extra += " · " + s }
        let ea: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12 * k), .foregroundColor: NSColor.secondaryLabelColor]
        let esz = (extra as NSString).size(withAttributes: ea)
        (extra as NSString).draw(at: NSPoint(x: c.maxX + 10 + tsz.width + 8, y: (bounds.height - esz.height) / 2 + 0.5), withAttributes: ea)
    }
}

// MARK: - Grid

final class GridView: NSView {
    override var isFlipped: Bool { true }
    var groups: [WindowGroup] = [] { didSet { rebuild() } }
    private(set) var cards: [CardView] = []
    private var headers: [HeaderView] = []
    private var cardPool: [UInt32: CardView] = [:]
    var previews: [UInt32: NSImage] = [:]
    var rules = PreviewRules() { didSet { applyRules() } }
    var layoutInfo = GridLayout(headerFrames: [], cardFrames: [], contentHeight: 0)
    var cardWidth: CGFloat = 252
    var onSelect: ((Int) -> Void)?
    var onHoverIndex: ((Int) -> Void)?
    var onEye: ((WindowItem) -> Void)?
    var menuFor: ((WindowItem) -> NSMenu?)?
    var iconProvider: ((WindowItem) -> NSImage?)?
    var onTabs: ((WindowItem) -> Void)?
    var onCloseWindow: ((WindowItem) -> Void)?
    private var lastKey = ""

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        headers = groups.map { HeaderView(group: $0) }
        var newPool: [UInt32: CardView] = [:]
        cards = []
        for g in groups {
            for item in g.items {
                let c = cardPool[item.id] ?? CardView(item: item)
                c.item = item
                c.placeholderColor = g.colorARGB
                c.placeholderInitial = g.initial
                c.toolTip = item.profileFromSession ? "Profile identified from Chrome's session data (title match)" : nil
                if let ic = iconProvider?(item) { c.iconOverride = ic }
                c.previewHidden = rules.isHidden(item)
                c.preview = c.previewHidden ? nil : (previews[item.id] ?? c.preview)
                c.index = cards.count
                let i = cards.count
                c.onClick = { [weak self] in self?.onSelect?(i) }
                c.onHover = { [weak self] in self?.onHoverIndex?(i) }
                c.onEye = { [weak self, weak c] in if let it = c?.item { self?.onEye?(it) } }
                c.onTabs = { [weak self, weak c] in if let it = c?.item { self?.onTabs?(it) } }
                c.onCloseWindow = { [weak self, weak c] in if let it = c?.item { self?.onCloseWindow?(it) } }
                c.menuProvider = { [weak self, weak c] in c.flatMap { self?.menuFor?($0.item) } }
                c.refreshAccessibility()
                cards.append(c)
                newPool[item.id] = c
            }
        }
        cardPool = newPool
        headers.forEach(addSubview)
        cards.forEach(addSubview)
        relayout(force: true)
    }

    private func applyRules() {
        for c in cards {
            c.previewHidden = rules.isHidden(c.item)
            c.preview = c.previewHidden ? nil : previews[c.item.id]
        }
    }

    func setPreview(_ img: NSImage, for id: UInt32) {
        previews[id] = img
        if let c = cardPool[id], !rules.isHidden(c.item) { c.preview = img }
    }

    override func layout() { super.layout(); relayout(force: false) }

    func relayout(force: Bool) {
        let w = superview?.bounds.width ?? bounds.width
        let key = "\(w)/\(cardWidth)/\(groups.count)/\(cards.count)"
        if !force && key == lastKey { return }
        lastKey = key
        layoutInfo = GridMath.layout(counts: groups.map { $0.items.count }, width: w, card: CardMetrics.size(cardWidth),
                                     spacing: Config.cardSpacing, headerHeight: CardMetrics.header(cardWidth), groupGap: 22, inset: 22)
        for (h, f) in zip(headers, layoutInfo.headerFrames) { h.frame = f }
        for (c, f) in zip(cards, layoutInfo.cardFrames) { c.frame = f }
        let hgt = max(layoutInfo.contentHeight, superview?.bounds.height ?? 0)
        if frame.size.width != w || frame.size.height != hgt { setFrameSize(NSSize(width: w, height: hgt)) }
    }
}

// MARK: - Banner

final class BannerView: NSView {
    let label = NSTextField(labelWithString: "")
    let allow = NSButton(title: "Allow", target: nil, action: nil)
    let later = NSButton(title: "Not now", target: nil, action: nil)
    var onAllow: (() -> Void)?
    var onLater: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        label.font = .systemFont(ofSize: 12.5)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        for b in [allow, later] { b.bezelStyle = .rounded; b.controlSize = .small; b.target = self }
        allow.action = #selector(allowTapped); later.action = #selector(laterTapped)
        [label, allow, later].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func allowTapped() { onAllow?() }
    @objc private func laterTapped() { onLater?() }

    override func updateLayer() { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor }
    override var wantsUpdateLayer: Bool { true }
    override func layout() {
        super.layout()
        let h = bounds.height
        later.sizeToFit(); allow.sizeToFit()
        var right = bounds.width - 12
        if !later.isHidden { later.frame.origin = NSPoint(x: right - later.frame.width, y: (h - later.frame.height) / 2); right = later.frame.minX - 6 }
        allow.frame.origin = NSPoint(x: right - allow.frame.width, y: (h - allow.frame.height) / 2)
        label.frame = NSRect(x: 14, y: (h - 18) / 2, width: max(0, allow.frame.minX - 24), height: 18)
    }
}

// MARK: - Profile chips

/// One horizontally scrolling row: Active chips, a divider, Not active chips (dimmed). Never wraps.
final class ChipsView: NSView {
    var chips: [ChipModel] = [] { didSet { scrollX = min(scrollX, maxScroll); needsDisplay = true; updateMask() } }
    var showShortcuts = true { didSet { needsDisplay = true } }
    var onActivate: ((ChipModel, Bool) -> Void)?
    var onPin: ((ChipModel) -> Void)?
    private var hover = -1 { didSet { if hover != oldValue { needsDisplay = true } } }
    private var scrollX: CGFloat = 0 { didSet { if scrollX != oldValue { needsDisplay = true; updateMask() } } }
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    private static let nameFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    private static let keyFont = NSFont.systemFont(ofSize: 10.5)
    private static let labelFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    private var ordered: [ChipModel] { ChipGrouping.ordered(chips) }

    private func chipWidth(_ c: ChipModel, index: Int) -> CGFloat {
        var w: CGFloat = 8 + 20 + 7 + (c.name as NSString).size(withAttributes: [.font: Self.nameFont]).width + 6 + 18
        if showShortcuts && index < 9 { w += 4 + ("⌘\(index + 1)" as NSString).size(withAttributes: [.font: Self.keyFont]).width }
        return min(w, 220)
    }

    private struct Layout { var rects: [NSRect]; var labels: [(String, NSRect, Bool)]; var divider: CGFloat?; var total: CGFloat }

    private func layout_() -> Layout {
        let h = bounds.height, gap: CGFloat = 8
        let o = ordered
        let split = ChipGrouping.split(chips)
        var rects: [NSRect] = [], labels: [(String, NSRect, Bool)] = []
        var x: CGFloat = 0
        var divider: CGFloat? = nil
        func label(_ t: String, active: Bool) {
            let w = (t as NSString).size(withAttributes: [.font: Self.labelFont]).width + (active ? 16 : 0)
            labels.append((t, NSRect(x: x, y: 0, width: w, height: h), active)); x += w + 10
        }
        var i = 0
        if !split.active.isEmpty {
            label("Active \(split.active.count)", active: true)
            for _ in split.active { let w = chipWidth(o[i], index: i); rects.append(NSRect(x: x, y: 0, width: w, height: h)); x += w + gap; i += 1 }
        }
        if !split.inactive.isEmpty {
            if !split.active.isEmpty { x += 4; divider = x; x += 14 }
            label("Not active \(split.inactive.count)", active: false)
            for _ in split.inactive { let w = chipWidth(o[i], index: i); rects.append(NSRect(x: x, y: 0, width: w, height: h)); x += w + gap; i += 1 }
        }
        return Layout(rects: rects, labels: labels, divider: divider, total: max(0, x - gap))
    }

    private var maxScroll: CGFloat { max(0, layout_().total - bounds.width) }

    var visibleCount: Int { ordered.count }

    override func layout() { super.layout(); scrollX = min(scrollX, maxScroll); updateMask() }

    /// Soft edge fade where content continues beyond the visible area.
    private func updateMask() {
        guard let layer else { return }
        let m = CAGradientLayer()
        m.frame = bounds
        m.startPoint = CGPoint(x: 0, y: 0.5); m.endPoint = CGPoint(x: 1, y: 0.5)
        let fade = min(0.12, 36 / max(bounds.width, 1))
        let left: CGFloat = scrollX > 0.5 ? 0 : 1, right: CGFloat = scrollX < maxScroll - 0.5 ? 0 : 1
        m.colors = [NSColor.black.withAlphaComponent(left).cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.black.withAlphaComponent(right).cgColor]
        m.locations = [0, NSNumber(value: Double(fade)), NSNumber(value: Double(1 - fade)), 1]
        layer.mask = m
    }

    override func scrollWheel(with e: NSEvent) {
        let d = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? e.scrollingDeltaX : e.scrollingDeltaY
        scrollX = min(max(0, scrollX - d), maxScroll)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let lay = layout_()
        let o = ordered
        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform(); t.translateX(by: -scrollX, yBy: 0); t.concat()
        for (text, r, active) in lay.labels {
            let a: [NSAttributedString.Key: Any] = [.font: Self.labelFont, .foregroundColor: active ? NSColor.secondaryLabelColor : NSColor.tertiaryLabelColor]
            var x = r.minX
            if active {
                NSColor(srgbRed: 0.42, green: 0.64, blue: 0.50, alpha: 1).setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: r.midY - 3.5, width: 7, height: 7)).fill()
                x += 13
            }
            let sz = (text as NSString).size(withAttributes: a)
            (text as NSString).draw(at: NSPoint(x: x, y: r.midY - sz.height / 2), withAttributes: a)
        }
        if let dx = lay.divider {
            NSColor.labelColor.withAlphaComponent(0.18).setFill()
            NSRect(x: dx + 6, y: 6, width: 1, height: bounds.height - 12).fill()
        }
        for (i, r) in lay.rects.enumerated() where i < o.count {
            let c = o[i]
            let dim: CGFloat = c.active ? 1 : 0.6
            let hovered = hover == i
            NSColor.labelColor.withAlphaComponent((hovered ? 0.16 : (c.pinned ? 0.12 : 0.07)) * (c.active ? 1 : 0.8)).setFill()
            NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
            if c.pinned { NSColor.labelColor.withAlphaComponent(0.18 * dim).setStroke(); let b = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: r.height / 2, yRadius: r.height / 2); b.lineWidth = 1; b.stroke() }
            let d: CGFloat = 20
            let av = NSRect(x: r.minX + 6, y: r.midY - d / 2, width: d, height: d)
            Palette.muted(c.colorARGB, dark: dark).withAlphaComponent(dim).setFill()
            NSBezierPath(ovalIn: av).fill()
            let ia: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.95 * dim)]
            let isz = (c.initial as NSString).size(withAttributes: ia)
            (c.initial as NSString).draw(at: NSPoint(x: av.midX - isz.width / 2, y: av.midY - isz.height / 2), withAttributes: ia)
            let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
            let na: [NSAttributedString.Key: Any] = [.font: Self.nameFont, .foregroundColor: NSColor.labelColor.withAlphaComponent(dim), .paragraphStyle: para]
            let nsz = (c.name as NSString).size(withAttributes: na)
            var tw = r.width - 8 - 20 - 7 - 6 - 18
            var keyW: CGFloat = 0
            if showShortcuts && i < 9 { keyW = 4 + ("⌘\(i + 1)" as NSString).size(withAttributes: [.font: Self.keyFont]).width; tw -= keyW }
            (c.name as NSString).draw(in: NSRect(x: av.maxX + 7, y: r.midY - nsz.height / 2, width: tw, height: nsz.height), withAttributes: na)
            if showShortcuts && i < 9 {
                let ka: [NSAttributedString.Key: Any] = [.font: Self.keyFont, .foregroundColor: NSColor.tertiaryLabelColor]
                let tk = "⌘\(i + 1)"
                let ksz = (tk as NSString).size(withAttributes: ka)
                (tk as NSString).draw(at: NSPoint(x: av.maxX + 7 + min(nsz.width, tw) + 4, y: r.midY - ksz.height / 2), withAttributes: ka)
            }
            if c.pinned || hovered, let g = tintedSymbol(c.pinned ? "pin.fill" : "pin", size: 10, color: .labelColor) {
                g.draw(in: NSRect(x: r.maxX - 20, y: r.midY - g.size.height / 2, width: g.size.width, height: g.size.height),
                       from: .zero, operation: .sourceOver, fraction: c.pinned ? 0.75 : 0.45, respectFlipped: true, hints: nil)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func index(at pt: NSPoint) -> Int {
        let p = NSPoint(x: pt.x + scrollX, y: pt.y)
        return layout_().rects.firstIndex { $0.contains(p) } ?? -1
    }

    override func mouseMoved(with event: NSEvent) { hover = index(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { hover = -1 }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let i = index(at: pt)
        guard i >= 0, i < ordered.count else { return }
        let r = layout_().rects[i]
        if pt.x + scrollX > r.maxX - 24 { onPin?(ordered[i]); return }
        onActivate?(ordered[i], event.modifierFlags.contains(.option))
    }

    /// Cmd-1..9 (Cmd-Option-n opens a new window); the numbers follow the order shown (active first).
    func activate(index i: Int, newWindow: Bool) {
        let o = ordered
        guard i < o.count else { return }
        let r = layout_().rects[i]
        if r.minX < scrollX { scrollX = r.minX } else if r.maxX > scrollX + bounds.width { scrollX = min(maxScroll, r.maxX - bounds.width) }
        onActivate?(o[i], newWindow)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let i = index(at: convert(event.locationInWindow, from: nil))
        guard i >= 0, i < ordered.count else { return nil }
        return profileMenu(ordered[i])
    }

    private func profileMenu(_ c: ChipModel) -> NSMenu {
        let m = NSMenu()
        m.addItem(menuItem(c.pinned ? "Unpin \(c.name)" : "Pin \(c.name)") { [weak self] in self?.onPin?(c) })
        m.addItem(menuItem("Focus latest window", enabled: c.active) { [weak self] in self?.onActivate?(c, false) })
        m.addItem(menuItem("Open new window") { [weak self] in self?.onActivate?(c, true) })
        return m
    }
}

// MARK: - Top bar (search, mode switch, sort and actions, memory summary)

struct BarButton {
    var id: String
    var title: String
    var symbol: String? = nil
    var segment = false
    var selected = false
    var enabled = true
    var width: CGFloat = 80
    var frame = NSRect.zero
    var menu: (() -> NSMenu)? = nil
    var action: (() -> Void)? = nil
}

final class TopBarView: NSView {
    weak var owner: PanelView?
    var buttons: [BarButton] = [] { didSet { needsDisplay = true } }
    var searchRect = NSRect.zero

    // Only the buttons take mouse events; everything else falls through to the views below.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        return buttons.contains { $0.frame.contains(p) && $0.enabled } ? self : nil
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let b = buttons.first(where: { $0.frame.contains(p) }) else { return }
        if let m = b.menu?() { m.popUp(positioning: nil, at: NSPoint(x: b.frame.minX, y: b.frame.minY - 4), in: self) }
        else { b.action?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let p = owner else { return }
        let c = bounds
        // search field
        let field = searchRect
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: field, xRadius: 9, yRadius: 9).fill()
        if let tinted = tintedSymbol("magnifyingglass", size: 13, color: .secondaryLabelColor) {
            tinted.draw(in: NSRect(x: field.minX + 11, y: field.midY - 8, width: 16, height: 16))
        }
        let query = p.query
        let shownText = query.isEmpty ? (p.mode == .windows ? "Type to filter" : (p.mode == .processes ? "Filter by name, profile or pid" : "Filter by title, URL or profile")) : query
        let ta: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: query.isEmpty ? NSColor.tertiaryLabelColor : NSColor.labelColor]
        let tsz = (shownText as NSString).size(withAttributes: ta)
        (shownText as NSString).draw(in: NSRect(x: field.minX + 34, y: field.midY - tsz.height / 2, width: field.width - 44, height: tsz.height), withAttributes: ta)

        // segmented control background
        let segs = buttons.filter(\.segment)
        if let f = segs.first?.frame, let l = segs.last?.frame {
            let r = f.union(l).insetBy(dx: 0, dy: 0)
            NSColor.labelColor.withAlphaComponent(0.07).setFill()
            NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        }
        for b in buttons {
            if b.segment {
                if b.selected {
                    NSColor.labelColor.withAlphaComponent(0.16).setFill()
                    NSBezierPath(roundedRect: b.frame.insetBy(dx: 2, dy: 2), xRadius: b.frame.height / 2 - 2, yRadius: b.frame.height / 2 - 2).fill()
                }
            } else {
                NSColor.labelColor.withAlphaComponent(b.selected ? 0.16 : 0.07).setFill()
                NSBezierPath(roundedRect: b.frame, xRadius: b.frame.height / 2, yRadius: b.frame.height / 2).fill()
            }
            let col: NSColor = b.enabled ? (b.segment && !b.selected ? .secondaryLabelColor : .labelColor) : .tertiaryLabelColor
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12.5, weight: b.selected && b.segment ? .semibold : .medium), .foregroundColor: col]
            let sz = (b.title as NSString).size(withAttributes: a)
            var x = b.frame.midX - (sz.width + (b.symbol != nil && !b.title.isEmpty ? 20 : 0)) / 2
            if let sym = b.symbol, let g = tintedSymbol(sym, size: 12, color: col) {
                if b.title.isEmpty { x = b.frame.midX - g.size.width / 2 }
                g.draw(in: NSRect(x: x, y: b.frame.midY - g.size.height / 2, width: g.size.width, height: g.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
                x += g.size.width + 6
            }
            if !b.title.isEmpty { (b.title as NSString).draw(at: NSPoint(x: x, y: b.frame.midY - sz.height / 2), withAttributes: a) }
        }

        // second row: info on the left (tabs mode), memory summary on the right
        let rowMid = c.maxY - 64 - 19
        let sumA: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]
        let sum = p.memorySummary ?? "Memory: not available"
        let ssz = (sum as NSString).size(withAttributes: sumA)
        (sum as NSString).draw(at: NSPoint(x: c.maxX - 24 - ssz.width, y: rowMid - ssz.height / 2), withAttributes: sumA)
        if let info = p.rowInfo {
            let amber = NSColor(srgbRed: 0.80, green: 0.62, blue: 0.36, alpha: 1)
            let avail = c.width - 48 - ssz.width - 24
            let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
            let att = NSMutableAttributedString(string: info, attributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para])
            if !p.coverageText.isEmpty {
                att.append(NSAttributedString(string: "   " + p.coverageText, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: p.coverageGaps ? amber : NSColor.tertiaryLabelColor, .paragraphStyle: para]))
            }
            att.draw(in: NSRect(x: 24, y: rowMid - ssz.height / 2, width: max(60, avail), height: ssz.height + 2))
        }
        let hint = p.footerHint
        let ha: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor]
        let hsz = (hint as NSString).size(withAttributes: ha)
        (hint as NSString).draw(at: NSPoint(x: c.midX - hsz.width / 2, y: 5), withAttributes: ha)
    }
}

// MARK: - Panel content

enum PanelBanner { case none, screenRecording, accessibility, remoteDebugging, chromeData }
enum PanelMode: Equatable { case windows, tabs, processes, closed, visited, history
    var isLinks: Bool { self == .closed || self == .visited || self == .history } }
enum HistoryPageAction { case older, newer, jump(Date?) }

final class PanelView: NSView {
    let container = NSView()
    let effect = NSVisualEffectView()
    let scroll = NSScrollView()
    let grid = GridView()
    let banner = BannerView()
    let chips = ChipsView()
    let emptyTitle = NSTextField(labelWithString: "")
    let emptyDetail = NSTextField(labelWithString: "")
    let topBar = TopBarView()
    let tabScroll = NSScrollView()
    let tabList = TabListView()
    let procScroll = NSScrollView()
    let linkScroll = NSScrollView()
    let linkList = LinkListView()
    let procList = ProcListView()
    private(set) var mode = PanelMode.windows
    private(set) var tabScope: UInt32? = nil
    private var tabEntries: [TabEntry] = []
    var memorySummary: String?
    private var confirmSheet: ConfirmSheetView?
    private let toast = ToastView()
    private var menuGroups: [(String, [WindowItem])] = []
    var onModeChange: (() -> Void)?
    var onWindowSort: (() -> Void)?
    var onJumpTab: ((TabEntry) -> Void)?
    var onCloseTabs: (([TabEntry]) -> Void)?
    var onTabsOfWindow: ((WindowItem) -> Void)?
    var onCloseWindow: ((WindowItem) -> Void)?
    var onCloseProfile: (((String, [WindowItem])) -> Void)?
    var onQuit: (() -> Void)?
    var onUndo: (() -> Void)?
    var hasTabURLs = false
    private(set) var coverageText = ""
    private(set) var coverageGaps = false
    private(set) var sourceText = ""
    var onRefresh: (() -> Void)?
    func setCoverage(_ text: String, gaps: Bool, source: String) { coverageText = text; coverageGaps = gaps; sourceText = source; topBar.needsDisplay = true }
    /// Preferences live in UserDefaults; offscreen renders keep them in memory so they never touch the real ones.
    private var memPrefs: [String: String] = [:]
    private func pref(_ k: String) -> String? { solidBackground ? memPrefs[k] : UserDefaults.standard.string(forKey: k) }
    private func setPref(_ k: String, _ v: String) { if solidBackground { memPrefs[k] = v } else { UserDefaults.standard.set(v, forKey: k) } }
    var windowSort: WindowSort {
        get { WindowSort(rawValue: pref("windowSort") ?? "") ?? .profile }
        set { setPref("windowSort", newValue.rawValue) }
    }
    var tabSort: TabSort {
        get { TabSort(rawValue: pref("tabSort") ?? "") ?? .memory }
        set { setPref("tabSort", newValue.rawValue) }
    }
    var tabGroup: TabGroupBy {
        get { TabGroupBy(rawValue: pref("tabGroup") ?? "") ?? .profile }
        set { setPref("tabGroup", newValue.rawValue) }
    }
    var tabStyle: TabStyle {
        get { TabStyle(rawValue: pref("tabStyle") ?? "") ?? .list }
        set { setPref("tabStyle", newValue.rawValue) }
    }
    func setRenderPref(_ k: String, _ v: String) { memPrefs[k] = v }


    private(set) var query = ""
    private var allGroups: [WindowGroup] = []
    private var shown: [WindowGroup] = []
    var shownGroups: [WindowGroup] { shown }
    var allGroupsData: [WindowGroup] { allGroups }
    var chromeRunningFlag: Bool { chromeRunning }
    var hasChips: Bool { chips.chips.count >= 2 }
    private var scrollToTop = false
    private(set) var selected = 0
    private var bannerKind = PanelBanner.none
    private var chromeRunning = true
    private var rules = PreviewRules()
    var solidBackground = false           // offscreen rendering: no behind-window blur available
    var usable: NSRect?                   // area not covered by the menu bar / Dock, in view coordinates
    var sizeMode = PanelSize.full
    var previewSize = PreviewSize.l
    /// Width in points of the preview image of a card at the current layout.
    var previewPointWidth: CGFloat { grid.cardWidth - 2 * CardMetrics.pad }

    var onSelect: ((WindowItem) -> Void)?
    var onClose: (() -> Void)?
    var onBannerAllow: ((PanelBanner) -> Void)?
    var onBannerLater: ((PanelBanner) -> Void)?
    var onChipActivate: ((ChipModel, Bool) -> Void)?
    var onChipPin: ((ChipModel) -> Void)?
    var onPreviewAction: ((WindowItem, PreviewAction) -> Void)?
    var onManageHidden: (() -> Void)?


    override var isFlipped: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 20
        effect.layer?.masksToBounds = true
        container.wantsLayer = true
        container.layer?.cornerRadius = 20
        container.layer?.borderWidth = 1
        addSubview(container)
        container.addSubview(effect)
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay
        container.addSubview(scroll)
        topBar.owner = self
        container.addSubview(topBar)
        container.addSubview(chips)
        for sc in [tabScroll, procScroll, linkScroll] {
            sc.hasVerticalScroller = true; sc.autohidesScrollers = true; sc.drawsBackground = false; sc.borderType = .noBorder; sc.scrollerStyle = .overlay
            container.addSubview(sc, positioned: .below, relativeTo: topBar)
        }
        tabScroll.documentView = tabList
        procScroll.documentView = procList
        linkScroll.documentView = linkList
        linkScroll.isHidden = true
        linkList.onOpen = { [weak self] r in self?.onLinkOpen?(r) }
        linkList.onCopy = { [weak self] r in self?.onLinkCopy?(r) }
        procList.onJump = { [weak self] r in self?.onProcJump?(r) }
        procList.onCloseTab = { [weak self] r in self?.onProcCloseTab?(r) }
        tabScroll.isHidden = true; procScroll.isHidden = true
        tabList.onJump = { [weak self] e in self?.onJumpTab?(e) }
        tabList.onClose = { [weak self] es in self?.onCloseTabs?(es) }
        tabList.onSelectionChange = { [weak self] in self?.topBar.needsDisplay = true; self?.needsLayout = true }
        grid.onTabs = { [weak self] w in self?.setMode(.tabs, scope: w.id) }
        grid.onCloseWindow = { [weak self] w in self?.onCloseWindow?(w) }
        toast.isHidden = true
        toast.onUndo = { [weak self] in self?.onUndo?() }
        container.addSubview(banner)
        banner.isHidden = true
        emptyTitle.font = .systemFont(ofSize: 20, weight: .semibold)
        emptyTitle.alignment = .center
        emptyDetail.font = .systemFont(ofSize: 13)
        emptyDetail.textColor = .secondaryLabelColor
        emptyDetail.alignment = .center
        emptyDetail.maximumNumberOfLines = 3
        emptyDetail.lineBreakMode = .byWordWrapping
        container.addSubview(emptyTitle); container.addSubview(emptyDetail)
        grid.onSelect = { [weak self] i in self?.choose(i) }
        grid.onHoverIndex = { [weak self] i in self?.select(i, scroll: false) }
        grid.onEye = { [weak self] w in self?.eyeTapped(w) }
        grid.menuFor = { [weak self] w in self?.contextMenu(for: w) }
        banner.onAllow = { [weak self] in guard let s = self else { return }; s.onBannerAllow?(s.bannerKind) }
        banner.onLater = { [weak self] in guard let s = self else { return }; s.onBannerLater?(s.bannerKind) }
        chips.onActivate = { [weak self] c, n in self?.onChipActivate?(c, n) }
        chips.onPin = { [weak self] c in self?.onChipPin?(c) }
    }
    required init?(coder: NSCoder) { fatalError() }

    // Clicking the dimmed backdrop closes the panel.
    override func mouseDown(with event: NSEvent) {
        if !container.frame.contains(convert(event.locationInWindow, from: nil)) { onClose?() }
    }
    override func updateLayer() { layer?.backgroundColor = NSColor.black.withAlphaComponent(solidBackground ? 0 : 0.28).cgColor }
    override var wantsUpdateLayer: Bool { true }
    override func viewDidChangeEffectiveAppearance() { container.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor; needsDisplay = true }

    private func containerRect() -> NSRect {
        let u = usable ?? bounds
        switch sizeMode {
        case .full: return u.insetBy(dx: 24, dy: 18)
        case .large:
            let w = u.width * 0.86, h = u.height * 0.88
            return NSRect(x: u.midX - w / 2, y: u.midY - h / 2, width: w, height: h)
        case .compact:
            let w = min(1400, u.width - 80), h = min(u.height - 60, 940)
            return NSRect(x: u.midX - w / 2, y: u.midY - h / 2, width: w, height: h)
        }
    }

    override func layout() {
        super.layout()
        container.frame = containerRect()
        effect.frame = container.bounds
        effect.isHidden = solidBackground
        topBar.frame = container.bounds
        let cw = container.bounds.width
        var y = container.bounds.height - 64
        let sumW = ((memorySummary ?? "Memory: not available") as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
        chips.isHidden = !(hasChips && mode == .windows)
        chips.showShortcuts = cw > 900
        if !chips.isHidden { chips.frame = NSRect(x: 22, y: y - 34, width: max(160, cw - 44 - sumW - 20), height: 30) }
        y -= 42
        rebuildBar()
        if !banner.isHidden {
            banner.frame = NSRect(x: 22, y: y - 44, width: cw - 44, height: 38)
            y -= 50
        }
        let area = NSRect(x: 0, y: 22, width: cw, height: max(0, y - 22))
        scroll.frame = area; tabScroll.frame = area; procScroll.frame = area; linkScroll.frame = area
        scroll.isHidden = mode != .windows; tabScroll.isHidden = mode != .tabs; procScroll.isHidden = mode != .processes; linkScroll.isHidden = !mode.isLinks
        linkList.relayout()
        tabList.style = tabStyle
        tabList.relayout(); procList.relayout()
        confirmSheet?.frame = container.bounds
        toast.frame = NSRect(x: container.bounds.midX - toast.idealWidth / 2, y: 40, width: toast.idealWidth, height: 40)
        // adaptive cards: as large as the preference allows while everything fits, else the minimum and scroll
        grid.cardWidth = GridMath.fitCardWidth(counts: shown.map { $0.items.count }, width: cw, height: scroll.frame.height,
                                               minW: Config.minCardWidth, maxW: previewSize.maxCardWidth,
                                               spacing: Config.cardSpacing, inset: 22, groupGap: 22)
        grid.relayout(force: true)
        if scrollToTop { scrollToTop = false; grid.scroll(NSPoint(x: 0, y: 0)) }
        emptyTitle.isHidden = emptyTitle.isHidden || mode != .windows; emptyDetail.isHidden = emptyDetail.isHidden || mode != .windows
        emptyTitle.frame = NSRect(x: 40, y: container.bounds.height / 2 - 6, width: cw - 80, height: 28)
        emptyDetail.frame = NSRect(x: 80, y: container.bounds.height / 2 - 60, width: cw - 160, height: 52)
        container.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
        if solidBackground {
            container.layer?.backgroundColor = (effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 0.16, alpha: 0.96) : NSColor(white: 0.93, alpha: 0.96)).cgColor
        }
    }

    // MARK: data

    // MARK: modes, tabs, processes

    var rowInfo: String? {
        if mode.isLinks {
            let n = linkList.rows.count
            switch mode {
            case .closed: return "\(n) recently closed tab\(n == 1 ? "" : "s")"
            case .visited: return "\(n) \(visitedBySite ? "site" : "page")\(n == 1 ? "" : "s") · \(visitedRange.label.lowercased()) · \(visitedMode.label.lowercased())"
            default: return "\(historyPageText) · \(n) visit\(n == 1 ? "" : "s") shown"
            }
        }
        guard mode == .tabs else { return nil }
        let n = tabList.flat.count
        let w = Set(tabList.flat.map { $0.tab.windowID }).count
        var s = "\(n) tab\(n == 1 ? "" : "s") in \(w) window\(w == 1 ? "" : "s")"
        if !sourceText.isEmpty { s += " (\(sourceText))" }
        if !tabList.selection.isEmpty { s += " · \(tabList.selection.count) selected" }
        return s
    }
    var footerHint: String {
        switch mode {
        case .windows:
            let base = hasChips ? "↩ open   esc close   ⇥ ←↑↓→ move   1–9 window   ⌘1–9 profile" : "↩ open   esc close   ⇥ ←↑↓→ move   1–9 jump"
            return coverageGaps ? base + "   ·   some windows: tabs not readable (see All tabs)" : base
        case .tabs: return "↩ jump   ⌫ close tab   space select   ⌘A all   ⌘Z undo   esc back"
        case .processes: return "esc back"
        case .closed, .visited, .history: return "↩ open in its profile   ⌘C copy URL   esc back"
        }
    }

    func setMode(_ m: PanelMode, scope: UInt32? = nil) {
        mode = m
        tabScope = m == .tabs ? scope : nil
        if m == .windows { applyFilter(keepSelection: selectedItem?.id) }
        rebuildTabs()
        needsLayout = true; topBar.needsDisplay = true
        onModeChange?()
    }

    func setTabEntries(_ e: [TabEntry]) { tabEntries = e; rebuildTabs(); topBar.needsDisplay = true }
    private var procs: [ProcInfo] = []
    private var procIdentities: [Int32: ProcIdentity] = [:]
    var onIdentify: (() -> Void)?
    var onLinkOpen: ((LinkRow) -> Void)?
    var onLinkCopy: ((LinkRow) -> Void)?
    var onLinksChanged: (() -> Void)?          // mode, profile, range or sort changed: reload
    var onHistoryPage: ((HistoryPageAction) -> Void)?
    private var allLinkRows: [LinkRow] = []
    private(set) var linkProfile: String? = nil        // profile dir filter, nil = all
    var linkProfiles: [(dir: String, name: String)] = []
    private(set) var historyPageText = ""
    var historyCanGoOlder = false, historyCanGoNewer = false
    var historyOn: Bool { UserDefaults.standard.bool(Config.historyFeaturesKey, default: true) }
    var visitedRange: HistoryRange {
        get { HistoryRange(rawValue: pref("visitedRange") ?? "") ?? .week }
        set { setPref("visitedRange", newValue.rawValue) }
    }
    var visitedMode: VisitedMode {
        get { VisitedMode(rawValue: pref("visitedMode") ?? "") ?? .count }
        set { setPref("visitedMode", newValue.rawValue) }
    }
    var visitedBySite: Bool {
        get { pref("visitedBySite") == "1" }
        set { setPref("visitedBySite", newValue ? "1" : "0") }
    }
    func setLinks(_ rows: [LinkRow], empty: String, pageText: String = "", older: Bool = false, newer: Bool = false, colors: [String: UInt32] = [:]) {
        allLinkRows = rows; historyPageText = pageText; historyCanGoOlder = older; historyCanGoNewer = newer
        linkList.emptyText = empty; linkList.profileColors = colors
        rebuildLinks(); needsLayout = true; topBar.needsDisplay = true
    }
    func rebuildLinks() {
        linkList.kind = mode == .closed ? .closed : (mode == .visited ? .visited : .history)
        linkList.visitedActivity = visitedMode == .activity
        let rows = HistoryLogic.filter(allLinkRows, query: query, profile: nil)
        linkList.setRows(rows)
        if rows.isEmpty && !allLinkRows.isEmpty { linkList.emptyText = "Nothing matches “\(query)”." }
    }
    func setLinkProfile(_ dir: String?) { linkProfile = dir; onLinksChanged?() }
    var onProcJump: ((ProcRow) -> Void)?
    var onProcCloseTab: ((ProcRow) -> Void)?
    var procGroup: ProcGroupBy {
        get { ProcGroupBy(rawValue: pref("procGroup") ?? "") ?? .profile }
        set { setPref("procGroup", newValue.rawValue) }
    }
    func setProcs(_ p: [ProcInfo]) { procs = p; procList.available = !p.isEmpty; rebuildProcs() }
    func setProcIdentities(_ ids: [Int32: ProcIdentity], info: String, stale: Bool, colors: [String: UInt32]) {
        procIdentities = ids; procList.info = info; procList.infoStale = stale; procList.profileColors = colors; rebuildProcs()
    }
    func setIdentifying(_ on: Bool) { identifying = on; needsLayout = true; topBar.needsDisplay = true }
    private(set) var identifying = false
    private func rebuildProcs() {
        let rows = procs.map { ProcRow(proc: $0, identity: procIdentities[$0.pid]) }
        let shownRows = ProcGrouping.filter(rows, query: query)
        procList.setData(rows: rows, groups: ProcGrouping.group(shownRows, by: procGroup))
    }
    func setMemorySummary(_ s: String?) { memorySummary = s; needsLayout = true; topBar.needsDisplay = true }
    func setCloseMenu(_ g: [(String, [WindowItem])]) { menuGroups = g }

    private func rebuildTabs() {
        var es = tabEntries
        if let sc = tabScope { es = es.filter { $0.tab.windowID == sc } }
        es = TabLogic.filter(es, query: query)
        es = TabLogic.sort(es, by: tabScope == nil ? tabSort : .window)
        tabList.setData(TabLogic.group(es, by: tabScope == nil ? tabGroup : .none))
        topBar.needsDisplay = true
    }

    func showConfirm(_ plan: ConfirmPlan, onConfirm: @escaping () -> Void) {
        confirmSheet?.removeFromSuperview()
        let c = ConfirmSheetView(plan: plan, onConfirm: { [weak self] in self?.dismissConfirm(); onConfirm() }, onCancel: { [weak self] in self?.dismissConfirm() })
        c.frame = container.bounds
        container.addSubview(c)
        confirmSheet = c
        c.needsLayout = true
    }
    private func dismissConfirm() { confirmSheet?.removeFromSuperview(); confirmSheet = nil }
    var confirmVisible: Bool { confirmSheet != nil }

    func showToast(_ text: String) {
        toast.text = text
        if toast.superview == nil { container.addSubview(toast) }
        toast.isHidden = false
        needsLayout = true
    }
    func hideToast() { toast.isHidden = true }
    func tabListClearSelection() { tabList.clearSelection() }
    var toastVisible: Bool { !toast.isHidden }

    private func menuOf(_ items: [NSMenuItem]) -> NSMenu { let m = NSMenu(); items.forEach { m.addItem($0) }; return m }

    private func rebuildBar() {
        let cw = container.bounds.width, h = container.bounds.height
        let midY = h - 35
        topBar.searchRect = NSRect(x: 22, y: h - 52, width: min(320, max(170, cw * 0.22)), height: 34)
        var bs: [BarButton] = []
        var x = topBar.searchRect.maxX + 14
        var segs: [(String, String, PanelMode)] = [("mode.windows", "Windows", .windows), ("mode.tabs", "All tabs", .tabs), ("mode.procs", "Processes", .processes)]
        if historyOn { segs += [("mode.closed", "Closed", .closed), ("mode.visited", "Most visited", .visited), ("mode.history", "History", .history)] }
        for (id, title, m) in segs {
            let sw: CGFloat = m == .visited ? 104 : (m == .processes ? 90 : 80)
            var b = BarButton(id: id, title: title, segment: true, width: sw)
            b.selected = m == mode && !(m == .tabs && tabScope != nil) || (m == .windows && mode == .tabs && tabScope != nil)
            b.frame = NSRect(x: x, y: midY - 15, width: sw, height: 30)
            b.action = { [weak self] in self?.setMode(m) }
            x += sw
            bs.append(b)
        }
        x += 10
        if mode == .tabs, tabScope != nil {
            var b = BarButton(id: "back", title: "Back to windows", symbol: "chevron.left", width: 150)
            b.frame = NSRect(x: x, y: midY - 15, width: 150, height: 30)
            b.action = { [weak self] in self?.setMode(.windows) }
            bs.append(b)
        }
        var rx = cw - 22
        func right(_ id: String, _ title: String, _ symbol: String?, _ w: CGFloat, enabled: Bool = true, menu: (() -> NSMenu)? = nil, action: (() -> Void)? = nil) {
            var b = BarButton(id: id, title: title, symbol: symbol, width: w)
            b.enabled = enabled; b.menu = menu; b.action = action
            rx -= w
            b.frame = NSRect(x: rx, y: midY - 15, width: w, height: 30)
            rx -= 8
            bs.append(b)
        }
        right("more", "", "ellipsis", 38, menu: { [weak self] in self?.moreMenu() ?? NSMenu() })
        right("refresh", "", "arrow.clockwise", 38, action: { [weak self] in self?.onRefresh?() })
        switch mode {
        case .windows:
            right("sort", "Sort: \(windowSort.label)", nil, 230, menu: { [weak self] in
                guard let self else { return NSMenu() }
                return self.menuOf(WindowSort.allCases.map { s in menuItem(s.label, checked: s == self.windowSort) { self.windowSort = s; self.onWindowSort?() } })
            })
        case .tabs:
            right("style", "", tabStyle == .list ? "list.bullet" : "square.grid.2x2", 42, action: { [weak self] in
                guard let self else { return }
                self.tabStyle = self.tabStyle == .list ? .gallery : .list
                self.needsLayout = true; self.topBar.needsDisplay = true
            })
            if tabScope == nil {
                let gl: [TabGroupBy: String] = [.profile: "Profile", .window: "Window", .none: "None"]
                right("group", "Group: \(gl[tabGroup] ?? "")", nil, 150, menu: { [weak self] in
                    guard let self else { return NSMenu() }
                    return self.menuOf(TabGroupBy.allCases.map { g in menuItem(gl[g] ?? "", checked: g == self.tabGroup) { self.tabGroup = g; self.rebuildTabs(); self.needsLayout = true } })
                })
                let sl: [TabSort: String] = [.memory: "Memory (high to low)", .window: "Window order", .title: "Title"]
                right("tsort", "Sort: \(sl[tabSort] ?? "")", nil, 230, menu: { [weak self] in
                    guard let self else { return NSMenu() }
                    return self.menuOf(TabSort.allCases.map { t in menuItem(sl[t] ?? "", checked: t == self.tabSort) { self.tabSort = t; self.rebuildTabs(); self.needsLayout = true } })
                })
            }
        case .closed, .visited, .history:
            let pname = linkProfile.flatMap { d in linkProfiles.first { $0.dir == d }?.name } ?? "All profiles"
            right("lprofile", "Profile: \(pname)", nil, 170, menu: { [weak self] in
                guard let self else { return NSMenu() }
                var items = [menuItem("All profiles", checked: self.linkProfile == nil) { self.setLinkProfile(nil) }]
                items += self.linkProfiles.map { p in menuItem(p.name, checked: self.linkProfile == p.dir) { self.setLinkProfile(p.dir) } }
                return self.menuOf(items)
            })
            if mode == .visited {
                right("vsite", visitedBySite ? "By site" : "By page", "globe", 120, action: { [weak self] in self?.visitedBySite.toggle(); self?.onLinksChanged?(); self?.needsLayout = true })
                right("vmode", visitedMode.label, nil, 130, menu: { [weak self] in
                    guard let self else { return NSMenu() }
                    return self.menuOf(VisitedMode.allCases.map { m in menuItem(m.label, checked: m == self.visitedMode) { self.visitedMode = m; self.onLinksChanged?(); self.needsLayout = true } })
                })
                right("vrange", visitedRange.label, nil, 110, menu: { [weak self] in
                    guard let self else { return NSMenu() }
                    return self.menuOf(HistoryRange.allCases.map { r in menuItem(r.label, checked: r == self.visitedRange) { self.visitedRange = r; self.onLinksChanged?(); self.needsLayout = true } })
                })
            }
            if mode == .history {
                right("hjump", "Go to…", "calendar", 104, menu: { [weak self] in
                    guard let self else { return NSMenu() }
                    return self.menuOf(HistoryLogic.jumpTargets(now: Date()).map { (label, date) in menuItem(label) { self.onHistoryPage?(.jump(date)) } })
                })
                right("hnewer", "Newer", "chevron.left", 90, enabled: historyCanGoNewer, action: { [weak self] in self?.onHistoryPage?(.newer) })
                right("hold", "Older", "chevron.right", 90, enabled: historyCanGoOlder, action: { [weak self] in self?.onHistoryPage?(.older) })
            }
        case .processes:
            let gl = procGroup
            right("pgroup", "Group: \(gl.label)", nil, 150, menu: { [weak self] in
                guard let self else { return NSMenu() }
                return self.menuOf(ProcGroupBy.allCases.map { g in menuItem(g.label, checked: g == self.procGroup) { self.procGroup = g; self.rebuildProcs(); self.needsLayout = true } })
            })
            right("identify", identifying ? "Identifying…" : "Identify processes", "scope", 190, enabled: !identifying, action: { [weak self] in self?.onIdentify?() })
        }
        // drop right-hand controls that would run into the segmented control
        let minX = (bs.filter(\.segment).last?.frame.maxX ?? 0) + 20
        bs = bs.filter { $0.segment || $0.id == "back" || $0.frame.minX >= minX }
        topBar.buttons = bs
    }

    private func moreMenu() -> NSMenu {
        let m = NSMenu()
        switch mode {
        case .windows:
            let sub = NSMenu()
            for (title, ws) in menuGroups { sub.addItem(menuItem("\(title)  (\(ws.count) window\(ws.count == 1 ? "" : "s"))") { [weak self] in self?.onCloseProfile?((title, ws)) }) }
            if menuGroups.isEmpty { sub.addItem(menuItem("No windows", enabled: false) {}) }
            let it = NSMenuItem(title: "Close all windows of a profile", action: nil, keyEquivalent: ""); it.submenu = sub; m.addItem(it)
        case .tabs:
            let sel = tabList.selectedEntries
            m.addItem(menuItem("Select all   ⌘A") { [weak self] in self?.tabList.selectAll() })
            m.addItem(menuItem("Close selected (\(sel.count))…", enabled: !sel.isEmpty) { [weak self] in self?.onCloseTabs?(sel) })
            let f = tabList.focused
            m.addItem(menuItem("Close other tabs in this window…", enabled: f != nil) { [weak self] in
                guard let self, let f = self.tabList.focused else { return }
                self.onCloseTabs?(self.tabEntries.filter { $0.tab.windowID == f.tab.windowID && $0.tab.key != f.tab.key })
            })
            let dupes = duplicateEntries()
            m.addItem(menuItem(hasTabURLs ? "Close duplicate tabs (\(dupes.count))…" : "Close duplicate tabs (needs tab URLs: turn on in Setup)", enabled: !dupes.isEmpty) { [weak self] in self?.onCloseTabs?(dupes) })
            if let sc = tabScope, let w = windowForID(sc) {
                m.addItem(.separator())
                m.addItem(menuItem("Close this window…") { [weak self] in self?.onCloseWindow?(w) })
            }
        case .processes, .closed, .visited, .history: break
        }
        m.addItem(.separator())
        m.addItem(menuItem("Quit Chrome…") { [weak self] in self?.onQuit?() })
        return m
    }

    private func windowForID(_ id: UInt32) -> WindowItem? { allGroups.flatMap(\.items).first { $0.id == id } }

    private func duplicateEntries() -> [TabEntry] {
        var out: [TabEntry] = []
        let scoped = tabScope == nil ? tabEntries : tabEntries.filter { $0.tab.windowID == tabScope }
        for (_, es) in Dictionary(grouping: scoped, by: { $0.tab.windowID }) {
            let sorted = es.sorted { $0.tab.index < $1.tab.index }
            let idx = TabLogic.duplicates(sorted.map(\.tab))
            out += idx.map { sorted[$0] }
        }
        return out
    }

    func setChips(_ c: [ChipModel]) { chips.chips = c; needsLayout = true; topBar.needsDisplay = true }

    func setRules(_ r: PreviewRules) { rules = r; grid.rules = r }

    func setData(groups: [WindowGroup], chromeRunning: Bool, banner kind: PanelBanner) {
        let keep = selectedItem?.id
        if grid.cards.isEmpty { scrollToTop = true }
        allGroups = groups
        self.chromeRunning = chromeRunning
        bannerKind = kind
        applyFilter(keepSelection: keep)
        banner.later.isHidden = kind == .accessibility || kind == .chromeData       // the Accessibility card stays until it is granted
        switch kind {
        case .none: banner.isHidden = true
        case .screenRecording:
            banner.label.stringValue = "Previews need Screen Recording permission. Without it you still get titles and switching."
            banner.allow.title = "Allow…"; banner.isHidden = false
        case .chromeData:
            banner.label.stringValue = "macOS blocks ChromeScope from reading Chrome's profile data, so windows cannot be grouped by profile. Allow Full Disk Access."
            banner.allow.title = "Open Settings…"; banner.isHidden = false
        case .remoteDebugging:
            banner.label.stringValue = "Chrome's remote debugging is on. Connect to list tabs of every profile and Space (Chrome asks you to approve)."
            banner.allow.title = "Connect…"; banner.isHidden = false
        case .accessibility:
            banner.label.stringValue = "Grant Accessibility to group windows by profile and to raise them."
            banner.allow.title = "Grant Accessibility…"; banner.isHidden = false
        }
        banner.needsLayout = true
        needsLayout = true
    }

    private var selectedItem: WindowItem? {
        let flat = Grouping.flatten(shown)
        return flat.indices.contains(selected) ? flat[selected] : nil
    }

    private func applyFilter(keepSelection: UInt32?) {
        shown = Grouping.filter(allGroups, query: query)
        grid.groups = shown
        let flat = Grouping.flatten(shown)
        if let k = keepSelection, let i = flat.firstIndex(where: { $0.id == k }) { selected = i } else { selected = 0 }
        if flat.isEmpty {
            if !chromeRunning && allGroups.isEmpty {
                emptyTitle.stringValue = "Chrome isn't running"
                emptyDetail.stringValue = hasChips ? "Pick a profile above to open Chrome in it." : "Open Google Chrome and its windows will show up here."
            } else if allGroups.isEmpty {
                emptyTitle.stringValue = "No Chrome windows"
                emptyDetail.stringValue = "Chrome is running but has no open windows."
            } else {
                emptyTitle.stringValue = "No matches"
                emptyDetail.stringValue = "Nothing matches “\(query)”. Backspace to edit the filter."
            }
        }
        emptyTitle.isHidden = !flat.isEmpty; emptyDetail.isHidden = !flat.isEmpty
        select(selected, scroll: !scrollToTop)
        topBar.needsDisplay = true
        needsLayout = true
    }

    func setPreview(_ img: NSImage, for id: UInt32) { grid.setPreview(img, for: id) }

    func select(_ i: Int, scroll doScroll: Bool) {
        let n = grid.cards.count
        guard n > 0 else { return }
        let j = min(max(i, 0), n - 1)
        if grid.cards.indices.contains(selected) { grid.cards[selected].selected = false }
        selected = j
        grid.cards[j].selected = true
        if doScroll { grid.scrollToVisible(grid.cards[j].frame.insetBy(dx: 0, dy: -30)) }
    }

    private func choose(_ i: Int) {
        let flat = Grouping.flatten(shown)
        if flat.indices.contains(i) { onSelect?(flat[i]) }
    }

    // MARK: hidden previews

    private func eyeTapped(_ w: WindowItem) {
        if !rules.isHidden(w) { onPreviewAction?(w, w.kind == .app ? .hideApp : .hideWindow); return }
        if rules.windowRuleActive(w) { onPreviewAction?(w, .showWindow) }
        else if rules.appRuleActive(w) { onPreviewAction?(w, .showApp) }
        else if let m = contextMenu(for: w) { NSMenu.popUpContextMenu(m, with: NSApp.currentEvent ?? NSEvent(), for: self) }
    }

    func contextMenu(for w: WindowItem) -> NSMenu? {
        let m = NSMenu()
        let act = { [weak self] (a: PreviewAction) -> (() -> Void) in { () -> Void in self?.onPreviewAction?(w, a) } }
        let open = allGroups.flatMap(\.items)
        func plural(_ n: Int) -> String { n == 1 ? "1 open window" : "\(n) open windows" }
        if w.kind == .app {
            let on = rules.appRuleActive(w)
            let n = rules.matches(.app, key: PreviewKeys.appKey(w) ?? "", in: open)
            m.addItem(menuItem(on ? "Show previews for \(w.appName)" : "Hide previews for this app, \(w.appName) (\(plural(n)))", act(on ? .showApp : .hideApp)))
        } else {
            // The default is exactly one window. Broader scopes are separate, explicit items that say what they affect.
            let on = rules.windowRuleActive(w)
            m.addItem(menuItem(on ? "Show preview for this window" : "Hide preview for this window only", act(on ? .showWindow : .hideWindow)))
            if rules.isSessionOnly(w) {
                m.addItem(menuItem("Remembered for this session only: another window has the same title", enabled: false) {})
            }
            m.addItem(.separator())
            let seg = PreviewKeys.siteKey(w.pageTitle)
            let sn = rules.matches(.site, key: PreviewKeys.siteKey(w), in: open)
            let son = rules.siteRuleActive(w)
            m.addItem(menuItem(son ? "Show previews for all windows of this site “\(seg)”" : "Hide previews for all windows of this site “\(seg)” (\(plural(sn)))", act(son ? .showSite : .hideSite)))
            if let pk = PreviewKeys.profileKey(w) {
                let name = grid.groups.first { $0.items.contains { $0.id == w.id } }?.title ?? "this profile"
                let pn = rules.matches(.profile, key: pk, in: open)
                let pon = rules.profileRuleActive(w)
                m.addItem(menuItem(pon ? "Show previews for profile “\(name)”" : "Hide previews for this profile “\(name)” (\(plural(pn)))", act(pon ? .showProfile : .hideProfile)))
            }
        }
        m.addItem(.separator())
        m.addItem(menuItem("Manage hidden previews…") { [weak self] in self?.onManageHidden?() })
        return m
    }

    // MARK: keyboard

    /// Returns true when the event was consumed.
    func handleKey(_ e: NSEvent) -> Bool {
        if let sheet = confirmSheet {
            let cmd = e.modifierFlags.contains(.command)
            if (e.keyCode == 36 || e.keyCode == 76) && cmd { sheet.confirm() }
            else if e.keyCode == 36 || e.keyCode == 76 || e.keyCode == 53 { sheet.cancel() }     // Return and Esc both cancel
            return true
        }
        if mode != .windows { return handleTabsKey(e) }
        if e.modifierFlags.contains(.command), e.charactersIgnoringModifiers == "z", toastVisible { onUndo?(); return true }
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if mods.contains(.command) {
            // Cmd-1..9: profile chips (Cmd-Option-n: new window). Everything else with Cmd is swallowed: selection only.
            if let c = e.charactersIgnoringModifiers, c.count == 1, let d = Int(c), d >= 1, d <= 9 {
                chips.activate(index: d - 1, newWindow: mods.contains(.option))
            }
            return true
        }
        if mods.contains(.control) { return false }
        switch Int(e.keyCode) {
        case 53: if !query.isEmpty { setQuery("") } else { onClose?() }; return true     // esc: clear filter first
        case 36, 76: choose(selected); return true
        case 123: select(GridMath.move(from: selected, .left, frames: grid.layoutInfo.cardFrames), scroll: true); return true
        case 124: select(GridMath.move(from: selected, .right, frames: grid.layoutInfo.cardFrames), scroll: true); return true
        case 125: select(GridMath.move(from: selected, .down, frames: grid.layoutInfo.cardFrames), scroll: true); return true
        case 126: select(GridMath.move(from: selected, .up, frames: grid.layoutInfo.cardFrames), scroll: true); return true
        case 48:
            let n = grid.cards.count
            if n > 0 { select(e.modifierFlags.contains(.shift) ? (selected - 1 + n) % n : (selected + 1) % n, scroll: true) }
            return true
        case 51: if !query.isEmpty { setQuery(String(query.dropLast())) }; return true
        default: break
        }
        guard let chars = e.characters, !chars.isEmpty else { return true }
        if query.isEmpty, chars.count == 1, let d = Int(chars), d >= 1, d <= 9 {
            choose(d - 1); return true
        }
        let printable = chars.filter { !$0.isNewline && $0.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) } }
        if !printable.isEmpty { setQuery(query + printable) }
        return true
    }

    func setQuery(_ q: String) {
        query = q
        scrollToTop = true
        applyFilter(keepSelection: nil)
        if mode == .tabs { rebuildTabs() }
        if mode == .processes { rebuildProcs() }
        if mode.isLinks { rebuildLinks() }
    }

    /// Keys in the Tabs and Processes modes. Always consumed.
    private func handleTabsKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        if mods.contains(.command) {
            let c = e.charactersIgnoringModifiers ?? ""
            if c == "a", mode == .tabs { tabList.selectAll() }
            else if c == "c", mode.isLinks, let f = linkList.focused { onLinkCopy?(f) }
            else if c == "z", toastVisible { onUndo?() }
            return true
        }
        if mods.contains(.control) { return false }
        switch Int(e.keyCode) {
        case 53:
            if !query.isEmpty { setQuery("") } else { setMode(.windows) }
            return true
        default: break
        }
        if mode.isLinks {
            switch Int(e.keyCode) {
            case 125: linkList.move(1); return true
            case 126: linkList.move(-1); return true
            case 36, 76: if let f = linkList.focused { onLinkOpen?(f) }; return true
            case 51: if !query.isEmpty { setQuery(String(query.dropLast())) }; return true
            default: break
            }
            guard let chars = e.characters, !chars.isEmpty else { return true }
            let printable = chars.filter { !$0.isNewline && $0.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) } }
            if !printable.isEmpty { setQuery(query + printable) }
            return true
        }
        if mode == .processes {
            if Int(e.keyCode) == 51 { if !query.isEmpty { setQuery(String(query.dropLast())) }; return true }
            guard let chars = e.characters, !chars.isEmpty else { return true }
            let printable = chars.filter { !$0.isNewline && $0.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) } }
            if !printable.isEmpty { setQuery(query + printable) }
            return true
        }
        guard mode == .tabs else { return true }
        switch Int(e.keyCode) {
        case 36, 76: if let f = tabList.focused { onJumpTab?(f) }; return true
        case 123: tabList.move(.left); return true
        case 124: tabList.move(.right); return true
        case 125: tabList.move(.down); return true
        case 126: tabList.move(.up); return true
        case 48: tabList.move(e.modifierFlags.contains(.shift) ? .up : .down); return true
        case 49: if query.isEmpty { tabList.toggleFocus(); return true }
        case 117: closeFocusedOrSelected(); return true
        case 51:
            if !query.isEmpty { setQuery(String(query.dropLast())) } else { closeFocusedOrSelected() }
            return true
        default: break
        }
        guard let chars = e.characters, !chars.isEmpty else { return true }
        let printable = chars.filter { !$0.isNewline && $0.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) } }
        if !printable.isEmpty { setQuery(query + printable) }
        return true
    }

    private func closeFocusedOrSelected() {
        let sel = tabList.selectedEntries
        if !sel.isEmpty { onCloseTabs?(sel) } else if let f = tabList.focused { onCloseTabs?([f]) }
    }
}

// MARK: - Window

final class OverlayPanel: NSPanel {
    var keyHandler: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) { if keyHandler?(event) != true { super.keyDown(with: event) } }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { keyHandler?(event) ?? false ? true : super.performKeyEquivalent(with: event) }
    override func cancelOperation(_ sender: Any?) { _ = keyHandler?(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!) }
}

final class PanelController: NSObject {
    private var panel: OverlayPanel?
    let view = PanelView()
    private let source = WindowSource.shared
    private var snapshot: Snapshot?
    private(set) var isOpen = false
    private var refreshToken = 0
    private var observers: [NSObjectProtocol] = []
    private var axTimer: Timer?
    private var backingScale: CGFloat = 2
    var onProfileColors: (([UInt32]) -> Void)?
    var onRulesChanged: (() -> Void)?
    var onSetup: (() -> Void)?
    var openGate: (() -> Bool)?       // false: do not open (setup is shown instead)

    private let usageStore = JSONStore<UsageData>(url: Paths.support.appendingPathComponent("usage.json"))
    private let rulesStore = JSONStore<PreviewRules>(url: Paths.support.appendingPathComponent("preview-rules.json"))
    private(set) var usage = UsageData()
    private(set) var rules = PreviewRules()
    private let chromeID = BrowserDef.all[0].bundleID
    private lazy var manage = ManageWindowController(controller: self)
    private var tabData: [UInt32: WindowTabs] = [:]
    private var axReads: [UInt32: AXRead] = [:]
    private var merged = MergeResult()
    private var coverage = TabMerge.Coverage(text: "", hasGaps: false, unreadable: [])
    private var undoContext: [Int: String?] = [:]
    private var rdDismissed = false
    private let history = HistoryStore()
    private let closedReader = SessionReader()
    private var pager = HistoryLogic.Pager()
    private var linkToken = 0
    private var lastHistoryRows: [LinkRow] = []
    private var gate = SnapshotGate()
    var currentWindows: [WindowItem] { snapshot?.windows ?? [] }

    /// Space change, wake, unlock, app activation: whatever was listed before may be wrong (for example read while the
    /// screen was locked). The next open lists again, and an open panel refreshes now.
    func invalidateSnapshot() { gate.invalidate(); if isOpen { refresh() } }
    private var tmIdentities: [Int32: ProcIdentity] = [:]
    private var tmAt: Date?
    private var tmNote = ""
    private var identifying = false
    private let instanceStore = JSONStore<[String: String]>(url: Paths.support.appendingPathComponent("cdp-contexts.json"))
    private var undo = UndoStack()
    private var undoTimer: Timer?
    private var lightTimer: Timer?
    private var procs: [ProcInfo] = []
    private let tabQueue = DispatchQueue(label: "local.dan.ChromeScope.tabs", qos: .userInitiated)

    override init() {
        super.init()
        usage = usageStore.load() ?? UsageData()
        rules = rulesStore.load() ?? PreviewRules()
        view.setRules(rules)
        view.onClose = { [weak self] in self?.close() }
        view.onSelect = { [weak self] w in
            self?.noteUse(w)
            self?.close()
            Focus.raise(w)
        }
        view.onBannerAllow = { [weak self] kind in
            self?.close()
            if kind == .remoteDebugging { RemoteDebugging.shared.connect(); return }     // Chrome shows its approval prompt
            if kind == .chromeData { Permissions.openSettings("Privacy_AllFiles"); self?.onSetup?(); return }
            self?.onSetup?()          // the onboarding window handles prompts, Settings panes and restarts
        }
        view.onBannerLater = { [weak self] kind in
            if kind == .screenRecording { UserDefaults.standard.set(true, forKey: Config.dismissedScreenRecordingKey) }
            if kind == .remoteDebugging { self?.rdDismissed = true }
            self?.render()
        }
        view.onChipActivate = { [weak self] c, n in self?.chipActivate(c.dir, newWindow: n) }
        view.onChipPin = { [weak self] c in
            guard let self else { return }
            Usage.togglePin(&self.usage, key: Usage.key(self.chromeID, c.dir))
            self.usageStore.save(self.usage)
            self.renderChips()
        }
        view.onPreviewAction = { [weak self] w, a in self?.applyRule(a, w) }
        view.onManageHidden = { [weak self] in self?.close(); self?.showManage() }
        view.onModeChange = { [weak self] in self?.modeChanged() }
        view.onLinksChanged = { [weak self] in self?.pager = HistoryLogic.Pager(); self?.loadLinks() }
        view.onLinkOpen = { [weak self] r in self?.close(); Focus.openProfile(bundleID: BrowserDef.all[0].bundleID, dir: r.profileDir, url: r.url) }
        view.onLinkCopy = { r in NSPasteboard.general.clearContents(); NSPasteboard.general.setString(r.url, forType: .string) }
        view.onHistoryPage = { [weak self] a in self?.historyPage(a) }
        view.onIdentify = { [weak self] in self?.identifyProcesses() }
        view.onProcJump = { [weak self] r in self?.procJump(r) }
        view.onProcCloseTab = { [weak self] r in self?.procCloseTab(r) }
        view.onRefresh = { [weak self] in self?.refresh(); Task { await RemoteDebugging.shared.reload() } }
        RemoteDebugging.shared.onChange = { [weak self] in DispatchQueue.main.async { self?.remergeNow() } }
        view.onWindowSort = { [weak self] in self?.render() }
        view.onJumpTab = { [weak self] e in self?.jump(e) }
        view.onCloseTabs = { [weak self] es in self?.requestCloseTabs(es) }
        view.onCloseWindow = { [weak self] w in self?.requestCloseWindows([w], title: nil) }
        view.onCloseProfile = { [weak self] pair in self?.requestCloseWindows(pair.1, title: pair.0) }
        view.onQuit = { [weak self] in self?.requestQuit() }
        view.onUndo = { [weak self] in self?.performUndo() }
    }

    func toggle() { isOpen ? close() : open() }

    // MARK: usage

    private func noteUse(_ w: WindowItem) {
        guard w.kind == .browser, w.browserID == chromeID, let d = w.profileDir else { return }
        Usage.bump(&usage, key: Usage.key(chromeID, d), now: Date().timeIntervalSince1970)
        usageStore.save(usage)
    }

    private func chipActivate(_ dir: String, newWindow: Bool) {
        guard let profiles = snapshot?.profiles[chromeID], profiles.contains(where: { $0.dir == dir }) else { return }
        Usage.bump(&usage, key: Usage.key(chromeID, dir), now: Date().timeIntervalSince1970)
        usageStore.save(usage)
        close()
        if !newWindow, let w = snapshot?.windows.filter({ $0.kind == .browser && $0.browserID == chromeID && $0.profileDir == dir }).min(by: { $0.zIndex < $1.zIndex }) {
            Focus.raise(w)
        } else {
            Focus.openProfile(bundleID: chromeID, dir: dir)
        }
    }

    private func renderChips() {
        let profiles = snapshot?.profiles[chromeID] ?? []
        let ordered = Usage.ordered(profiles, browserID: chromeID, data: usage, now: Date().timeIntervalSince1970)
        let pins = Set(usage.pinned)
        var active = Set(snapshot?.windows.filter { $0.kind == .browser && $0.browserID == chromeID }.compactMap(\.profileDir) ?? [])
        active.formUnion(WindowSource.shared.loadedProfiles)       // profiles Chrome has loaded (lsof), even if a window is unresolved
        view.setChips(ordered.map { ChipModel(dir: $0.dir, name: $0.name, colorARGB: $0.colorARGB, initial: $0.initial, pinned: pins.contains(Usage.key(chromeID, $0.dir)), active: active.contains($0.dir)) })
    }

    // MARK: hidden previews

    func applyRule(_ a: PreviewAction, _ w: WindowItem) {
        let name = snapshot?.profiles[w.browserID]?.first { $0.dir == w.profileDir }?.name
        PreviewKeys.apply(a, to: &rules, window: w, profileName: name, open: snapshot?.windows ?? [])
        setRules(rules)
    }

    func setRules(_ r: PreviewRules) {
        rules = r
        rulesStore.save(r)
        view.setRules(r)
        if let s = snapshot { PreviewStore.shared.remove(s.windows.filter { r.isHidden($0) }.map(\.id)) }
        onRulesChanged?()
        if isOpen { refresh() }            // newly shown windows get captured; hidden ones are never captured
    }

    func showManage() { manage.show() }
    var openWindows: [WindowItem] { snapshot?.windows ?? [] }

    // MARK: open / close

    private func screenForPanel() -> NSScreen {
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    func open() {
        guard !isOpen else { return }
        if let g = openGate, !g() { return }
        isOpen = true
        let screen = screenForPanel()
        backingScale = screen.backingScaleFactor
        let p = panel ?? makePanel()
        panel = p
        p.setFrame(screen.frame, display: false)
        view.frame = NSRect(origin: .zero, size: screen.frame.size)
        let vf = screen.visibleFrame, sf = screen.frame
        view.usable = NSRect(x: vf.minX - sf.minX, y: vf.minY - sf.minY, width: vf.width, height: vf.height)
        view.setMode(.windows)
        view.sizeMode = UserDefaults.standard.panelSize
        view.previewSize = UserDefaults.standard.previewSize
        // First paint: cached snapshot if there is one, otherwise a quick synchronous listing.
        if snapshot == nil || !gate.usable(now: Date()) { snapshot = source.snapshot(probeOtherSpaces: false); gate.took(at: Date()) }
        render()
        p.alphaValue = 0
        p.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { c in c.duration = 0.1; p.animator().alphaValue = 1 }

        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.close() })
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { [weak self] _ in if self?.identifying != true { self?.close() } })
        startAXPollIfNeeded()
        RemoteDebugging.shared.active = true
        if RemoteDebugging.shared.state == .connected { Task { await RemoteDebugging.shared.reload() } }
        refresh()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        refreshToken += 1
        axTimer?.invalidate(); axTimer = nil
        RemoteDebugging.shared.active = false
        lightTimer?.invalidate(); lightTimer = nil
        undoTimer?.invalidate(); undoTimer = nil
        view.hideToast()
        observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        panel?.orderOut(nil)
        view.setQuery("")
        view.setMode(.windows)
    }

    /// While the Accessibility card is showing, re-check once a second so groups appear as soon as it is granted.
    private func startAXPollIfNeeded() {
        axTimer?.invalidate(); axTimer = nil
        guard !Permissions.accessibility else { return }
        axTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard let self, self.isOpen else { t.invalidate(); return }
            if Permissions.accessibility { t.invalidate(); self.axTimer = nil; self.refresh() }
        }
    }

    private func makePanel() -> OverlayPanel {
        let p = OverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = view
        p.keyHandler = { [weak self] e in self?.view.handleKey(e) ?? false }
        return p
    }

    private func banner(for s: Snapshot) -> PanelBanner {
        if !Permissions.chromeDataReadable && !s.windows.isEmpty { return .chromeData }      // nothing can be grouped without it
        if !s.accessibility && !s.windows.isEmpty { return .accessibility }       // never dismissed: it is why grouping is off
        if !s.screenRecording && !UserDefaults.standard.bool(forKey: Config.dismissedScreenRecordingKey) { return .screenRecording }
        if !rdDismissed && RemoteDebugging.shared.enabled && RemoteDebugging.shared.state == .ready { return .remoteDebugging }
        return .none
    }

    private func render() {
        guard let s = snapshot else { return }
        let groups = Grouping.group(s.windows, profiles: s.profiles, axMissing: !s.accessibility, sort: view.windowSort)
        let before = rules
        rules.sync(s.windows)            // per-window rules follow their window; identical titles are detected
        if rules != before { rulesStore.save(rules) }
        view.setCloseMenu(Grouping.group(s.windows, profiles: s.profiles).filter { !$0.isApps }.map { ($0.title, $0.items) })
        view.hasTabURLs = merged.tabs.values.contains { $0.contains { $0.url != nil } }
        view.setTabEntries(tabEntriesNow())
        view.setCoverage(coverage.text, gaps: coverage.hasGaps, source: sourceText())
        view.setRules(rules)
        for w in s.windows where !rules.isHidden(w) { if let img = PreviewStore.shared.image(for: w.id) { view.setPreview(img, for: w.id) } }
        renderChips()
        view.setData(groups: groups, chromeRunning: s.chromeRunning, banner: banner(for: s))
        view.layoutSubtreeIfNeeded()
        view.needsDisplay = true
        let colours = Array(Dictionary(grouping: s.windows.compactMap { w in w.profileDir.flatMap { d in s.profiles[w.browserID]?.first { $0.dir == d }?.colorARGB } }, by: { $0 }).keys)
        onProfileColors?(colours)
    }

    /// Size in pixels of a card's preview area on this display: what the capture has to be sharp enough for.
    private func previewTargetPixels() -> CGSize {
        let w = view.previewPointWidth
        let cardW = w + 2 * CardMetrics.pad
        return CGSize(width: (w * backingScale).rounded(.up), height: (CardMetrics.previewHeight(cardW) * backingScale).rounded(.up))
    }

    // MARK: tabs and memory

    private struct ReadOut { var data: [UInt32: WindowTabs]; var ax: [UInt32: AXRead]; var procs: [ProcInfo] }

    /// Reads every tab strip (Accessibility) and the Chrome process table. Background thread. URLs only when
    /// Automation is allowed and the user turned them on.
    private func readTabsAndProcesses(_ snap: Snapshot, wantURLs: Bool) -> ReadOut {
        var data: [UInt32: WindowTabs] = [:]
        var ax: [UInt32: AXRead] = [:]
        if snap.accessibility {
            for w in snap.windows where w.kind == .browser {
                guard let el = snap.axWindows[w.id] else { ax[w.id] = .notVisible; continue }
                let r = TabSource.read(window: el, windowID: w.id)
                if let wt = r.tabs { data[w.id] = wt; ax[w.id] = .tabs(wt.tabs.map(\.info)) }
                else { ax[w.id] = .noTabStrip(r.hasToolbar ? "tab strip not exposed" : "popup or app-style window") }
            }
        }
        if wantURLs, !data.isEmpty, TabCounts.allowed(bundleID: chromeID, ask: false) {
            TabCounts.warmUp()
            var infos = data.mapValues { $0.tabs.map(\.info) }
            TabURLs.apply(TabURLs.fetch(bundleID: chromeID), to: &infos)
            for (wid, list) in infos { for (i, t) in list.enumerated() { data[wid]?.tabs[i].info.url = t.url }; ax[wid] = .tabs(list) }
        }
        return ReadOut(data: data, ax: ax, procs: ProcessProbe.list())
    }

    /// Merges Accessibility and remote-debugging data into one tab list per window, updates the window items
    /// (tab count, memory, profile) and the coverage report. Main thread.
    private func applyMerge(_ snap: inout Snapshot, _ out: ReadOut) {
        tabData = out.data
        axReads = out.ax
        let rd = RemoteDebugging.shared
        var m = TabMerge.merge(ax: out.ax, windows: snap.windows, ext: rd.windows, knownInstances: instanceStore.load() ?? [:])
        if m.instanceProfile != (instanceStore.load() ?? [:]) { instanceStore.save(m.instanceProfile) }
        if !snap.accessibility {
            for (id, st) in m.status { if case .unreadable = st { m.status[id] = .unreadable("Accessibility not granted") } }
        } else if snap.screenLocked {
            for (id, st) in m.status { if case .unreadable = st { m.status[id] = .unreadable("screen locked: Accessibility cannot read windows") } }
        }
        for i in snap.windows.indices {
            let id = snap.windows[i].id
            if let d = m.profileForWindow[id], snap.windows[i].profileDir == nil { snap.windows[i].profileDir = d; snap.windows[i].profileNote = nil }
            switch m.status[id] {
            case .readable(let n, _)?:
                var list = m.tabs[id] ?? []
                for j in list.indices { if let t = list[j].extTabID, list[j].memoryMB == nil { list[j].heapMB = rd.heapMB(for: t) } }
                m.tabs[id] = list
                let mem = TabLogic.windowMemory(list)
                snap.windows[i].tabCount = n; snap.windows[i].memoryMB = mem.mb; snap.windows[i].memoryComplete = mem.complete
                snap.windows[i].tabsUnreadable = false
            case .unreadable?: snap.windows[i].tabCount = nil; snap.windows[i].memoryMB = nil; snap.windows[i].tabsUnreadable = true
            default: break
            }
        }
        merged = m
        coverage = TabMerge.coverage(windows: snap.windows, status: m.status, profileName: { [self] w in profileName(w, snap) }, helperConnected: rd.state == .connected)
        let ids = m.tabs.values.flatMap { $0 }.filter { $0.extTabID != nil && $0.memoryMB == nil }.compactMap(\.extTabID)
        if view.mode != .windows, !ids.isEmpty { rd.fetchHeaps(ids) }
    }

    private func setProcs(_ p: [ProcInfo]) {
        procs = p
        view.setProcs(p)
        recomputeIdentities()
        if p.isEmpty { view.setMemorySummary(nil); return }
        let t = ProcessClassifier.totals(p)
        view.setMemorySummary("Chrome \(TabLogic.formatMB(t.total))  ·  " + t.byBucket.prefix(4).map { "\($0.0) \(TabLogic.formatMB($0.1))" }.joined(separator: "  ·  "))
    }

    /// Where the tab lists come from, for the header of the tab views.
    private func sourceText() -> String {
        let ax = snapshot?.accessibility == true
        let rd = RemoteDebugging.shared.state == .connected
        if rd && ax { return "from remote debugging + Accessibility" }
        if rd { return "from remote debugging" }
        return ax ? "from Accessibility" : "no source"
    }

    // MARK: recently closed, most visited, history (read locally, off the main thread)

    private func loadLinks() {
        guard isOpen, view.mode.isLinks else { return }
        guard view.historyOn else { view.setLinks([], empty: "History features are switched off (status menu: \"History features\")."); return }
        let all = snapshot?.profiles[chromeID] ?? []
        view.linkProfiles = all.map { ($0.dir, $0.name) }
        guard !all.isEmpty else {
            view.setLinks([], empty: Permissions.chromeDataReadable ? "No Chrome profiles found." : "macOS blocks ChromeScope from reading Chrome's data. Allow Full Disk Access (Setup, \"Chrome's profile data\")."); return
        }
        let profs = view.linkProfile.map { d in all.filter { $0.dir == d } } ?? all
        let mode = view.mode, range = view.visitedRange, vmode = view.visitedMode, bySite = view.visitedBySite
        var colors: [String: UInt32] = [:]
        for p in all { colors[p.name] = p.colorARGB }
        let def = BrowserDef.all[0]
        let before = pager.before, page = pager.page
        linkToken += 1
        let token = linkToken
        tabQueue.async { [weak self] in
            guard let self else { return }
            var rows: [LinkRow] = [], empty = "", older = false
            switch mode {
            case .closed:
                rows = Array(self.closedReader.closedTabs(profiles: profs, def: def).prefix(200))
                empty = "No recently closed tabs in the current session files."
            case .visited:
                rows = HistoryLogic.mostVisited(self.history.visited(profiles: profs, def: def, range: range, mode: vmode), mode: vmode, groupBySite: bySite, limit: 100)
                empty = "No history found for this range."
            default:
                rows = self.history.recent(profiles: profs, def: def, before: before, limit: 100)
                older = rows.count >= 100
                empty = before == nil ? "No history found." : "No older visits."
            }
            DispatchQueue.main.async {
                guard self.isOpen, token == self.linkToken else { return }
                self.lastHistoryRows = rows
                self.view.setLinks(rows, empty: empty, pageText: mode == .history ? "Page \(page)" : "", older: older, newer: page > 1, colors: colors)
            }
        }
    }

    private func historyPage(_ a: HistoryPageAction) {
        switch a {
        case .older: pager.older(lastShown: lastHistoryRows.last?.date)
        case .newer: pager.newer()
        case .jump(let d): pager.jump(to: d)
        }
        loadLinks()
    }

    // MARK: process identities

    /// Value matches (always, local) merged with the Task Manager mapping (when the user ran it). A guess never
    /// replaces something Chrome itself said.
    private func recomputeIdentities() {
        let entries = tabEntriesNow()
        let live = Set(procs.map(\.pid))
        let stale = tmAt.map { Date().timeIntervalSince($0) > 60 } ?? false
        var ids = ProcessIdentifier.fromValues(procs: procs, tabs: entries)
        ids = ProcessIdentifier.merge(ids, tmIdentities.filter { live.contains($0.key) })
        // the task manager identified the non-tab processes by kind; plain types need no identity
        var info = tmNote
        if let t = tmAt { info = "Task Manager read \(ageText(t))" + (stale ? " (older than a minute: identify again)" : "") + (tmNote.isEmpty ? "" : "  ·  " + tmNote) }
        else if tmNote.isEmpty { info = "not identified yet" }
        var colors: [String: UInt32] = [:]
        if let s = snapshot { for p in s.profiles.values.flatMap({ $0 }) { colors[p.name] = p.colorARGB } }
        view.setProcIdentities(ids, info: info, stale: stale, colors: colors)
    }

    private func ageText(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        return s < 5 ? "just now" : (s < 90 ? "\(s) s ago" : "\(s / 60) min ago")
    }

    /// User-triggered: opens Chrome's Task Manager through Accessibility, reads it, closes it, restores focus.
    private func identifyProcesses() {
        guard !identifying, snapshot?.accessibility == true else { tmNote = "Accessibility is needed to read Chrome's Task Manager"; recomputeIdentities(); return }
        guard let chrome = NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).first else { tmNote = "Chrome is not running"; recomputeIdentities(); return }
        identifying = true; view.setIdentifying(true)
        let previous = NSWorkspace.shared.frontmostApplication
        let procsNow = procs
        let entries = tabEntriesNow()
        tabQueue.async { [weak self] in
            let result = TaskManagerReader.read(pid: chrome.processIdentifier)
            DispatchQueue.main.async {
                guard let self else { return }
                self.identifying = false; self.view.setIdentifying(false)
                if let p = previous, p.processIdentifier != chrome.processIdentifier { p.activate() }      // give focus back
                switch result {
                case .success(let out):
                    let rows = TaskManagerTable.parse(headers: out.headers, rows: out.rows)
                    self.tmIdentities = ProcessIdentifier.fromTaskManager(procs: procsNow, rows: rows, tabs: entries)
                    self.tmAt = Date()
                    self.tmNote = out.pidColumn ? "" : "Process ID column unavailable: matched by name and memory (probable)"
                    if rows.isEmpty { self.tmNote = "Task Manager had no readable rows" }
                case .failure(let f):
                    self.tmNote = "Could not read Chrome's Task Manager (\(f))"
                }
                self.recomputeIdentities()
                self.panel?.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func procJump(_ r: ProcRow) {
        if let k = r.identity?.tabKey, let e = tabEntriesNow().first(where: { $0.tab.key == k }) { jump(e); return }
        if let id = r.identity?.windowID, let w = windowItem(id) { close(); Focus.raise(w) }
    }

    private func procCloseTab(_ r: ProcRow) {
        guard let k = r.identity?.tabKey, let e = tabEntriesNow().first(where: { $0.tab.key == k }) else { return }
        requestCloseTabs([e])
    }

    private func profileName(_ w: WindowItem, _ s: Snapshot) -> String {
        s.profiles[w.browserID]?.first { $0.dir == w.profileDir }?.name ?? w.profileLabel ?? "Other windows"
    }

    /// Tab entries for the All tabs view: every window with a tab list, helper-only windows, and a row per window whose
    /// tabs cannot be read, so nothing is silently omitted.
    private func tabEntriesNow() -> [TabEntry] {
        guard let s = snapshot else { return [] }
        var tabs = merged.tabs
        var wins = s.windows.filter { tabs[$0.id] != nil } + merged.extraWindows
        let notes = TabMerge.noteTabs(for: coverage.unreadable)
        for (id, t) in notes { tabs[id] = [t] }
        wins += s.windows.filter { notes[$0.id] != nil }
        let pn = { [self] (w: WindowItem) -> String in profileName(w, s) }
        return TabLogic.entries(windows: wins, tabs: tabs, profileName: pn)
    }

    private func modeChanged() {
        lightTimer?.invalidate(); lightTimer = nil
        RemoteDebugging.shared.active = isOpen
        if view.mode.isLinks { pager = HistoryLogic.Pager(); loadLinks(); return }
        guard isOpen, view.mode != .windows else { return }
        refreshLight()
        lightTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] t in
            guard let self, self.isOpen, self.view.mode != .windows else { t.invalidate(); return }
            self.refreshLight()
        }
    }

    /// Cheap re-read of tab strips and process memory while a tab or process view is showing. Never runs when closed.
    private func refreshLight() {
        guard let snap = snapshot else { return }
        let wantURLs = UserDefaults.standard.bool(Config.tabCountsKey, default: false)
        tabQueue.async { [weak self] in
            guard let self else { return }
            let out = self.readTabsAndProcesses(snap, wantURLs: wantURLs)
            DispatchQueue.main.async {
                guard self.isOpen, self.view.mode != .windows || true, !self.view.confirmVisible else { return }
                var s = self.snapshot ?? snap
                self.applyMerge(&s, out)
                self.snapshot = s
                self.setProcs(out.procs)
                self.render()
            }
        }
    }

    /// Re-merges with the data already read (remote-debugging pushes). No Accessibility work.
    private func remergeNow() {
        guard isOpen, var s = snapshot else { return }
        applyMerge(&s, ReadOut(data: tabData, ax: axReads, procs: procs))
        snapshot = s
        render()
    }

    // MARK: actions on tabs and windows (always Chrome's own close paths; nothing is forced)

    private func windowItem(_ id: UInt32) -> WindowItem? { snapshot?.windows.first { $0.id == id } ?? merged.extraWindows.first { $0.id == id } }

    private func jump(_ e: TabEntry) {
        let w = windowItem(e.tab.windowID)
        if e.tab.note != nil { close(); if let w { Focus.raise(w) }; return }          // a window whose tabs cannot be read
        if let t = e.tab.extTabID {
            close()
            RemoteDebugging.shared.activate(t)
            if let w, w.pid != 0 { noteUse(w); DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { Focus.raise(w) } }
            return
        }
        guard let ref = tabData[e.tab.windowID]?.tabs.first(where: { $0.info.index == e.tab.index }) else { return }
        close()
        TabSource.select(ref)
        if let w { noteUse(w); Focus.raise(w) }
    }

    private func requestCloseTabs(_ all: [TabEntry]) {
        let es = all.filter { $0.tab.note == nil }
        guard !es.isEmpty else { return }
        if es.count == 1 { performClose(es, withUndo: true); return }
        view.showConfirm(Confirm.tabs(count: es.count, windows: Set(es.map { $0.tab.windowID }).count)) { [weak self] in self?.performClose(es, withUndo: false) }
    }

    private func performClose(_ es: [TabEntry], withUndo: Bool) {
        var closed = 0
        let viaCDP = es.filter { $0.tab.extTabID != nil }
        for e in es.filter({ $0.tab.extTabID == nil }).sorted(by: { ($0.tab.windowID, $1.tab.index) < ($1.tab.windowID, $0.tab.index) }) {
            if let ref = tabData[e.tab.windowID]?.tabs.first(where: { $0.info.index == e.tab.index }), TabSource.close(ref) { closed += 1 }
        }
        if !viaCDP.isEmpty { RemoteDebugging.shared.close(viaCDP.compactMap(\.tab.extTabID)) { [weak self] n in _ = n; self?.refreshLight() }; closed += viaCDP.count }
        view.tabListClearSelection()
        if withUndo, closed == 1, let e = es.first {
            let u = undo.push(title: e.tab.title, url: e.tab.url, windowID: e.tab.windowID, now: Date().timeIntervalSince1970)
            undoContext[u.id] = e.tab.instance
            view.showToast("Closed “\(u.title.prefix(48))”")
            undoTimer?.invalidate()
            undoTimer = Timer.scheduledTimer(withTimeInterval: UndoStack.lifetime, repeats: false) { [weak self] _ in self?.view.hideToast(); self?.undo.prune(now: Date().timeIntervalSince1970) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.refreshLight() }
    }

    private func performUndo() {
        guard let u = undo.take(now: Date().timeIntervalSince1970) else { view.hideToast(); return }
        view.hideToast(); undoTimer?.invalidate()
        if let url = u.url, let ctx = undoContext[u.id] ?? nil { RemoteDebugging.shared.reopen(url: url, contextID: ctx); return }
        guard let w = windowItem(u.windowID) else { return }
        close()
        Focus.raise(w)
        // Chrome's own "Reopen Closed Tab" restores the tab (with its history) into the window that was just raised.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { _ = TabSource.reopenClosedTab(pid: w.pid) }
    }

    private func requestCloseWindows(_ ws: [WindowItem], title: String?) {
        guard !ws.isEmpty else { return }
        let tabs = ws.reduce(0) { $0 + ($1.tabCount ?? 0) }
        let plan = ws.count == 1 && title == nil ? Confirm.window(tabs: ws[0].tabCount ?? 0, name: ws[0].pageTitle) : Confirm.profile(name: title ?? "this profile", windows: ws.count, tabs: tabs)
        view.showConfirm(plan) { [weak self] in
            guard let self else { return }
            for w in ws { if let el = self.source.axElements(pid: w.pid)[w.id] { TabSource.closeWindow(el) } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.refresh() }
        }
    }

    private func requestQuit() {
        let running = BrowserDef.all.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.bundleID).isEmpty }
        guard !running.isEmpty else { return }
        let names = running.map(\.name).joined(separator: " and ")
        let ids = Set(running.map(\.bundleID))
        let ws = snapshot?.windows.filter { $0.kind == .browser && ids.contains($0.browserID) } ?? []
        let plan = Confirm.quit(browser: names, windows: ws.count, tabs: ws.reduce(0) { $0 + ($1.tabCount ?? 0) })
        view.showConfirm(plan) { [weak self] in
            for d in running { NSRunningApplication.runningApplications(withBundleIdentifier: d.bundleID).forEach { _ = $0.terminate() } }   // graceful, like Cmd-Q
            self?.close()
        }
    }

    private let chromeIDValue = BrowserDef.all[0].bundleID

    /// Fresh listing, then fresh previews (never for windows with hidden previews) and tab counts, off the main thread.
    private func refresh() {
        refreshToken += 1
        let token = refreshToken
        let wantTabs = UserDefaults.standard.bool(Config.tabCountsKey, default: false)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var snap = self.source.snapshot()
            let out = self.readTabsAndProcesses(snap, wantURLs: wantTabs)
            DispatchQueue.main.async {
                guard self.isOpen, token == self.refreshToken else { return }
                self.applyMerge(&snap, out)
                self.setProcs(out.procs)
                self.snapshot = snap
                self.gate.took(at: Date())
                PreviewStore.shared.prune(keeping: Set(snap.windows.map(\.id)))
                self.render()
                self.startAXPollIfNeeded()
                let items = snap.windows.filter { !self.rules.isHidden($0) }
                let px = self.previewTargetPixels()
                Task.detached(priority: .userInitiated) {
                    await PreviewStore.shared.refresh(items, target: px) { id, img in
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.isOpen, token == self.refreshToken else { return }
                            self.view.setPreview(img, for: id)
                        }
                    }
                }
            }
        }
    }
}
