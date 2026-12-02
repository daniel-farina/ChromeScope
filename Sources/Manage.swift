import AppKit

/// Small window listing the hidden-preview rules, each with a Remove button.
final class ManageWindowController: NSObject {
    private weak var controller: PanelController?
    private var window: NSWindow?
    private let stack = NSStackView()

    init(controller: PanelController) { self.controller = controller }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 380), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Hidden previews"
            w.isReleasedWhenClosed = false
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 8
            stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
            let scroll = NSScrollView(frame: w.contentView!.bounds)
            scroll.autoresizingMask = [.width, .height]
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            let doc = FlippedView()
            doc.translatesAutoresizingMaskIntoConstraints = false
            stack.translatesAutoresizingMaskIntoConstraints = false
            doc.addSubview(stack)
            NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo: doc.topAnchor), stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
                                         stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor), stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor)])
            scroll.documentView = doc
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
            w.contentView?.addSubview(scroll)
            w.center()
            window = w
        }
        reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func reload() {
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        guard let c = controller else { return }
        let rules = c.rules
        let open = c.openWindows
        if rules.isEmpty {
            let l = NSTextField(labelWithString: "No hidden previews. Right-click a card, or use the eye button, to hide one.")
            l.textColor = .secondaryLabelColor
            stack.addArrangedSubview(l)
            return
        }
        let top = NSStackView(); top.orientation = .horizontal; top.spacing = 12
        top.addArrangedSubview(NSButton(title: "Clear all", target: self, action: #selector(showAll)))
        let note = NSTextField(labelWithString: "\(rules.count) rule\(rules.count == 1 ? "" : "s")")
        note.textColor = .secondaryLabelColor
        top.addArrangedSubview(note)
        stack.addArrangedSubview(top)

        func section(_ title: String, _ detail: String) {
            let h = NSTextField(labelWithString: title)
            h.font = .systemFont(ofSize: 12, weight: .semibold)
            stack.addArrangedSubview(h)
            let d = NSTextField(wrappingLabelWithString: detail)
            d.font = .systemFont(ofSize: 11); d.textColor = .secondaryLabelColor
            d.preferredMaxLayoutWidth = 420
            stack.addArrangedSubview(d)
        }
        func row(_ label: String, _ info: String, _ remove: @escaping () -> Void) {
            let r = NSStackView(); r.orientation = .horizontal; r.spacing = 10
            let l = NSTextField(labelWithString: label)
            l.lineBreakMode = .byTruncatingTail
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let i = NSTextField(labelWithString: info)
            i.textColor = .secondaryLabelColor; i.font = .systemFont(ofSize: 11)
            let b = NSButton(title: "Remove", target: nil, action: nil)
            b.bezelStyle = .rounded; b.controlSize = .small
            let t = BlockTarget(remove)
            b.target = t; b.action = #selector(BlockTarget.fire)
            objc_setAssociatedObject(b, "t", t, .OBJC_ASSOCIATION_RETAIN)
            r.addArrangedSubview(l); r.addArrangedSubview(i); r.addArrangedSubview(b)
            stack.addArrangedSubview(r)
        }
        func matchText(_ n: Int) -> String { n == 0 ? "no open window" : (n == 1 ? "affects 1 open window" : "affects \(n) open windows") }
        func change(_ f: @escaping (inout PreviewRules) -> Void) { var r = c.rules; f(&r); c.setRules(r); reload() }

        let sessionOnly = rules.sessionWindows.filter { $0.value.exactKey == nil }
        if !rules.windows.isEmpty || !sessionOnly.isEmpty {
            section("Window", "One window only. Remembered by profile and full title; it follows the window while it is open.")
            for (k, label) in rules.windows.sorted(by: { $0.value < $1.value }) {
                row(label, matchText(rules.matches(.window, key: k, in: open))) { change { PreviewKeys.removeRule(.window, key: k, from: &$0) } }
            }
            for (id, sr) in sessionOnly.sorted(by: { $0.value.label < $1.value.label }) {
                row(sr.label, "this session only (another window has the same title)") { change { $0.sessionWindows[id] = nil } }
            }
        }
        if !rules.sites.isEmpty {
            section("Site", "Every window of a profile whose title ends with the same site name.")
            for (k, label) in rules.sites.sorted(by: { $0.value < $1.value }) {
                let old = rules.legacy.contains(k) ? " · Created by an older version" : ""
                row(label, matchText(rules.matches(.site, key: k, in: open)) + old) { change { PreviewKeys.removeRule(.site, key: k, from: &$0) } }
            }
        }
        if !rules.profiles.isEmpty {
            section("Profile", "Every window of the profile.")
            for (k, label) in rules.profiles.sorted(by: { $0.value < $1.value }) {
                row(label, matchText(rules.matches(.profile, key: k, in: open))) { change { PreviewKeys.removeRule(.profile, key: k, from: &$0) } }
            }
        }
        if !rules.apps.isEmpty {
            section("App", "Every window of the Chrome app.")
            for (k, label) in rules.apps.sorted(by: { $0.value < $1.value }) {
                row(label, matchText(rules.matches(.app, key: k, in: open))) { change { PreviewKeys.removeRule(.app, key: k, from: &$0) } }
            }
        }
    }

    @objc private func showAll() { controller?.setRules(PreviewRules()); reload() }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }
