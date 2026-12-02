import AppKit

/// Developer commands. None of them raise, click or activate anything.
enum CLI {
    static let help = """
    \(Config.appName) - Chrome windows in the menu bar, grouped by profile.

    Usage: \(Config.appName) [option]
      (no option)        run as a menu bar app
      --list [--titles]  print what the panel would list (counts per profile; titles only with --titles)
      --previews         also try to capture a preview of every window and report success counts
      --tabs             read-only: tab counts and memory figures per profile, process totals (no titles)
      --debug-session [--titles] [title ...]
                         per-profile session data counts and, for the unresolved windows (or the titles given),
                         the matching candidates. Prints window titles only with --titles or when you pass them.
      --permissions      functional probe of every permission (Full Disk Access, Accessibility, Screen Recording, Automation, login item)
      --render DIR       render the panel with mock data to PNG files in DIR (offscreen)
      --help             this text
    """

    static func debugSession(titles: [String], showTitles: Bool) {
        let src = WindowSource.shared
        let s = src.snapshot()
        let def = BrowserDef.all[0]
        let profs = s.profiles[def.bundleID] ?? []
        let reader = SessionReader()
        let r = reader.read(profiles: profs, def: def, force: true)
        func pn(_ d: String) -> String { profs.first { $0.dir == d }?.name ?? d }
        print("Profiles in Local State: \(profs.count)   with session data: \(r.live.count)   session files open in Chrome (lsof): \(r.openFiles)   profiles loaded in this Chrome: \(r.loaded.sorted().map(pn))")
        for p in profs {
            guard let l = r.live[p.dir] else { print("  \(p.name) (\(p.dir)): no session files"); continue }
            let o = r.older[p.dir]
            print("  \(p.name) (\(p.dir)): files \(r.files[p.dir] ?? []) -> \(l.entryCount) tabs, \(l.tabCount) with a title, \(l.titles.count) distinct current titles; older files: \(o?.anyTitles.count ?? 0) titles")
        }
        var wins: [(String, String)] = titles.map { ("(given)", $0) }
        if wins.isEmpty { wins = s.windows.filter { $0.kind == .browser && $0.profileDir == nil && $0.profileLabel == nil }.map { ("window \($0.id)", $0.pageTitle) } }
        print("Unresolved or requested titles: \(wins.count)")
        for (label, t) in wins {
            let d = SessionMatch.detailed(windowTitle: t, sessions: SessionMatch.restrict(r.live, to: r.loaded), older: SessionMatch.restrict(r.older, to: r.loaded))
            func names(_ ds: [String]) -> String { ds.map { dir in profs.first { $0.dir == dir }?.name ?? dir }.joined(separator: ", ") }
            var line = "  \(label)" + (showTitles || label == "(given)" ? " “\(t)”" : "") + ": "
            switch d.result {
            case .profile(let dir): line += "profile \(names([dir])) (evidence level \(d.tier))"
            case .ambiguous(let ds): line += "ambiguous: \(names(ds)) (evidence level \(d.tier))"
            case .none(let why): line += "not identified: \(why)"
            }
            print(line)
        }
        exit(0)
    }

    static func permissions() {
        func line(_ name: String, _ r: Probes.Result) { print("  \(r.ok ? "OK  " : "FAIL") \(name): \(r.detail)") }
        print("Process: \(Bundle.main.bundlePath)  pid \(getpid())  parent pid \(getppid())")
        print("Note: a terminal-run result describes the TERMINAL's access (it is the responsible process); the installed app's own result is in its state dump (kill -USR1 <pid>, then ~/Library/Application Support/ChromeScope/state-dump.txt).")
        line("Full Disk Access (reads Chrome's Local State, lists its folder)", Probes.fullDiskAccess())
        line("Accessibility (reads an attribute of Chrome)", Probes.accessibility())
        var sr = Probes.Result(ok: false, detail: "no result within 10 s")
        var finished = false
        Probes.capture { sr = $0; finished = true }
        let deadline = Date().addingTimeInterval(10)
        while !finished && Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        line("Screen Recording (captures a window)", sr)
        line("Automation of Chrome", Probes.automation())
        line("Launch at login", Probes.loginItem())
        for (k, v) in Probes.notRequired.sorted(by: { $0.key < $1.key }) { print("  n/a  \(k): \(v)") }
        exit(0)
    }

