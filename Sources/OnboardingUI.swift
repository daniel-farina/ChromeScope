import AppKit
import ServiceManagement
import ScreenCaptureKit

// MARK: - Probing and persistence

/// Functional probes: each one does the real thing the feature needs, so a flag that says "granted" but does not work
/// shows up. Results are plain strings for the Setup window, `--permissions` and the state dump.
enum Probes {
    struct Result { var ok: Bool; var detail: String }

    static func fullDiskAccess() -> Result {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Google/Chrome")
        let ls = dir.appendingPathComponent("Local State")
        guard FileManager.default.fileExists(atPath: ls.path) else { return Result(ok: true, detail: "Chrome's folder not found (Chrome not installed?)") }
        do {
            let d = try Data(contentsOf: ls)
            let n = (try? FileManager.default.contentsOfDirectory(atPath: dir.path).count) ?? -1
            return Result(ok: n >= 0, detail: "read Local State (\(d.count / 1024) KB); " + (n >= 0 ? "listed \(n) entries in Chrome's folder" : "could not list Chrome's folder"))
        } catch {
            let e = error as NSError
            let posix = (e.userInfo[NSUnderlyingErrorKey] as? NSError).map { " / errno \($0.code)" } ?? ""
            return Result(ok: false, detail: "cannot read Local State: \(e.domain) \(e.code)\(posix)" + (e.code == 257 || e.code == 1 ? " (no permission: Full Disk Access is missing)" : ""))
        }
    }

    static func accessibility() -> Result {
        guard AXIsProcessTrusted() else { return Result(ok: false, detail: "AXIsProcessTrusted = false") }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: BrowserDef.all[0].bundleID).first(where: { $0.activationPolicy == .regular }) {
            var v: CFTypeRef?
            let r = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXRoleAttribute as CFString, &v)
            return Result(ok: r == .success, detail: "trusted; reading Chrome's AXRole (pid \(app.processIdentifier)) returned error \(r.rawValue)" + (r == .success ? " (OK)" : ""))
        }
        var v: CFTypeRef?
        let r = AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &v)
        return Result(ok: r != .apiDisabled, detail: "trusted; Chrome is not running, system-wide query returned error \(r.rawValue)")
    }

    static func automation() -> Result {
        let s = TabCounts.status(bundleID: BrowserDef.all[0].bundleID)
        let text: String
        switch Int(s) {
        case Int(noErr): text = "allowed"
        case -1744: text = "not asked yet (would need your consent)"
        case -1743: text = "denied"
        case -600: text = "Chrome is not running, cannot tell"
        default: text = "status \(s)"
        }
        return Result(ok: s == noErr, detail: "AEDeterminePermissionToAutomateTarget = \(s): \(text)")
    }

    static func loginItem() -> Result {
        let s = SMAppService.mainApp.status
        return Result(ok: s == .enabled, detail: "SMAppService status \(s.rawValue) (\(s == .enabled ? "enabled" : "not enabled"))")
    }

    static let notRequired = [
        "hotkey": "Carbon RegisterEventHotKey: needs no permission (Input Monitoring is not used)",
        "notifications": "not used",
    ]

    /// A real capture of one window (64 px wide), the strongest Screen Recording test.
    static func capture(_ done: @escaping (Result) -> Void) {
        Task.detached {
            guard CGPreflightScreenCaptureAccess() else { DispatchQueue.main.async { done(Result(ok: false, detail: "CGPreflightScreenCaptureAccess = false")) }; return }
            do {
                let c = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard let w = c.windows.first(where: { $0.owningApplication?.processID != getpid() && $0.frame.width > 100 }) else {
                    DispatchQueue.main.async { done(Result(ok: false, detail: "ScreenCaptureKit lists \(c.windows.count) windows but none to capture")) }; return
                }
                let cfg = SCStreamConfiguration(); cfg.width = 64; cfg.height = max(1, Int(64 * w.frame.height / max(1, w.frame.width)))
                let img = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: cfg)
                DispatchQueue.main.async { done(Result(ok: true, detail: "captured a window: \(img.width)x\(img.height) px (of \(c.windows.count) listed)")) }
            } catch {
                DispatchQueue.main.async { done(Result(ok: false, detail: "ScreenCaptureKit failed: \((error as NSError).domain) \((error as NSError).code)")) }
            }
        }
    }
}

