import AppKit

/// Opt-in connection to Chrome's own DevTools server (chrome://inspect/#remote-debugging, Chrome 144+).
///
/// ChromeScope never flips that switch and never connects on its own initiative: the user turns the feature on in
/// ChromeScope, flips Chrome's switch, and presses Connect; Chrome then asks for approval of that connection.
/// The only file read is DevToolsActivePort (a port and a path). Only target metadata is requested.
enum RDState: Equatable {
    case off                  // not opted in
    case noPortFile           // opted in, Chrome's switch is not on (or Chrome is not running)
    case ready                // Chrome is listening, not connected yet (user action: Connect)
    case connecting           // waiting for the user to approve Chrome's prompt
    case connected
    case failed(String)

    var label: String {
        switch self {
        case .off: return "Off"
        case .noPortFile: return "Waiting for Chrome's switch"
        case .ready: return "Ready: press Connect"
        case .connecting: return "Approve ChromeScope in Chrome's prompt…"
        case .connected: return "Connected"
        case .failed(let why): return "Not connected: \(why)"
        }
    }
}

final class RemoteDebugging {
    static let shared = RemoteDebugging()
    static let enabledKey = "remoteDebuggingEnabled"
    static let inspectURL = "chrome://inspect/#remote-debugging"

    var onChange: (() -> Void)?
    private(set) var windows: [ExtWindow] = []
    private(set) var tabCount = 0
    private var client: CDPClient?
    private var browser: CDPBrowser?
    private var connecting = false
    private var failed: String?
    private var attemptedFile: String?
    private var dirty = false
    private var refreshing = false
    private var debounce: DispatchWorkItem?
    private var heap: [String: (Double, Date)] = [:]
    /// Set by the panel: events only trigger work while it is open.
    var active = false { didSet { if active && dirty { scheduleRefresh() } } }

    var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey); if !newValue { disconnect() } else { onChange?() } }
    }

    var portFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Google/Chrome/DevToolsActivePort")
    }

    var state: RDState {
        if !enabled { return .off }
        if connecting { return .connecting }
        if client?.isOpen == true { return .connected }
        if let f = failed, (try? String(contentsOf: portFile, encoding: .utf8)) == attemptedFile { return .failed(f) }
        return CDPClient.endpoint(fromActivePortFile: portFile) != nil ? .ready : .noPortFile
    }

    var contextCount: Int { Set(windows.map(\.instance)).count }

    // MARK: user actions

    /// Opens Chrome's own switch page. Only called from a button the user pressed.
    func openChromeSwitch() {
        enabled = true
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", "Google Chrome", Self.inspectURL]
        try? p.run()
    }

    /// Connects; Chrome shows its approval prompt. User-initiated only; one attempt per press.
    func connect(activateChrome: Bool = true) {
        guard enabled, !connecting, let url = CDPClient.endpoint(fromActivePortFile: portFile) else { onChange?(); return }
        attemptedFile = try? String(contentsOf: portFile, encoding: .utf8)
        failed = nil
        connecting = true
        onChange?()
        if activateChrome { NSRunningApplication.runningApplications(withBundleIdentifier: BrowserDef.all[0].bundleID).first?.activate() }   // so the prompt is seen
        let c = CDPClient()
        c.onClose = { [weak self] in DispatchQueue.main.async { self?.closed() } }
        c.onEvent = { [weak self] m, _ in
            if m == "Target.targetCreated" || m == "Target.targetDestroyed" || m == "Target.targetInfoChanged" { DispatchQueue.main.async { self?.targetsChanged() } }
        }
        Task { [weak self] in
            do {
                try await c.connect(to: url, timeout: 90)
                let b = CDPBrowser(client: c)
                _ = try? await c.call("Target.setDiscoverTargets", ["discover": true])
                await MainActor.run {
                    self?.client = c; self?.browser = b; self?.connecting = false
                    self?.onChange?()
                }
                await self?.reload()
            } catch {
                await MainActor.run {
                    self?.connecting = false
                    self?.failed = (error as? CDPError) == .timeout ? "not approved in time" : "Chrome refused or closed the connection"
                    self?.onChange?()
                }
            }
        }
    }

    func disconnect() {
        client?.close(); client = nil; browser = nil; windows = []; tabCount = 0; connecting = false
        onChange?()
    }

    private func closed() { client = nil; browser = nil; windows = []; tabCount = 0; connecting = false; onChange?() }

    // MARK: data

    private func targetsChanged() { dirty = true; if active { scheduleRefresh() } }

    private func scheduleRefresh() {
        debounce?.cancel()
        let w = DispatchWorkItem { [weak self] in Task { await self?.reload() } }
        debounce = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    /// Re-reads all page targets (titles, URLs, windows). Called when the panel opens and on Refresh.
    func reload() async {
        guard let b = browser, !refreshing else { return }
        refreshing = true
        dirty = false
        let ts = (try? await b.targets()) ?? []
        let w = CDPBrowser.windows(from: ts)
        await MainActor.run {
            self.windows = w
            self.tabCount = ts.count
            self.refreshing = false
            self.onChange?()
        }
    }

    // MARK: commands

    func activate(_ id: String) { Task { try? await browser?.activate(id) } }

    func close(_ ids: [String], done: @escaping (Int) -> Void) {
        Task {
            var n = 0
            for id in ids { if (try? await browser?.close(id)) == true { n += 1 } }
            await MainActor.run { done(n) }
        }
    }

    /// Reopens a closed tab's URL in the same browser context (profile). Best effort for Undo.
    func reopen(url: String, contextID: String) {
        Task { _ = try? await client?.call("Target.createTarget", ["url": url, "browserContextId": contextID]) }
    }

    // JS heap: attach, read, detach. Only for tabs that have no Chrome memory figure; cached for 30 seconds.
    func heapMB(for id: String) -> Double? {
        guard let h = heap[id], Date().timeIntervalSince(h.1) < 30 else { return nil }
        return h.0
    }
    func fetchHeaps(_ ids: [String]) {
        guard let b = browser else { return }
        let todo = ids.filter { heapMB(for: $0) == nil }.prefix(30)
        guard !todo.isEmpty else { return }
        Task {
            await withTaskGroup(of: (String, Double?).self) { g in
                var it = todo.makeIterator(); var running = 0
                func next() { if let id = it.next() { running += 1; g.addTask { (id, await b.jsHeapMB(id)) } } }
                for _ in 0..<6 { next() }
                for await (id, mb) in g { running -= 1; if let mb { self.heap[id] = (mb, Date()) }; next() }
            }
            await MainActor.run { self.onChange?() }
        }
    }
}
