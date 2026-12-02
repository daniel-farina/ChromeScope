import AppKit

/// Offscreen rendering with mock data (used for README screenshots and visual checks).
/// Nothing is shown on screen and no real window, title or preview is involved.
final class Wallpaper: NSView {
    let dark: Bool
    init(frame: NSRect, dark: Bool) { self.dark = dark; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) {
        let g = NSGradient(colors: dark ? [NSColor(srgbRed: 0.12, green: 0.15, blue: 0.2, alpha: 1), NSColor(srgbRed: 0.2, green: 0.17, blue: 0.22, alpha: 1)]
                                         : [NSColor(srgbRed: 0.72, green: 0.78, blue: 0.84, alpha: 1), NSColor(srgbRed: 0.86, green: 0.8, blue: 0.78, alpha: 1)])!
        g.draw(in: bounds, angle: -30)
        NSColor.black.withAlphaComponent(dark ? 0.28 : 0.2).setFill(); bounds.fill()
    }
}

final class FlatBG: NSView {
    let dark: Bool
    init(frame: NSRect, dark: Bool) { self.dark = dark; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ r: NSRect) { (dark ? NSColor(white: 0.145, alpha: 1) : NSColor(white: 0.95, alpha: 1)).setFill(); bounds.fill() }
}

enum MockTabs {
    static let pages: [(String, String)] = [
        ("Quarterly planning", "docs.example.com"), ("Inbox (12)", "mail.example.com"), ("Release board · Sprint 42", "board.example.com"),
        ("Swift concurrency patterns", "blog.example.org"), ("Weather in Lisbon", "weather.example.net"), ("Flights to Porto", "flights.example.com"),
        ("Attention is all you need", "papers.example.org"), ("Notes on diffusion models", "notes.example.org"), ("Pull request #218", "code.example.com"),
        ("Design system tokens", "design.example.com"), ("Team calendar", "calendar.example.com"), ("Reading list", "read.example.net"),
        ("Invoice March", "billing.example.com"), ("Map: old town", "maps.example.net"), ("Recipe: lentil soup", "food.example.org"),
    ]

    static func infos(for items: [WindowItem]) -> [UInt32: [TabInfo]] {
        var out: [UInt32: [TabInfo]] = [:]
        for w in items where w.kind == .browser {
            guard let n = w.tabCount else { continue }
            out[w.id] = (0..<n).map { i in
                let p = pages[(Int(w.id) + i * 3) % pages.count]
                var t = TabInfo(windowID: w.id, index: i, title: p.0, memoryMB: Double(((Int(w.id) * 31 + i * 57) % 900) + 40), active: i == 0, url: "https://\(p.1)/p\(i)")
                t.memoryHigh = (t.memoryMB ?? 0) > 700
                t.audible = (Int(w.id) + i) % 11 == 0
                t.pinned = i == 1 && w.id % 2 == 0
                if (Int(w.id) + i) % 13 == 0 { t.memoryMB = nil }
                return t
            }
        }
        return out
    }

    static let identities: [Int32: ProcIdentity] = [
        611: ProcIdentity(pid: 611, name: "Quarterly planning", kind: "Tab", profile: "Work", windowTitle: "Quarterly planning - Google Docs", tabTitle: "Quarterly planning", windowID: 1, tabKey: "1#0", confidence: .matched, reason: "from Chrome's Task Manager (process id)"),
        612: ProcIdentity(pid: 612, name: "Weather in Lisbon", kind: "Tab", profile: "Personal", windowTitle: "Swift concurrency patterns", tabTitle: "Weather in Lisbon", windowID: 2, tabKey: "2#1", confidence: .matched, reason: "from Chrome's Task Manager (process id)"),
        613: ProcIdentity(pid: 613, name: "Attention is all you need", kind: "Tab", profile: "Research", windowTitle: "Attention is all you need - arXiv", tabTitle: "Attention is all you need", windowID: 3, tabKey: "3#0", confidence: .probable, reason: "footprint 640 MB is the only one near Chrome's figure of 636 MB for this tab"),
        614: ProcIdentity(pid: 614, name: "Reading list", kind: "Tab", tabTitle: "Reading list", confidence: .ambiguous, reason: "2 tabs share this title (profiles: Personal, Work)"),
        640: ProcIdentity(pid: 640, name: "Ad Blocker", kind: "Extension", confidence: .matched, reason: "from Chrome's Task Manager (process id)"),
    ]