enum PermissionProbe {
    /// Test hook: CHROMESCOPE_FAKE_PERMS="ax=1,sr=0,srusable=0,..." replaces the real state (and disables real prompts).
    static var fake: PermSnapshot? {
        ProcessInfo.processInfo.environment["CHROMESCOPE_FAKE_PERMS"].map(Onboarding.parseFake)
    }
    static var promptsDisabled: Bool {
        fake != nil || ProcessInfo.processInfo.environment["CHROMESCOPE_NO_PROMPTS"] != nil
    }

    static func snapshot(srUsable: Bool?) -> PermSnapshot {
        if let f = fake { return f }
        var s = PermSnapshot()
        s.accessibility = AXIsProcessTrusted()
        if s.accessibility {
            var v: CFTypeRef?
            let r = AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &v)
            s.accessibilityUsable = r != .apiDisabled
        }
        s.screenRecording = CGPreflightScreenCaptureAccess()
        s.screenRecordingUsable = s.screenRecording ? srUsable : nil
        s.chromeInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: BrowserDef.all[0].bundleID) != nil
        s.launchAtLogin = SMAppService.mainApp.status == .enabled
        s.automation = TabCounts.allowed(bundleID: BrowserDef.all[0].bundleID, ask: false)
        let fdaProbe = Probes.fullDiskAccess()
        s.chromeDataReadable = fdaProbe.ok
        s.probes["fullDiskAccess"] = fdaProbe.detail
        s.probes["accessibility"] = Probes.accessibility().detail
        s.probes["screenRecording"] = "preflight \(s.screenRecording)" + (srUsable.map { $0 ? "; ScreenCaptureKit lists windows: working" : "; ScreenCaptureKit lists no windows: not effective yet" } ?? "; functional test pending")
        s.probes["automation"] = Probes.automation().detail
        s.probes["login"] = Probes.loginItem().detail
        let rd = RemoteDebugging.shared
        switch rd.state {
        case .off: s.remoteDebugging = .off
        case .noPortFile: s.remoteDebugging = .noPortFile
        case .ready: s.remoteDebugging = .ready
        case .connecting: s.remoteDebugging = .connecting
        case .connected: s.remoteDebugging = .connected(tabs: rd.tabCount, profiles: rd.contextCount)
        case .failed(let w): s.remoteDebugging = .failed(w)
        }
        return s
    }

    /// A real (not window-less) ScreenCaptureKit query: tells whether Screen Recording is effective in this process.
    static func testScreenRecording(_ done: @escaping (Bool) -> Void) {
        Task.detached {
            let ok: Bool
            do {
                let c = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                ok = c.windows.contains { $0.owningApplication?.processID != getpid() }
            } catch { ok = false }
            DispatchQueue.main.async { done(ok) }
        }
    }
}

enum OnboardingStore {
    static let key = "onboardingState"
    static func load() -> OnboardingState {
        (UserDefaults.standard.data(forKey: key)).flatMap { try? JSONDecoder().decode(OnboardingState.self, from: $0) } ?? OnboardingState()
    }
    static func save(_ s: OnboardingState) {
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: key); UserDefaults.standard.synchronize() }
        UserDefaults.standard.set(Onboarding.currentStepName(s), forKey: "onboardingStep")      // readable breadcrumb
        UserDefaults.standard.set(s.awaitingRestart, forKey: "awaitingRestart")
    }
}

extension Onboarding {
    static func currentStepName(_ s: OnboardingState) -> String { s.finished ? "done" : (s.extrasSeen ? "allSet" : "setup") }
}

// MARK: - View

