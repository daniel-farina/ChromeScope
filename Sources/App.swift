import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private let panel = PanelController()
    private let hotKey = HotKey()
    private var profileColours: [UInt32] = []
    private let onboarding = OnboardingController()

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "\(Config.appName).StatusItem"      // set before showing: macOS remembers the position
        item.isVisible = true
        if let b = item.button {
            b.target = self
            b.action = #selector(statusClicked)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            b.setAccessibilityLabel("Chrome windows")
            b.toolTip = "\(Config.appName)  \(Config.hotKeyLabel)"
        }
        if !Permissions.accessibility { item.button?.toolTip = "\(Config.appName): Accessibility not granted yet (open the panel to grant)" }
        profileColours = Self.defaultProfileColours()
        updateIcon()
        panel.onProfileColors = { [weak self] c in
            guard let self, !c.isEmpty, Array(c.prefix(4)) != Array(self.profileColours.prefix(4)) else { return }
            self.profileColours = c; self.updateIcon()
        }
        // Every Space the user visits fills the window->profile cache (event driven, no timers).
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.scheduleCacheFill() }
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.scheduleCacheFill() }
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.scheduleCacheFill() }
        scheduleCacheFill()
        installStateDump()
        panel.onSetup = { [weak self] in self?.onboarding.show() }
        panel.openGate = { [weak self] in
            guard let self else { return true }
            let env = ProcessInfo.processInfo.environment["CHROMESCOPE_ONBOARDING"]
            if env == "skip" { return true }
            let snap = self.onboarding.snapshot()
            if Onboarding.panelNeedsSetup(snap, OnboardingStore.load()) { self.onboarding.show(); return false }   // regression
            return true
        }
        onboarding.onDone = { [weak self] in self?.panel.open() }
        // First run, resume after a restart, or a missing required permission: show setup (unless a test says not to).
        let resumed = onboarding.consumeRestartMarker()
        let mode = ProcessInfo.processInfo.environment["CHROMESCOPE_ONBOARDING"]
        let snap0 = onboarding.snapshot()
        if mode != "skip", mode == "force" || resumed || Onboarding.shouldShowAtLaunch(snap0, OnboardingStore.load()) {
            DispatchQueue.main.async { [weak self] in self?.onboarding.show() }
        }
        if !hotKey.register(keyCode: Config.hotKeyCode, modifiers: Config.hotKeyModifiers, action: { [weak self] in self?.panel.toggle() }) {
            item.button?.toolTip = "\(Config.appName) (hotkey \(Config.hotKeyLabel) is taken by another app)"
        }
    }

    /// Up to four distinct profile colours from Local State, used until real windows tell which profiles are open.
    static func defaultProfileColours() -> [UInt32] {
        let src = WindowSource.shared
        let p = src.profiles(for: BrowserDef.all[0])
        var seen = Set<UInt32>(), out: [UInt32] = []
        for x in p where seen.insert(x.colorARGB).inserted { out.append(x.colorARGB); if out.count == 4 { break } }
        return out
    }

    private var fillWork: DispatchWorkItem?
    private var retryWork: DispatchWorkItem?
    private var retryAttempt = 0

    private func scheduleCacheFill(resetAttempts: Bool = true) {
        panel.invalidateSnapshot()
        fillWork?.cancel()
        if resetAttempts { retryAttempt = 0 }
        let w = DispatchWorkItem { [weak self] in
            DispatchQueue.global(qos: .utility).async {
                let r = WindowSource.shared.fillCache()
                DispatchQueue.main.async { self?.planRetry(unresolved: r.unresolved, locked: r.locked) }
            }
        }
        fillWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }

    /// A slow background pass while windows are still unresolved (stops by itself when all are placed or the screen is locked).
    private func planRetry(unresolved: Int, locked: Bool) {
        retryWork?.cancel(); retryWork = nil
        guard let d = RetryPolicy.nextDelay(unresolved: unresolved, locked: locked, attempt: retryAttempt) else { return }
        retryAttempt += 1
        let w = DispatchWorkItem { [weak self] in self?.scheduleCacheFill(resetAttempts: false) }
        retryWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + d, execute: w)
    }

    // SIGUSR1: write the panel's model and a fresh listing to a file (ids and profile names only, no titles).
    private var dumpSource: DispatchSourceSignal?
    private func installStateDump() {
        signal(SIGUSR1, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        src.setEventHandler { [weak self] in self?.writeStateDump() }
        src.resume()
        dumpSource = src
    }

    private func writeStateDump() {
        let panelWindows = panel.currentWindows
        DispatchQueue.global(qos: .utility).async {
            let fresh = WindowSource.shared.snapshot(probeOtherSpaces: false)
            let profs = fresh.profiles[BrowserDef.all[0].bundleID] ?? []
            func nm(_ w: WindowItem) -> String {
                let p = profs.first { $0.dir == w.profileDir }?.name ?? w.profileLabel ?? "UNRESOLVED"
                return "\(w.id) \(w.kind == .app ? "app" : "chrome") \(p)" + (w.profileRemembered ? " [remembered]" : "") + (w.profileFromSession ? " [session]" : "")
            }
            let ls = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Google/Chrome/Local State")
            var lsState = "readable"
            do { _ = try Data(contentsOf: ls) } catch { lsState = "NOT readable: \((error as NSError).domain) \((error as NSError).code)" }
            let pr = PermissionProbe.snapshot(srUsable: nil).probes
            var lines = ["time \(Date())", "probes (this process): " + pr.sorted(by: { $0.key < $1.key }).map { "\($0.key): \($0.value)" }.joined(separator: " | "), "Local State: \(lsState); profiles parsed in this process: \(profs.count)", "screen locked: \(fresh.screenLocked)", "in-app Accessibility: \(WindowSource.shared.axSelfCheck())",
                         "panel model (\(panelWindows.count) windows):"]
            lines += panelWindows.sorted { $0.id < $1.id }.map { "  " + nm($0) }
            lines.append("fresh listing in this process (\(fresh.windows.count) windows):")
            lines += fresh.windows.sorted { $0.id < $1.id }.map { "  " + nm($0) }
            let a = Dictionary(uniqueKeysWithValues: panelWindows.map { ($0.id, $0.profileDir ?? $0.profileLabel ?? "-") })
            let b = Dictionary(uniqueKeysWithValues: fresh.windows.map { ($0.id, $0.profileDir ?? $0.profileLabel ?? "-") })
            lines.append("panel model equals fresh listing: \(a == b)")
            try? lines.joined(separator: "\n").write(to: Paths.support.appendingPathComponent("state-dump.txt"), atomically: true, encoding: .utf8)
        }
    }

    private func updateIcon() {
        item.button?.image = IconRenderer.make(colors: profileColours, colour: UserDefaults.standard.bool(Config.colourIconKey, default: true))
    }

    @objc private func statusClicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            let m = buildMenu()
            m.delegate = self
            item.menu = m
            item.button?.performClick(nil)
            return
        }
        panel.toggle()
    }

    func menuDidClose(_ menu: NSMenu) { item.menu = nil }      // keep left click = panel

    private func buildMenu() -> NSMenu {
        let m = NSMenu()
        let d = UserDefaults.standard
        func add(_ title: String, _ sel: Selector?, checked: Bool = false, enabled: Bool = true, to menu: NSMenu? = nil, tag: Int = 0, rep: String? = nil) {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            i.target = self; i.state = checked ? .on : .off; i.isEnabled = enabled && sel != nil; i.tag = tag; i.representedObject = rep
            (menu ?? m).addItem(i)
        }
        add("Show windows   \(Config.hotKeyLabel)", #selector(openPanel))
        m.addItem(.separator())
        let sizeMenu = NSMenu()
        for (t, v) in [("Full screen", PanelSize.full), ("Large", .large), ("Compact", .compact)] {
            add(t, #selector(setPanelSize(_:)), checked: d.panelSize == v, to: sizeMenu, rep: v.rawValue)
        }
        let sizeItem = NSMenuItem(title: "Panel size", action: nil, keyEquivalent: ""); sizeItem.submenu = sizeMenu; m.addItem(sizeItem)
        let pvMenu = NSMenu()
        for (t, v) in [("Small", PreviewSize.s), ("Medium", .m), ("Large", .l)] {
            add(t, #selector(setPreviewSize(_:)), checked: d.previewSize == v, to: pvMenu, rep: v.rawValue)
        }
        let pvItem = NSMenuItem(title: "Preview size", action: nil, keyEquivalent: ""); pvItem.submenu = pvMenu; m.addItem(pvItem)
        m.addItem(.separator())
        add("Identify other-Space windows from Chrome session data", #selector(toggleSession), checked: d.bool(Config.sessionMatchKey, default: true))
        add("History features (Recently closed, Most visited, History)", #selector(toggleHistory), checked: d.bool(Config.historyFeaturesKey, default: true))
        add("Colour icon", #selector(toggleColour), checked: d.bool(Config.colourIconKey, default: true))
        add("Show tab URLs (Automation)", #selector(toggleTabs), checked: d.bool(Config.tabCountsKey, default: false))
        add("Launch at login", #selector(toggleLogin), checked: SMAppService.mainApp.status == .enabled)
        m.addItem(.separator())
        let n = panel.rules.count
        let rd = RemoteDebugging.shared
        let rdMenu = NSMenu()
        add("Status: " + rd.state.label, nil, to: rdMenu)
        add("Open Chrome's switch…", #selector(rdOpenSwitch), to: rdMenu)
        add("Connect now", #selector(rdConnect), enabled: rd.state == .ready, to: rdMenu)
        add("Turn off", #selector(rdOff), enabled: rd.enabled, to: rdMenu)
        let rdItem = NSMenuItem(title: "Remote debugging (Chrome)", action: nil, keyEquivalent: ""); rdItem.submenu = rdMenu; m.addItem(rdItem)
        add("Setup / Check permissions…", #selector(openSetup))
        add("Manage hidden previews…" + (n > 0 ? " (\(n))" : ""), #selector(manageHidden))
        add("Show all previews", #selector(showAllPreviews), enabled: n > 0)
        m.addItem(.separator())
        add("Screen Recording (previews): " + (Permissions.screenRecording ? "on" : "off, click to enable"),
            Permissions.screenRecording ? nil : #selector(askScreen))
        add("Accessibility (profiles, raising): " + (Permissions.accessibility ? "on" : "off, click to enable"),
            Permissions.accessibility ? nil : #selector(askAX))
        m.addItem(.separator())
        add("Quit \(Config.appName)", #selector(quit))
        return m
    }

    @objc private func setPanelSize(_ s: NSMenuItem) { UserDefaults.standard.set(s.representedObject as? String, forKey: Config.panelSizeKey) }
    @objc private func setPreviewSize(_ s: NSMenuItem) { UserDefaults.standard.set(s.representedObject as? String, forKey: Config.previewSizeKey) }
    @objc private func rdOpenSwitch() { RemoteDebugging.shared.openChromeSwitch() }
    @objc private func rdConnect() { RemoteDebugging.shared.connect() }
    @objc private func rdOff() { RemoteDebugging.shared.enabled = false }
    @objc private func openSetup() { onboarding.show() }
    @objc private func manageHidden() { panel.showManage() }
    @objc private func showAllPreviews() { panel.setRules(PreviewRules()) }

    @objc private func openPanel() { panel.open() }
    @objc private func toggleSession() { let d = UserDefaults.standard; d.set(!d.bool(Config.sessionMatchKey, default: true), forKey: Config.sessionMatchKey) }
    @objc private func toggleHistory() { let d = UserDefaults.standard; d.set(!d.bool(Config.historyFeaturesKey, default: true), forKey: Config.historyFeaturesKey) }
    @objc private func toggleColour() {
        let d = UserDefaults.standard
        d.set(!d.bool(Config.colourIconKey, default: true), forKey: Config.colourIconKey)
        updateIcon()
    }
    @objc private func toggleTabs() {
        let d = UserDefaults.standard
        let on = !d.bool(Config.tabCountsKey, default: false)
        d.set(on, forKey: Config.tabCountsKey)
        if on { DispatchQueue.global().async { _ = TabCounts.allowed(bundleID: "com.google.Chrome", ask: true) } }   // user action: may prompt once
    }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { NSSound.beep() }
    }
    @objc private func askScreen() { Permissions.requestScreenRecording() }
    @objc private func askAX() { Permissions.requestAccessibility() }
    @objc private func quit() { NSApp.terminate(nil) }
}