    static func links(kind: LinkKind) -> [LinkRow] {
        let now = Date()
        let names = [("Work", "Profile 1"), ("Personal", "Default"), ("Research", "Profile 2")]
        let pages: [(String, String)] = [("Quarterly planning - Docs", "https://docs.example.com/d/plan"), ("Inbox (12) - Mail", "https://mail.example.com/inbox"), ("Release board", "https://board.example.com/42"),
            ("Swift concurrency patterns", "https://blog.example.org/swift"), ("Weather in Lisbon", "https://weather.example.net/lisbon"), ("Attention is all you need", "https://papers.example.org/1706"),
            ("Pull request #218", "https://code.example.com/pr/218"), ("Flights to Porto", "https://flights.example.com/opo"), ("Team calendar", "https://calendar.example.com/week"),
            ("Design system tokens", "https://design.example.com/tokens"), ("Reading list", "https://read.example.net/list"), ("Invoice March", "https://billing.example.com/inv/3"),
            ("Recipe: lentil soup", "https://food.example.org/lentil"), ("Map: old town", "https://maps.example.net/old-town"), ("Notes on diffusion models", "https://notes.example.org/diffusion")]
        return pages.enumerated().map { i, p in
            let n = names[i % 3]
            return LinkRow(title: p.0, url: p.1, profileDir: n.1, profileName: n.0, date: now.addingTimeInterval(-Double(i * i * 600 + 120)),
                           count: kind == .visited ? 480 - i * 31 : nil, seconds: kind == .visited ? Double(9000 - i * 480) : nil)
        }
    }

    static let procs: [ProcInfo] = [
        ProcInfo(pid: 501, kind: .browser, footprintMB: 980, app: "Google Chrome"), ProcInfo(pid: 520, kind: .gpu, footprintMB: 2700, app: "Google Chrome"),
        ProcInfo(pid: 611, kind: .renderer, footprintMB: 1310, app: "Google Chrome", clientID: "14"), ProcInfo(pid: 612, kind: .renderer, footprintMB: 910, app: "Google Chrome", clientID: "27"),
        ProcInfo(pid: 613, kind: .renderer, footprintMB: 640, app: "Google Chrome", clientID: "31"), ProcInfo(pid: 614, kind: .renderer, footprintMB: 422, app: "Google Chrome", clientID: "33"),
        ProcInfo(pid: 615, kind: .renderer, footprintMB: 180, app: "Google Chrome", clientID: "41"), ProcInfo(pid: 640, kind: .extensionRenderer, footprintMB: 330, app: "Google Chrome"),
        ProcInfo(pid: 641, kind: .extensionRenderer, footprintMB: 120, app: "Google Chrome"), ProcInfo(pid: 700, kind: .utility("Network service"), footprintMB: 96, app: "Google Chrome"),
        ProcInfo(pid: 701, kind: .utility("Audio service"), footprintMB: 38, app: "Google Chrome"), ProcInfo(pid: 702, kind: .utility("Storage service"), footprintMB: 64, app: "Google Chrome"),
    ]
}

enum Render {
    static let profiles = [
        ProfileInfo(dir: "Default", name: "Personal", colorARGB: 0xFF3B6FA0, order: 0),
        ProfileInfo(dir: "Profile 1", name: "Work", colorARGB: 0xFF4E8A6B, order: 1),
        ProfileInfo(dir: "Profile 2", name: "Research", colorARGB: 0xFF8B6BA8, order: 2),
        ProfileInfo(dir: "Profile 3", name: "Side Project", colorARGB: 0xFFC08A4A, order: 3),
    ]

    static let appIcons: [String: String] = ["mock.calendar": "/System/Applications/Calendar.app", "mock.music": "/System/Applications/Music.app",
                                             "mock.notes": "/System/Applications/Notes.app"]
    static let extraProfiles = ["Family", "Travel", "Studio", "Clients", "Archive", "Testing", "Photos", "Reading"]