private let okGreen = NSColor(srgbRed: 0.42, green: 0.64, blue: 0.50, alpha: 1)
private let warnAmber = NSColor(srgbRed: 0.80, green: 0.62, blue: 0.36, alpha: 1)
private let slate = NSColor(srgbRed: 0.36, green: 0.47, blue: 0.60, alpha: 1)

private func wrappedHeight(_ s: String, font: NSFont, width: CGFloat) -> CGFloat {
    ceil((s as NSString).boundingRect(with: NSSize(width: width, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                      attributes: [.font: font]).height)
}

final class RowCardView: NSView {
    let row: Onboarding.RowVM
    let active: Bool
    var onButton: ((Onboarding.ButtonKind) -> Void)?
    private var targets: [BlockTarget] = []
    private var buttons: [NSButton] = []
    static let titleFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
    static let whyFont = NSFont.systemFont(ofSize: 12)
    static let hintFont = NSFont.systemFont(ofSize: 12)

    init(row: Onboarding.RowVM, width: CGFloat, active: Bool) {
        self.row = row
        self.active = active
        super.init(frame: .zero)
        for b in row.buttons {
            let btn = NSButton(title: b.title, target: nil, action: nil)
            btn.bezelStyle = .rounded
            btn.controlSize = .regular
            btn.isEnabled = b.enabled
            if b.prominent && b.enabled {
                btn.bezelColor = slate
                btn.attributedTitle = NSAttributedString(string: b.title, attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .medium)])
            }
            let t = BlockTarget { [weak self] in self?.onButton?(b.kind) }
            targets.append(t)
            btn.target = t; btn.action = #selector(BlockTarget.fire)
            btn.sizeToFit()
            buttons.append(btn)
            addSubview(btn)
        }
        frame.size = NSSize(width: width, height: height(for: width))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private var buttonsWidth: CGFloat { buttons.reduce(0) { $0 + $1.frame.width + 8 } }
    private var statusWidth: CGFloat { row.buttons.isEmpty ? 150 : 0 }
    private func textWidth(_ w: CGFloat) -> CGFloat { w - 20 - 36 - 14 - 16 - max(buttonsWidth, statusWidth) - 12 }

    static let detailFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
    private func detailHeight(_ tw: CGFloat) -> CGFloat { row.detail.map { 4 + wrappedHeight($0, font: Self.detailFont, width: tw) } ?? 0 }

    private func height(for w: CGFloat) -> CGFloat {
        let tw = max(120, textWidth(w))
        var h: CGFloat = 16 + 19 + 3 + wrappedHeight(row.why, font: Self.whyFont, width: tw) + detailHeight(tw)
        h = max(h, 16 + 36)
        if let hint = row.hint { h += 10 + wrappedHeight(hint, font: Self.hintFont, width: w - 20 - 36 - 14 - 16) }
        return h + 16
    }

    override func layout() {
        super.layout()
        let blockH = 19 + 3 + wrappedHeight(row.why, font: Self.whyFont, width: max(120, textWidth(bounds.width))) + detailHeight(max(120, textWidth(bounds.width)))
        let midY = 16 + max(blockH, 36) / 2
        var x = bounds.width - 20
        for b in buttons.reversed() {
            x -= b.frame.width
            b.frame.origin = NSPoint(x: x, y: midY - b.frame.height / 2)
            x -= 8
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let bg = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
        NSColor.labelColor.withAlphaComponent(active ? 0.09 : 0.045).setFill(); bg.fill()
        NSColor.labelColor.withAlphaComponent(active ? 0.28 : 0.08).setStroke(); bg.lineWidth = 1; bg.stroke()

        let tw = max(120, textWidth(bounds.width))
        let blockH = 19 + 3 + wrappedHeight(row.why, font: Self.whyFont, width: tw) + detailHeight(tw)
        let midY = 16 + max(blockH, 36) / 2
        // icon
        let symbol = ["accessibility": "hand.raised", "screenRecording": "rectangle.on.rectangle", "login": "power", "automation": "number", "remoteDebugging": "network", "chrome": "globe", "fullDiskAccess": "externaldrive"][row.id] ?? "circle"
        let tint: NSColor = row.state == .granted ? okGreen : (row.state == .warning ? warnAmber : NSColor.secondaryLabelColor)
        let ic = NSRect(x: 20, y: midY - 18, width: 36, height: 36)
        tint.withAlphaComponent(0.16).setFill(); NSBezierPath(ovalIn: ic).fill()
        if let g = tintedSymbol(row.state == .granted ? "checkmark" : symbol, size: 15, color: tint) {
            g.draw(in: NSRect(x: ic.midX - g.size.width / 2, y: ic.midY - g.size.height / 2, width: g.size.width, height: g.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        // texts
        let tx = ic.maxX + 14
        let locked = row.state == .locked
        let titleAttr: [NSAttributedString.Key: Any] = [.font: Self.titleFont, .foregroundColor: locked ? NSColor.secondaryLabelColor : NSColor.labelColor]
        (row.title as NSString).draw(at: NSPoint(x: tx, y: midY - blockH / 2), withAttributes: titleAttr)
        if row.required {
            let w = (row.title as NSString).size(withAttributes: titleAttr).width
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor.tertiaryLabelColor]
            ("REQUIRED" as NSString).draw(at: NSPoint(x: tx + w + 8, y: midY - blockH / 2 + 3), withAttributes: a)
        }
        let whyH = wrappedHeight(row.why, font: Self.whyFont, width: tw)
        (row.why as NSString).draw(with: NSRect(x: tx, y: midY - blockH / 2 + 22, width: tw, height: whyH + 2),
                                   options: [.usesLineFragmentOrigin], attributes: [.font: Self.whyFont, .foregroundColor: NSColor.secondaryLabelColor])
        if let d = row.detail {
            (d as NSString).draw(with: NSRect(x: tx, y: midY - blockH / 2 + 22 + whyH + 4, width: tw, height: 60), options: [.usesLineFragmentOrigin],
                                 attributes: [.font: Self.detailFont, .foregroundColor: NSColor.tertiaryLabelColor])
        }
        // status on the right (when there are no buttons)
        if row.buttons.isEmpty {
            let col: NSColor = row.state == .granted ? okGreen : (row.state == .warning ? warnAmber : NSColor.tertiaryLabelColor)
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: col]
            let sz = (row.statusText as NSString).size(withAttributes: a)
            (row.statusText as NSString).draw(at: NSPoint(x: bounds.width - 20 - sz.width, y: midY - sz.height / 2), withAttributes: a)
        } else if row.state != .active && row.state != .locked {
            // status under the title when buttons are shown
        }
        if let hint = row.hint {
            let y = 16 + max(blockH, 36) + 10
            (hint as NSString).draw(with: NSRect(x: tx, y: y, width: bounds.width - tx - 16, height: 200), options: [.usesLineFragmentOrigin],
                                    attributes: [.font: Self.hintFont, .foregroundColor: warnAmber.blended(withFraction: 0.35, of: .labelColor) ?? warnAmber])
        }
        if !row.buttons.isEmpty && (row.state == .active || row.state == .warning) && !row.statusText.isEmpty && row.state == .active {
            // small live status caption right under the buttons is covered by the title row; nothing else to draw
        }
    }
}

final class OnboardingView: NSView {
    static let width: CGFloat = 620
    var vm: Onboarding.VM? { didSet { if vm != oldValue { rebuild() } } }
    var onAction: ((Onboarding.ButtonKind) -> Void)?
    private var footerTargets: [BlockTarget] = []
    override var isFlipped: Bool { true }

    private(set) var idealHeight: CGFloat = 400

    private func rebuild() {
        subviews.forEach { $0.removeFromSuperview() }
        footerTargets = []
        guard let vm else { return }
        let pad: CGFloat = 24
        let w = Self.width
        let title = NSTextField(labelWithString: vm.title)
        title.font = .systemFont(ofSize: 26, weight: .semibold)
        title.frame = NSRect(x: pad, y: 40, width: w - 2 * pad, height: 32)
        addSubview(title)
        let sub = NSTextField(wrappingLabelWithString: vm.subtitle)
        sub.font = .systemFont(ofSize: 13)
        sub.textColor = .secondaryLabelColor
        let sh = wrappedHeight(vm.subtitle, font: sub.font!, width: w - 2 * pad)
        sub.frame = NSRect(x: pad, y: 78, width: w - 2 * pad, height: sh + 2)
        addSubview(sub)
        var y = 78 + sh + 22
        let currentIDs: Set<String> = {
            switch vm.step {
            case .fullDiskAccess: return ["fullDiskAccess"]
            case .accessibility: return ["accessibility"]
            case .screenRecording: return ["screenRecording"]
            case .extras: return ["login", "automation"]
            case .allSet: return []
            }
        }()
        for row in vm.rows {
            let card = RowCardView(row: row, width: w - 2 * pad, active: currentIDs.contains(row.id))
            card.onButton = { [weak self] k in self?.onAction?(k) }
            card.frame.origin = NSPoint(x: pad, y: y)
            addSubview(card)
            card.needsLayout = true
            y += card.frame.height + 10
        }
        y += 6
        var x = w - pad
        for (b, prom) in [(vm.primary, true), (vm.secondary, false)] {
            guard let b else { continue }
            let btn = NSButton(title: b.title, target: nil, action: nil)
            btn.bezelStyle = .rounded
            btn.controlSize = .large
            if prom {
                btn.bezelColor = slate
                btn.attributedTitle = NSAttributedString(string: b.title, attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
                btn.keyEquivalent = "\r"
            }
            let t = BlockTarget { [weak self] in self?.onAction?(b.kind) }
            footerTargets.append(t)
            btn.target = t; btn.action = #selector(BlockTarget.fire)
            btn.sizeToFit()
            btn.frame.size.width = max(btn.frame.width + 12, 90)
            x -= btn.frame.width
            btn.frame.origin = NSPoint(x: x, y: y)
            addSubview(btn)
            x -= 10
        }
        let footerH: CGFloat = (vm.primary != nil || vm.secondary != nil) ? 40 : 0
        idealHeight = y + footerH + 24
        frame.size = NSSize(width: w, height: idealHeight)
    }
}

// MARK: - Controller

final class OnboardingController: NSObject {
    private var window: NSWindow?
    private let view = OnboardingView()
    private var timer: Timer?
    private var state = OnboardingStore.load()
    private var srUsable: Bool?
    private var srTestRunning = false
    private var ticks = 0
    private var lastStep: OnboardingStep?
    var onDone: (() -> Void)?
    var isVisible: Bool { window?.isVisible ?? false }

    private var canRestart: Bool { Bundle.main.bundlePath.hasSuffix(".app") && !PermissionProbe.promptsDisabled }

    /// Called once at launch: consumes a pending restart marker and persists it.
    func consumeRestartMarker() -> Bool {
        let resumed = Onboarding.resumeAfterLaunch(&state)
        OnboardingStore.save(state)
        return resumed
    }

    var currentState: OnboardingState { state }
    func snapshot() -> PermSnapshot { PermissionProbe.snapshot(srUsable: srUsable) }

    func show() {
        state = OnboardingStore.load()
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: OnboardingView.width, height: 560),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            let fx = NSVisualEffectView()
            fx.material = .windowBackground
            fx.blendingMode = .behindWindow
            fx.state = .active
            fx.addSubview(view)
            w.contentView = fx
            w.center()
            window = w
            view.onAction = { [weak self] k in self?.perform(k) }
            NotificationCenter.default.addObserver(self, selector: #selector(windowClosed), name: NSWindow.willCloseNotification, object: w)
        }
        srUsable = nil
        ticks = 0
        lastStep = nil
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    @objc private func windowClosed() { timer?.invalidate(); timer = nil }

    private func refresh() {
        ticks += 1
        let pre = CGPreflightScreenCaptureAccess()
        if PermissionProbe.fake == nil {
            if pre && !srTestRunning && (srUsable == nil || (srUsable == false && ticks % 3 == 0)) {
                srTestRunning = true
                PermissionProbe.testScreenRecording { [weak self] ok in self?.srUsable = ok; self?.srTestRunning = false; self?.refresh() }
            }
            if !pre { srUsable = nil }
        }
        let snap = snapshot()
        Onboarding.normalise(&state, snap)
        let now = Date().timeIntervalSince1970
        let vm = Onboarding.viewModel(snap, state, now: now, canRestart: canRestart)
        view.vm = vm
        if let w = window {
            let h = view.idealHeight
            if abs(w.contentView!.frame.height - h) > 1 {
                let top = w.frame.maxY
                w.setContentSize(NSSize(width: OnboardingView.width, height: h))
                w.setFrameTopLeftPoint(NSPoint(x: w.frame.minX, y: top))
                view.frame.origin = .zero
            }
        }
        // ask for each permission automatically when its step is reached (once; never all at once)
        if vm.step != lastStep {
            lastStep = vm.step
            autoRequest(vm.step, now: now)
        }
        OnboardingStore.save(state)
    }

    private func autoRequest(_ step: OnboardingStep, now: Double) {
        guard !PermissionProbe.promptsDisabled else { return }
        switch step {
        case .accessibility where state.requested[Perm.accessibility.rawValue] == nil:
            Onboarding.markRequested(&state, .accessibility, now: now)
            Permissions.requestAccessibility(openPane: false)
        case .screenRecording where state.requested[Perm.screenRecording.rawValue] == nil:
            Onboarding.markRequested(&state, .screenRecording, now: now)
            _ = CGRequestScreenCaptureAccess()
        default: break
        }
    }

    func perform(_ k: Onboarding.ButtonKind) {
        let now = Date().timeIntervalSince1970
        let fake = PermissionProbe.promptsDisabled
        switch k {
        case .requestAX:
            Onboarding.markRequested(&state, .accessibility, now: now)
            if !fake { Permissions.requestAccessibility(openPane: true) }
        case .requestSR:
            Onboarding.markRequested(&state, .screenRecording, now: now)
            if !fake { Permissions.requestScreenRecording() }
        case .openAXPane: if !fake { Permissions.openSettings("Privacy_Accessibility") }
        case .openSRPane: if !fake { Permissions.openSettings("Privacy_ScreenCapture") }
        case .restart: restart()
        case .skipPreviews: Onboarding.skipPreviews(&state)
        case .enableLogin: if !fake { try? SMAppService.mainApp.register() }
        case .askAutomation:
            if !fake {
                DispatchQueue.global().async {
                    let ok = TabCounts.allowed(bundleID: BrowserDef.all[0].bundleID, ask: true)
                    DispatchQueue.main.async { if ok { UserDefaults.standard.set(true, forKey: Config.tabCountsKey) } }
                }
            }
        case .openFullDiskAccess:
            Onboarding.markRequested(&state, .fullDiskAccess, now: now)
            if !fake { Permissions.openSettings("Privacy_AllFiles") }
        case .openChromeSwitch: if !fake { RemoteDebugging.shared.openChromeSwitch() }
        case .connectRD: if !fake { RemoteDebugging.shared.connect() }
        case .disableRD: if !fake { RemoteDebugging.shared.enabled = false }
        case .continueExtras: Onboarding.passExtras(&state)
        case .done:
            Onboarding.finish(&state)
            OnboardingStore.save(state)
            timer?.invalidate(); timer = nil
            window?.orderOut(nil)
            onDone?()
            return
        }
        OnboardingStore.save(state)
        refresh()
    }

    /// Persist where we are, then relaunch the same bundle after a short delay (argument array, no interpolation).
    private func restart() {
        let snap = snapshot()
        let missing = Onboarding.missingRequired(snap, state).first ?? (snap.screenRecording ? .screenRecording : nil)
        Onboarding.beginRestart(&state, for: missing)
        OnboardingStore.save(state)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open -n \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
    }
}
