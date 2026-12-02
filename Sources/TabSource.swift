import AppKit
import ApplicationServices
import Darwin

/// One tab as read from Chrome's tab strip, with the elements needed to act on it.
final class TabRef {
    var info: TabInfo
    let element: AXUIElement
    let closeButton: AXUIElement?
    init(info: TabInfo, element: AXUIElement, closeButton: AXUIElement?) { self.info = info; self.element = element; self.closeButton = closeButton }
}

struct WindowTabs {
    var windowID: UInt32
    var window: AXUIElement
    var tabs: [TabRef]
}

/// Reads and acts on Chrome's tab strip through Accessibility. Titles, counts and Chrome's own per-tab memory figure
/// come from here; page content is never read. All reads happen off the main thread.
enum TabSource {
    private static func multi(_ e: AXUIElement, _ names: [String]) -> [Any?] {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &out) == .success,
              let arr = out as? [Any] else { return Array(repeating: nil, count: names.count) }
        return arr.map { v in (CFGetTypeID(v as CFTypeRef) == AXValueGetTypeID()) ? nil : (v is NSNull ? nil : v) }
    }

    struct TabRead { var tabs: WindowTabs?; var hasToolbar: Bool }

    /// Collects every tab button of the window in visual order. They are not direct children of the tab group:
    /// with grouped tabs, split views or a pinned area they sit inside nested groups, so the whole tree (outside web
    /// content) is walked.
    static func read(window: AXUIElement, windowID: UInt32) -> TabRead {
        AXUIElementSetMessagingTimeout(window, 0.5)
        var buttons: [AXUIElement] = []
        var toolbar = false
        func walk(_ e: AXUIElement, _ depth: Int) {
            let v = multi(e, [kAXRoleAttribute, kAXSubroleAttribute, kAXChildrenAttribute])
            let role = v[0] as? String
            if role == "AXToolbar" { toolbar = true }
            if role == "AXRadioButton", (v[1] as? String) == "AXTabButton" { buttons.append(e); return }
            if role == "AXWebArea" || depth > 12 { return }
            for c in (v[2] as? [AXUIElement]) ?? [] { walk(c, depth + 1) }
        }
        walk(window, 0)
        var tabs: [TabRef] = []
        for k in buttons {
            let v = multi(k, [kAXTitleAttribute, kAXValueAttribute, kAXChildrenAttribute])
            let p = TabTitleParser.parse((v[0] as? String) ?? "")
            let selected = (v[1] as? NSNumber)?.intValue == 1
            var close: AXUIElement? = nil
            for c in (v[2] as? [AXUIElement]) ?? [] where (multi(c, [kAXRoleAttribute])[0] as? String) == "AXButton" { close = c; break }
            let info = TabInfo(windowID: windowID, index: tabs.count, title: p.title, memoryMB: p.memoryMB, memoryHigh: p.high,
                               active: selected, audible: p.audible, muted: p.muted, pinned: p.pinned)
            tabs.append(TabRef(info: info, element: k, closeButton: close))
        }
        return TabRead(tabs: tabs.isEmpty ? nil : WindowTabs(windowID: windowID, window: window, tabs: tabs), hasToolbar: toolbar)
    }

    static func hasToolbar(_ window: AXUIElement) -> Bool { toolbarElement(window) != nil }

    private static func toolbarElement(_ e: AXUIElement, _ depth: Int = 0) -> AXUIElement? {
        let v = multi(e, [kAXRoleAttribute, kAXChildrenAttribute])
        if (v[0] as? String) == "AXToolbar" { return e }
        if (v[0] as? String) == "AXWebArea" || depth > 10 { return nil }
        for c in (v[1] as? [AXUIElement]) ?? [] { if let f = toolbarElement(c, depth + 1) { return f } }
        return nil
    }

    /// The profile of a window from the toolbar's avatar button (an AXButton labelled with the profile name).
    static func profileFromToolbar(window: AXUIElement, profiles: [ProfileInfo]) -> String? { profileFromToolbarDetailed(window: window, profiles: profiles).dir }

    /// Same, with the reason when it fails (for the window's note and --list).
    static func profileFromToolbarDetailed(window: AXUIElement, profiles: [ProfileInfo]) -> (dir: String?, special: String?, why: String) {
        AXUIElementSetMessagingTimeout(window, 1.0)
        guard let tb = toolbarElement(window) else { return (nil, nil, "no toolbar found (popup or app-style window, or the tree is not exposed)") }
        var labels: [String] = []
        func scan(_ e: AXUIElement, _ d: Int) {
            let v = multi(e, [kAXRoleAttribute, kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute, kAXChildrenAttribute])
            if let r = v[0] as? String, ["AXButton", "AXPopUpButton", "AXMenuButton"].contains(r) {
                for k in 1...3 { if let t = v[k] as? String, !t.isEmpty { labels.append(t) } }
            }
            if d > 10 { return }
            for c in (v[4] as? [AXUIElement]) ?? [] { scan(c, d + 1) }
        }
        scan(tb, 0)
        if let d = ProfileMatcher.resolve(buttonLabels: labels, profiles: profiles) { return (d, nil, "") }
        if let sp = ProfileMatcher.special(buttonLabels: labels) { return (nil, sp, "") }
        return (nil, nil, "toolbar read (\(labels.count) button labels) but none equals a profile name")
    }

    // MARK: actions (Chrome's own behaviour: its unsaved-change prompts still apply)

    @discardableResult static func select(_ t: TabRef) -> Bool {
        AXUIElementPerformAction(t.element, kAXPressAction as CFString) == .success
    }
    @discardableResult static func close(_ t: TabRef) -> Bool {
        guard let b = t.closeButton else { return false }
        return AXUIElementPerformAction(b, kAXPressAction as CFString) == .success
    }
    @discardableResult static func closeWindow(_ w: AXUIElement) -> Bool {
        var r: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXCloseButtonAttribute as CFString, &r) == .success, let b = r else { return false }
        return AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString) == .success
    }

    /// "Reopen Closed Tab" from Chrome's History menu, for the undo toast. Best effort.
    @discardableResult static func reopenClosedTab(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        func find(_ e: AXUIElement, _ d: Int) -> AXUIElement? {
            let v = multi(e, [kAXRoleAttribute, kAXTitleAttribute, kAXChildrenAttribute])
            if (v[0] as? String) == "AXMenuItem", ((v[1] as? String) ?? "").hasPrefix("Reopen Closed") { return e }
            if d > 4 { return nil }
            for c in (v[2] as? [AXUIElement]) ?? [] { if let f = find(c, d + 1) { return f } }
            return nil
        }
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &bar) == .success, let b = bar,
              let item = find(b as! AXUIElement, 0) else { return false }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }
}