    static func mockItems(many: Bool = false, count: Int? = nil) -> [WindowItem] {
        var id: UInt32 = 100, z = 0
        func appWin(_ title: String, _ app: String, _ bid: String) -> WindowItem {
            id += 1; z += 1
            return WindowItem(id: id, pid: 1, browserID: "com.google.Chrome", kind: .app, appName: app, rawTitle: title, pageTitle: title.isEmpty ? app : title,
                              profileDir: nil, profileLabel: nil, minimized: false, onScreen: true, zIndex: z, tabCount: nil,
                              frame: CGRect(x: 0, y: 0, width: 1000, height: 700), ownerBundleID: bid)
        }
        func w(_ title: String, _ dir: String?, label: String? = nil, kind: WindowKind = .browser, app: String = "Google Chrome",
               tabs: Int? = nil, mini: Bool = false, on: Bool = true) -> WindowItem {
            id += 1; z += 1
            var item = WindowItem(id: id, pid: 1, browserID: "com.google.Chrome", kind: kind, appName: app, rawTitle: title, pageTitle: title,
                              profileDir: dir, profileLabel: label, minimized: mini, onScreen: on, zIndex: z, tabCount: tabs,
                              frame: CGRect(x: 0, y: 0, width: 1400, height: 900), ownerBundleID: "com.google.Chrome")
            if let t = tabs, kind == .browser { item.memoryMB = Double(t) * 96 + Double(id % 7) * 40; item.memoryComplete = id % 5 != 0 }
            return item
        }
        var items: [WindowItem] = [
            w("Quarterly planning - Google Docs", "Profile 1", tabs: 7),
            w("Inbox (12) - Mail", "Profile 1", tabs: 3),
            w("Sent - Mail", "Profile 1", tabs: 2),
            w("Release board · Sprint 42", "Profile 1", tabs: 5, on: false),
            w("Swift concurrency patterns - Blog", "Default", tabs: 12),
            w("Weather in Lisbon this week", "Default", tabs: 2),
            w("Flights to Porto - compare", "Default", tabs: 4, mini: true),
            w("Attention is all you need - arXiv", "Profile 2", tabs: 9),
            w("Notes on diffusion models", "Profile 2", tabs: 6, on: false),
            w("Pull request #218 · landing page", "Profile 3", tabs: 8),
            w("localhost:5173", "Profile 3", tabs: 1),
            w("Incognito page", nil, label: "Incognito", tabs: 2),
            appWin("Team calendar", "Calendar", "mock.calendar"),
            appWin("Library", "Music", "mock.music"),
            appWin("", "Notes", "mock.notes"),
        ]
        if many { for i in 0..<40 { items.append(w("Reference page \(i + 1) - Wiki", profiles[i % 4].dir, tabs: i % 5 + 1)) } }
        if let c = count { items = Array(items.prefix(c)) }
        return items
    }