    static func tabs() {
        let src = WindowSource.shared
        let s = src.snapshot()
        var ax: [UInt32: AXRead] = [:]
        var tabsPerProfile: [String: (windows: Int, tabs: Int, withMem: Int)] = [:]
        for w in s.windows where w.kind == .browser {
            guard let el = s.axWindows[w.id] else { ax[w.id] = .notVisible; continue }
            let r = TabSource.read(window: el, windowID: w.id)
            guard let wt = r.tabs else { ax[w.id] = .noTabStrip(r.hasToolbar ? "tab strip not exposed" : "popup or app-style window"); continue }
            ax[w.id] = .tabs(wt.tabs.map(\.info))
            let name = s.profiles[w.browserID]?.first { $0.dir == w.profileDir }?.name ?? "(unidentified)"
            var e = tabsPerProfile[name] ?? (0, 0, 0)
            e.windows += 1; e.tabs += wt.tabs.count; e.withMem += wt.tabs.filter { $0.info.memoryMB != nil }.count
            tabsPerProfile[name] = e
        }
        let m = TabMerge.merge(ax: ax, windows: s.windows, ext: [])
        let browser = s.windows.filter { $0.kind == .browser }
        print("Chrome windows known: \(browser.count)  (AX trusted: \(s.accessibility))")
        print("  with a tab list: \(m.status.values.filter { $0.tabCount != nil }.count)   no tab strip by design: \(m.status.values.filter { if case .noTabStrip = $0 { return true }; return false }.count)   not readable: \(m.status.values.filter { if case .unreadable = $0 { return true }; return false }.count)")
        print("  in AX windows: \(s.axWindows.count)   profile resolved: \(browser.filter { $0.profileDir != nil || $0.profileLabel != nil }.count) of \(browser.count)")
        for (k, v) in tabsPerProfile.sorted(by: { $0.key < $1.key }) { print("  \(k): \(v.windows) windows, \(v.tabs) tabs, \(v.withMem) with a memory figure") }
        let cov = TabMerge.coverage(windows: s.windows, status: m.status, profileName: { w in s.profiles[w.browserID]?.first { $0.dir == w.profileDir }?.name ?? w.profileLabel ?? "Other windows" }, helperConnected: false)
        print("  coverage: " + cov.text.replacingOccurrences(of: "\n", with: " "))
        let procs = ProcessProbe.list()
        let t = ProcessClassifier.totals(procs)
        var entries: [TabEntry] = []
        for w in browser { for case .tabs(let list)? in [ax[w.id]] { for t in list { entries.append(TabEntry(tab: t, windowTitle: w.pageTitle, profileName: s.profiles[w.browserID]?.first { $0.dir == w.profileDir }?.name ?? "?", browserID: w.browserID, windowZ: w.zIndex)) } } }
        let vals = ProcessIdentifier.fromValues(procs: ProcessProbe.list(), tabs: entries)
        print("Value matching: \(vals.count) of \(ProcessProbe.list().filter { $0.kind == .renderer }.count) renderer processes probably matched to a tab (\(entries.filter { $0.tab.memoryMB != nil }.count) tabs have a Chrome figure)")
        print("Processes: \(procs.count), footprint \(TabLogic.formatMB(t.total)): " + t.byBucket.map { "\($0.0) \(TabLogic.formatMB($0.1))" }.joined(separator: ", "))
        exit(0)
    }

    static func list(titles: Bool, previews: Bool) {
        let src = WindowSource.shared
        let s = src.snapshot()
        print("Screen Recording: \(s.screenRecording ? "granted" : "not granted")   Accessibility: \(s.accessibility ? "granted" : "not granted")")
        print("Chrome family running: \(s.chromeRunning)   windows listed: \(s.windows.count)   screen locked: \(s.screenLocked)" + (s.screenLocked ? "  (Accessibility and capture return nothing while locked)" : ""))
        let groups = Grouping.group(s.windows, profiles: s.profiles)
        for g in groups {
            print("  \(g.title)\(g.subtitle.map { " (\($0))" } ?? ""): \(g.items.count)")
            if titles { for w in g.items { print("      \(w.id)  \(w.pageTitle)\(w.minimized ? " [minimized]" : w.onScreen ? "" : " [other Space]")" + (w.profileRemembered ? "  [remembered]" : "") + (w.profileFromSession ? "  [session\(w.profileMatchWeak ? ", weak" : "")]" : "") + (w.profileNote.map { "  -- \($0)" } ?? "")) } }
        }
        let on = s.windows.filter { $0.onScreen }.count, mini = s.windows.filter { $0.minimized }.count
        print("  on this Space: \(on)   minimized: \(mini)   other Spaces / hidden: \(s.windows.count - on - mini)")
        print("  profiles known from Local State: \(s.profiles.mapValues { $0.count })")
        if previews {
            let sem = DispatchSemaphore(value: 0)
            let t0 = Date()
            var out = PreviewStore.Outcome()
            Task.detached { out = await PreviewStore.shared.refresh(s.windows, target: CGSize(width: 1400, height: 870)) { _, _ in }; sem.signal() }
            sem.wait()
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            let widths = s.windows.compactMap { PreviewStore.shared.pixelWidth(for: $0.id) }
            print("  capture sizes (px wide): \(widths.sorted()) for a card preview of 1400x870 px")
            print("  previews: \(out.ok) captured, \(out.blank) blank, \(out.failed) failed, in \(ms) ms")
            var onOK = 0, onTotal = 0, offOK = 0, offTotal = 0
            for w in s.windows { let ok = PreviewStore.shared.image(for: w.id) != nil; if w.onScreen { onTotal += 1; if ok { onOK += 1 } } else { offTotal += 1; if ok { offOK += 1 } } }
            print("  of those: on this Space \(onOK)/\(onTotal), minimized or other Space \(offOK)/\(offTotal)")
        }
        exit(0)
    }
}