// MARK: - Processes

enum ProcessProbe {
    private static let bundles = BrowserDef.all.map { "/\($0.name == "Chrome Canary" ? "Google Chrome Canary" : ($0.name == "Chrome Beta" ? "Google Chrome Beta" : $0.name)).app/" }

    private static func args(pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 8 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return [] }
        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = 4
        while i < size && buf[i] != 0 { i += 1 }         // executable path
        while i < size && buf[i] == 0 { i += 1 }         // padding
        var out: [String] = []
        while i < size && out.count < Int(argc) {
            var j = i
            while j < size && buf[j] != 0 { j += 1 }
            out.append(String(decoding: buf[i..<j], as: UTF8.self))
            i = j + 1
        }
        return out
    }

    private static func footprintMB(_ pid: pid_t) -> Double? {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : nil
    }

    /// All processes that belong to a Chrome-family app bundle, with their physical footprint.
    static func list() -> [ProcInfo] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(n) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var out: [ProcInfo] = []
        var pathBuf = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(Int(got)) where pid > 0 {
            let len = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
            guard len > 0 else { continue }
            let path = String(cString: pathBuf)
            guard let b = bundles.first(where: { path.contains($0) }) else { continue }
            let app = String(b.dropFirst().dropLast(5))     // "/Google Chrome.app/" -> "Google Chrome"
            guard let mb = footprintMB(pid) else { continue }
            let (kind, client) = ProcessClassifier.classify(args: args(pid: pid))
            out.append(ProcInfo(pid: pid, kind: kind, footprintMB: mb, app: app, clientID: client))
        }
        return out
    }
}

// MARK: - Optional URLs through AppleScript

enum TabURLs {
    /// Titles and URLs of every tab in every window that Chrome's scripting exposes (one profile only).
    static func fetch(bundleID: String) -> [(titles: [String], urls: [String])] {
        let src = """
        with timeout of 4 seconds
        tell application id "\(bundleID)"
            set out to ""
            repeat with w in windows
                try
                    set ts to title of tabs of w
                    set us to URL of tabs of w
                    repeat with i from 1 to count of ts
                        set out to out & (item i of ts) & (ASCII character 31) & (item i of us) & linefeed
                    end repeat
                    set out to out & (ASCII character 30) & linefeed
                end try
            end repeat
            return out
        end tell
        end timeout
        """
        var err: NSDictionary?
        guard let s = NSAppleScript(source: src), err == nil else { return [] }
        let r = s.executeAndReturnError(&err)
        guard err == nil, let text = r.stringValue else { return [] }
        var wins: [(titles: [String], urls: [String])] = []
        var cur: (titles: [String], urls: [String]) = ([], [])
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("\u{1E}") { wins.append(cur); cur = ([], []); continue }
            let f = line.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
            if f.count == 2 { cur.titles.append(String(f[0])); cur.urls.append(String(f[1])) }
        }
        return wins
    }

    /// Fills `url` on tabs whose window matches a scripted window by title sequence. Unmatched windows keep nil.
    static func apply(_ scripted: [(titles: [String], urls: [String])], to tabs: inout [UInt32: [TabInfo]]) {
        for (wid, list) in tabs {
            guard let m = TabLogic.matchScriptWindow(stripTitles: list.map(\.title), script: scripted.map(\.titles)) else { continue }
            for i in list.indices where i < scripted[m].urls.count { tabs[wid]?[i].url = scripted[m].urls[i] }
        }
    }
}