    /// A synthetic page: tab strip, toolbar, some content blocks in a muted colour.
    static func fakePreview(seed: Int, dark: Bool) -> NSImage {
        let size = NSSize(width: 504, height: 315)
        return NSImage(size: size, flipped: true) { r in
            let hue = CGFloat((seed * 37) % 100) / 100
            let bg = dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.97, alpha: 1)
            bg.setFill(); r.fill()
            NSColor(white: dark ? 0.1 : 0.88, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: r.width, height: 30).fill()
            NSColor(white: dark ? 0.22 : 1, alpha: 1).setFill(); NSBezierPath(roundedRect: NSRect(x: 8, y: 6, width: 120, height: 24), xRadius: 6, yRadius: 6).fill()
            NSColor(white: dark ? 0.2 : 0.95, alpha: 1).setFill(); NSRect(x: 0, y: 30, width: r.width, height: 26).fill()
            NSColor(white: dark ? 0.3 : 0.86, alpha: 1).setFill(); NSBezierPath(roundedRect: NSRect(x: 70, y: 35, width: 240, height: 16), xRadius: 8, yRadius: 8).fill()
            let accent = NSColor(hue: hue, saturation: 0.28, brightness: dark ? 0.55 : 0.78, alpha: 1)
            accent.setFill(); NSRect(x: 0, y: 56, width: r.width, height: 70).fill()
            let line = NSColor(white: dark ? 0.35 : 0.8, alpha: 1)
            line.setFill()
            for i in 0..<6 { NSBezierPath(roundedRect: NSRect(x: 28, y: 146 + CGFloat(i) * 24, width: CGFloat(300 - (i * 37 + seed * 11) % 120), height: 10), xRadius: 5, yRadius: 5).fill() }
            accent.withAlphaComponent(0.6).setFill(); NSBezierPath(roundedRect: NSRect(x: 360, y: 146, width: 120, height: 110), xRadius: 8, yRadius: 8).fill()
            return true
        }
    }

    static func mockRules(_ items: [WindowItem]) -> PreviewRules {
        var r = PreviewRules()
        if let w = items.first(where: { $0.pageTitle.hasPrefix("Weather") }) { PreviewKeys.apply(.hideWindow, to: &r, window: w, profileName: "Personal", open: items) }
        if let w = items.first(where: { $0.appName == "Notes" }) { PreviewKeys.apply(.hideApp, to: &r, window: w, profileName: nil, open: items) }
        if let w = items.first(where: { $0.profileDir == "Profile 3" }) { PreviewKeys.apply(.hideProfile, to: &r, window: w, profileName: "Side Project", open: items) }
        r.sync(items)
        return r
    }

    static func panelImage(dark: Bool, many: Bool = false, items: [WindowItem]? = nil, banner: PanelBanner = .none, query: String = "",
                           size: NSSize = NSSize(width: 1512, height: 982), selectIndex: Int = 1, withPreviews: Bool = true,
                           count: Int? = nil, chipCount: Int = 4, hideSome: Bool = true, axMissing: Bool = false,
                           previewSize: PreviewSize = .l, mode: PanelSize = .full,
                           panelMode: PanelMode = .windows, scope: UInt32? = nil, tabStyle: TabStyle = .list, tabSort: TabSort = .memory,
                           confirm: ConfirmPlan? = nil, toast: String? = nil, noMemory: Bool = false, rulesOverride: ((_ items: [WindowItem]) -> PreviewRules)? = nil, gaps: Bool = false, source: String = "from Accessibility", procIdentified: Bool = true, procGroup: String = "profile", visitedActivity: Bool = false) -> NSImage {
        let host = NSView(frame: NSRect(origin: .zero, size: size))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let view = PanelView(frame: host.bounds)
        view.solidBackground = true
        view.usable = NSRect(x: 0, y: 0, width: size.width, height: size.height - 38)     // below the menu bar
        view.sizeMode = mode
        view.previewSize = previewSize
        host.addSubview(Wallpaper(frame: host.bounds, dark: dark))
        host.addSubview(view)
        var its = items ?? mockItems(many: many, count: count)
        if gaps {
            // two windows nobody can read (another Space), as in the coverage report
            for i in its.indices where its[i].pageTitle.hasPrefix("Notes on diffusion") || its[i].pageTitle.hasPrefix("Release board") {
                its[i].tabCount = nil; its[i].memoryMB = nil; its[i].tabsUnreadable = true
            }
        }
        let groups = Grouping.group(its, profiles: ["com.google.Chrome": profiles], axMissing: axMissing)
        if withPreviews { for it in its where it.kind == .browser || it.id % 2 == 0 { view.setPreview(fakePreview(seed: Int(it.id), dark: dark), for: it.id) } }
        view.grid.iconProvider = { appIcons[$0.ownerBundleID].map { NSWorkspace.shared.icon(forFile: $0) } }
        view.setRules(rulesOverride.map { $0(its) } ?? (hideSome ? mockRules(its) : PreviewRules()))
        // chips: some usage, one pinned
        let all = profiles + extraProfiles.enumerated().map { ProfileInfo(dir: "X\($0.offset)", name: $0.element, colorARGB: Palette.fallback[$0.offset % 4], order: 10 + $0.offset) }
        var usage = UsageData()
        let now = Date().timeIntervalSince1970
        for (k, n) in [("Profile 2", 5), ("Default", 3), ("Profile 3", 1)] { for _ in 0..<n { Usage.bump(&usage, key: "mock/\(k)", now: now) } }
        usage.pinned = ["mock/Profile 1"]
        let ordered = Usage.ordered(Array(all.prefix(chipCount)), browserID: "mock", data: usage, now: now)
        view.setChips(ordered.map { ChipModel(dir: $0.dir, name: $0.name, colorARGB: $0.colorARGB, initial: $0.initial, pinned: usage.pinned.contains("mock/\($0.dir)")) })
        view.setData(groups: groups, chromeRunning: true, banner: banner)
        var infos = MockTabs.infos(for: its)
        let pname = { (w: WindowItem) -> String in profiles.first { $0.dir == w.profileDir }?.name ?? w.profileLabel ?? "Other" }
        var statuses: [UInt32: CoverageStatus] = [:]
        for w in its where w.kind == .browser { statuses[w.id] = infos[w.id].map { .readable($0.count, .accessibility) } ?? .unreadable(TabMerge.otherSpace) }
        let cov = TabMerge.coverage(windows: its, status: statuses, profileName: pname, helperConnected: false)
        for (id, t) in TabMerge.noteTabs(for: cov.unreadable) { infos[id] = [t] }
        view.setTabEntries(TabLogic.entries(windows: its.filter { infos[$0.id] != nil }, tabs: infos, profileName: pname))
        view.setCoverage(gaps ? cov.text : "", gaps: gaps && cov.hasGaps, source: source)
        view.hasTabURLs = true
        if noMemory { view.setProcs([]); view.setMemorySummary(nil) } else {
            view.setProcs(MockTabs.procs)
            view.setRenderPref("procGroup", procGroup)
            view.setProcIdentities(procIdentified ? MockTabs.identities : [:], info: procIdentified ? "Task Manager read 42 s ago" : "not identified yet", stale: false, colors: Dictionary(uniqueKeysWithValues: profiles.map { ($0.name, $0.colorARGB) }))
            let t = ProcessClassifier.totals(MockTabs.procs)
            view.setMemorySummary("Chrome \(TabLogic.formatMB(t.total))  ·  " + t.byBucket.prefix(4).map { "\($0.0) \(TabLogic.formatMB($0.1))" }.joined(separator: "  ·  "))
        }
        view.setRenderPref("tabStyle", tabStyle.rawValue); view.setRenderPref("tabSort", tabSort.rawValue)
        if panelMode != .windows { view.setMode(panelMode, scope: scope) }
        if panelMode.isLinks {
            let k: LinkKind = panelMode == .closed ? .closed : (panelMode == .visited ? .visited : .history)
            view.linkProfiles = [("Profile 1", "Work"), ("Default", "Personal"), ("Profile 2", "Research")]
            if panelMode == .visited { view.setRenderPref("visitedMode", visitedActivity ? "activity" : "count") }
            view.setLinks(MockTabs.links(kind: k), empty: "", pageText: "Page 1", older: true, newer: false, colors: Dictionary(uniqueKeysWithValues: profiles.map { ($0.name, $0.colorARGB) }))
        }
        if let c = confirm { view.showConfirm(c) {} }
        if let t = toast { view.showToast(t) }
        if !query.isEmpty { view.setQuery(query) }
        view.select(selectIndex, scroll: false)
        view.layoutSubtreeIfNeeded()
        host.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        let out = NSImage(size: size)
        out.addRepresentation(rep)
        return out
    }

    static func png(_ img: NSImage, to path: String) {
        guard let t = img.tiffRepresentation, let r = NSBitmapImageRep(data: t), let d = r.representation(using: .png, properties: [:]) else { return }
        try? d.write(to: URL(fileURLWithPath: path))
    }

    /// The status item icon at 8x on light and dark menu bar backgrounds, colour and monochrome.
    static func iconSheet() -> NSImage {
        let scale: CGFloat = 8
        let size = NSSize(width: 20 * scale * 4 + 100, height: 18 * scale + 40)
        let img = NSImage(size: size)
        img.lockFocus()
        var x: CGFloat = 20
        for (dark, colour) in [(false, true), (true, true), (false, false), (true, false)] {
            let bg = dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.92, alpha: 1)
            bg.setFill(); NSRect(x: x - 10, y: 10, width: 20 * scale + 20, height: 18 * scale + 20).fill()
            let t = NSAffineTransform(); t.translateX(by: x, yBy: 20); t.scale(by: scale); t.concat()
            NSGraphicsContext.saveGraphicsState()
            if !colour { (dark ? NSColor.white : NSColor.black).setFill() }
            IconRenderer.draw(in: NSRect(x: 0, y: 0, width: 20, height: 18), colors: profiles.map(\.colorARGB), colour: colour, dark: dark)
            NSGraphicsContext.restoreGraphicsState()
            t.invert(); t.concat()
            x += 20 * scale + 20
        }
        img.unlockFocus()
        return img
    }

    static func onboardingImage(_ snap: PermSnapshot, _ st: OnboardingState, now: Double = 100, dark: Bool = true) -> NSImage {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: OnboardingView.width, height: 900))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let v = OnboardingView()
        host.addSubview(v)
        v.vm = Onboarding.viewModel(snap, st, now: now, canRestart: true)
        host.frame.size.height = v.idealHeight
        v.layoutSubtreeIfNeeded()
        host.addSubview(FlatBG(frame: host.bounds, dark: dark), positioned: .below, relativeTo: nil)
        host.layoutSubtreeIfNeeded()
        for s in v.subviews { s.needsLayout = true; s.layoutSubtreeIfNeeded() }
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        let out = NSImage(size: host.bounds.size); out.addRepresentation(rep)
        return out
    }

    static func renderOnboarding(_ dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var st = OnboardingState()
        var s = PermSnapshot()
        png(onboardingImage(s, st), to: dir + "/onboarding-1-accessibility.png")
        st.requested["accessibility"] = 0
        png(onboardingImage(s, st, now: 30), to: dir + "/onboarding-2-accessibility-stuck.png")
        s.accessibility = true
        st.requested["screenRecording"] = 90
        png(onboardingImage(s, st, now: 100), to: dir + "/onboarding-3-screen-recording.png")
        png(onboardingImage(s, st, now: 140, dark: false), to: dir + "/onboarding-4-restart.png")
        s.screenRecording = true
        png(onboardingImage(s, st, now: 150), to: dir + "/onboarding-5-extras.png")
        var rdSnap = s; rdSnap.remoteDebugging = .noPortFile
        png(onboardingImage(rdSnap, st, now: 150), to: dir + "/onboarding-7-remote-debugging.png")
        rdSnap.remoteDebugging = .ready
        png(onboardingImage(rdSnap, st, now: 150), to: dir + "/onboarding-8-remote-debugging-ready.png")
        rdSnap.remoteDebugging = .connected(tabs: 52, profiles: 3)
        png(onboardingImage(rdSnap, st, now: 150), to: dir + "/onboarding-9-remote-debugging-connected.png")
        st.extrasSeen = true
        s.launchAtLogin = true
        png(onboardingImage(s, st, now: 150), to: dir + "/onboarding-6-all-set.png")
    }

    static func run(dir: String) {
        renderOnboarding(dir)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let hd = NSSize(width: 1512, height: 982), big = NSSize(width: 1728, height: 1117)
        png(panelImage(dark: true, size: hd, count: 13), to: dir + "/panel-dark.png")
        png(panelImage(dark: false, size: hd, count: 13, chipCount: 12), to: dir + "/panel-light.png")
        png(panelImage(dark: true, size: big, count: 6, chipCount: 8), to: dir + "/panel-few-big.png")
        png(panelImage(dark: true, size: big, count: 13, chipCount: 12), to: dir + "/panel-big.png")
        png(panelImage(dark: true, many: true, size: hd, selectIndex: 7, chipCount: 12), to: dir + "/panel-many.png")
        png(panelImage(dark: true, query: "work", size: hd, count: 13), to: dir + "/panel-filter.png")
        png(panelImage(dark: true, banner: .accessibility, size: hd, count: 13, axMissing: true), to: dir + "/panel-accessibility.png")
        png(panelImage(dark: true, banner: .screenRecording, size: hd, withPreviews: false, count: 13), to: dir + "/panel-no-permission.png")
        png(panelImage(dark: true, items: Array(mockItems().suffix(4)), size: hd, chipCount: 4), to: dir + "/panel-apps.png")
        png(panelImage(dark: true, size: hd, count: 13, previewSize: .m, mode: .compact), to: dir + "/panel-compact.png")
        png(panelImage(dark: true, items: [], size: NSSize(width: 1100, height: 700)), to: dir + "/panel-empty.png")
        let mock = mockItems(count: 13)
        let firstWin = mock.first { $0.profileDir == "Profile 1" }!.id
        png(panelImage(dark: true, size: hd, count: 13, chipCount: 4, hideSome: false), to: dir + "/panel-dark.png")
        png(panelImage(dark: true, size: hd, count: 13, hideSome: false, panelMode: .tabs, scope: firstWin), to: dir + "/tabs-window-list.png")
        png(panelImage(dark: true, size: hd, count: 13, hideSome: false, panelMode: .tabs, scope: firstWin, tabStyle: .gallery), to: dir + "/tabs-window-gallery.png")
        png(panelImage(dark: true, size: hd, count: 13, hideSome: false, panelMode: .tabs), to: dir + "/tabs-all-list.png")
        png(panelImage(dark: false, size: hd, count: 13, hideSome: false, panelMode: .tabs, tabStyle: .gallery), to: dir + "/tabs-all-gallery.png")
        png(panelImage(dark: true, size: hd, count: 13, hideSome: false, panelMode: .processes), to: dir + "/processes.png")
        png(panelImage(dark: true, size: hd, count: 13, hideSome: false, panelMode: .processes, procIdentified: false, procGroup: "none"), to: dir + "/processes-unidentified.png")
        png(panelImage(dark: false, size: hd, count: 13, hideSome: false, panelMode: .processes, procGroup: "type"), to: dir + "/processes-by-type.png")
        png(panelImage(dark: true, size: hd, count: 13, hideSome: false, panelMode: .processes, noMemory: true), to: dir + "/memory-unavailable.png")
        png(panelImage(dark: true, size: hd, count: 13, hideSome: false, panelMode: .tabs, confirm: Confirm.tabs(count: 7, windows: 3)), to: dir + "/confirm-sheet.png")
        png(panelImage(dark: true, size: hd, count: 13, hideSome: false, panelMode: .tabs, scope: firstWin, toast: "Closed “Quarterly planning”"), to: dir + "/undo-toast.png")
        png(panelImage(dark: true, size: hd, count: 13, hideSome: false, confirm: Confirm.quit(browser: "Google Chrome", windows: 13, tabs: 86)), to: dir + "/confirm-quit.png")
        // hide-one-window fix: before (emulating the old default, a site-wide rule) and after (this window only)
        func inboxRules(_ action: PreviewAction) -> (([WindowItem]) -> PreviewRules) {
            { items in
                var r = PreviewRules()
                if let w = items.first(where: { $0.pageTitle.hasPrefix("Inbox") }) { PreviewKeys.apply(action, to: &r, window: w, profileName: "Work", open: items) }
                r.sync(items)
                return r
            }
        }
        png(panelImage(dark: true, size: hd, count: 14, hideSome: false, rulesOverride: inboxRules(.hideSite)), to: dir + "/hide-before-old-default.png")
        png(panelImage(dark: true, size: hd, count: 14, hideSome: false, rulesOverride: inboxRules(.hideWindow)), to: dir + "/hide-after-one-window.png")
        png(panelImage(dark: true, size: hd, count: 14, hideSome: false, panelMode: .tabs, gaps: true, source: "from Accessibility"), to: dir + "/tabs-coverage-gaps.png")
        png(panelImage(dark: true, size: hd, count: 14, hideSome: false, panelMode: .tabs, scope: mockItems(count: 14).first { $0.pageTitle.hasPrefix("Release board") }!.id, gaps: true), to: dir + "/tabs-unreadable-window.png")
        png(panelImage(dark: true, size: hd, count: 14, hideSome: false, gaps: true), to: dir + "/windows-tabs-unknown.png")
        png(panelImage(dark: true, size: hd, count: 14, hideSome: false, panelMode: .tabs, source: "from remote debugging + Accessibility"), to: dir + "/tabs-remote-debugging.png")
        png(panelImage(dark: true, banner: .remoteDebugging, size: hd, count: 14, hideSome: false), to: dir + "/panel-remote-debugging.png")
        png(panelImage(dark: true, size: hd, count: 13, hideSome: false, panelMode: .closed), to: dir + "/closed.png")
        png(panelImage(dark: true, size: hd, count: 13, hideSome: false, panelMode: .visited), to: dir + "/most-visited.png")
        png(panelImage(dark: false, size: hd, count: 13, hideSome: false, panelMode: .visited, visitedActivity: true), to: dir + "/most-visited-activity.png")
        png(panelImage(dark: true, size: hd, count: 13, hideSome: false, panelMode: .history), to: dir + "/history.png")
        png(iconSheet(), to: dir + "/icon.png")
        print("rendered to \(dir)")
    }
}
