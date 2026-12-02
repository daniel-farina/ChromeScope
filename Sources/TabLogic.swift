import Foundation
import CoreGraphics

// Pure tab, memory, sorting, confirmation and undo logic. Unit tested by scripts/test.sh.
//
// Where tab data comes from (probed on this machine, Chrome 157):
//  * Chrome's tab strip in the Accessibility tree: every tab of every window that has a tab strip, all profiles.
//    The accessible name of a tab is "<title> - Memory usage - <n> MB" (or "High memory usage"), i.e. Chrome's own
//    per-tab memory figure (the one in its tab hover cards). No URLs.
//  * Chrome's AppleScript dictionary: URLs, but only for the windows of ONE profile (the scripted one).
// So titles, counts, memory, selecting and closing come from the tab strip; URLs are optional extras.

struct TabInfo: Equatable {
    var windowID: UInt32
    var index: Int
    var title: String
    var memoryMB: Double? = nil
    var memoryHigh = false
    var active = false
    var audible = false
    var muted = false
    var pinned = false
    var url: String? = nil
    var discarded = false
    var heapMB: Double? = nil         // JS heap only (CDP); never presented as the tab's memory
    var extTabID: String? = nil       // CDP target id when the data came from remote debugging
    var extWindowID: Int? = nil
    var instance: String? = nil       // CDP browser context (one per profile)
    var note: String? = nil           // a row that stands for a window whose tabs cannot be read: the reason
    var key: String { "\(windowID)#\(index)" }
    var host: String? { TabLogic.host(url) }
}

struct TabEntry: Equatable {
    var tab: TabInfo
    var windowTitle: String
    var profileName: String
    var browserID: String
    var windowZ: Int
}

enum TabSort: String, CaseIterable { case memory, window, title }
enum TabGroupBy: String, CaseIterable { case profile, window, none }
enum WindowSort: String, CaseIterable {
    case profile, recent, title, memory, tabs
    var label: String {
        switch self { case .profile: return "Profile"; case .recent: return "Most recently used"; case .title: return "Title"
                      case .memory: return "Memory (high to low)"; case .tabs: return "Tab count" }
    }
}

enum TabTitleParser {
    struct Parsed: Equatable { var title: String; var memoryMB: Double?; var high: Bool; var audible: Bool; var muted: Bool; var pinned: Bool }

    static func megabytes(_ number: String, unit: String) -> Double? {
        guard let v = Double(number.replacingOccurrences(of: ",", with: "")) else { return nil }
        switch unit.uppercased() { case "KB": return v / 1024; case "MB": return v; case "GB": return v * 1024; default: return nil }
    }

    /// Splits Chrome's tab accessible name into the page title and the metadata Chrome appends.
    static func parse(_ ax: String) -> Parsed {
        var s = ax
        var mem: Double? = nil, high = false, audible = false, muted = false, pinned = false
        if let r = s.range(of: #" - (High memory usage|Memory usage) - ([\d.,]+) ?(KB|MB|GB)$"#, options: .regularExpression) {
            let tail = String(s[r])
            high = tail.contains("High")
            let parts = tail.components(separatedBy: " - ")
            if let last = parts.last {
                let m = last.split(separator: " ", maxSplits: 1).map(String.init)
                if m.count == 2 { mem = megabytes(m[0], unit: m[1]) } else if let rr = last.range(of: #"(KB|MB|GB)$"#, options: .regularExpression) {
                    mem = megabytes(String(last[..<rr.lowerBound]), unit: String(last[rr]))
                }
            }
            s.removeSubrange(r)
        }
        // state markers Chrome adds after the title, e.g. "Title - Audio playing" / "Title, Pinned"
        var changed = true
        while changed {
            changed = false
            for (marker, set) in [("Audio playing", 0), ("Audio muted", 1), ("Pinned", 2)] {
                for sep in [" - ", ", "] where s.hasSuffix(sep + marker) && s.count > marker.count + sep.count {
                    s = String(s.dropLast(marker.count + sep.count))
                    if set == 0 { audible = true } else if set == 1 { muted = true } else { pinned = true }
                    changed = true
                }
            }
        }
        return Parsed(title: s, memoryMB: mem, high: high, audible: audible, muted: muted, pinned: pinned)
    }
}

enum TabLogic {
    static func host(_ url: String?) -> String? {
        guard let url, let u = URL(string: url) else { return nil }
        if let h = u.host?.lowercased() { return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
        if let s = u.scheme { return s + "://" + (url.components(separatedBy: "//").last?.components(separatedBy: "/").first ?? "") }
        return nil
    }

    static func normalizedURL(_ url: String) -> String {
        var u = url.trimmingCharacters(in: .whitespaces)
        if let i = u.firstIndex(of: "#") { u = String(u[..<i]) }
        while u.hasSuffix("/") { u.removeLast() }
        return u.lowercased()
    }

    /// Indices (in `tabs`) of tabs that are duplicates of another tab in the same list. Only tabs whose URL is known
    /// are compared. The kept tab of each set is the pinned one, else the active one, else the first.
    static func duplicates(_ tabs: [TabInfo]) -> [Int] {
        var sets: [String: [Int]] = [:]
        for (i, t) in tabs.enumerated() {
            guard let u = t.url, !u.isEmpty, !u.hasPrefix("chrome://newtab"), !u.hasPrefix("about:blank") else { continue }
            sets[normalizedURL(u), default: []].append(i)
        }
        var out: [Int] = []
        for (_, idx) in sets where idx.count > 1 {
            let keep = idx.first { tabs[$0].pinned } ?? idx.first { tabs[$0].active } ?? idx[0]
            out += idx.filter { $0 != keep }
        }
        return out.sorted()
    }

    static func sort(_ e: [TabEntry], by s: TabSort) -> [TabEntry] {
        switch s {
        case .memory:
            return e.sorted { a, b in
                switch (a.tab.memoryMB, b.tab.memoryMB) {
                case let (x?, y?): if x != y { return x > y }
                case (_?, nil): return true
                case (nil, _?): return false
                default: break
                }
                return (a.windowZ, a.tab.windowID, a.tab.index) < (b.windowZ, b.tab.windowID, b.tab.index)
            }
        case .window: return e.sorted { ($0.windowZ, $0.tab.windowID, $0.tab.index) < ($1.windowZ, $1.tab.windowID, $1.tab.index) }
        case .title: return e.sorted {
            let c = $0.tab.title.localizedCaseInsensitiveCompare($1.tab.title)
            return c != .orderedSame ? c == .orderedAscending : ($0.tab.windowID, $0.tab.index) < ($1.tab.windowID, $1.tab.index) }
        }
    }

    static func filter(_ e: [TabEntry], query: String) -> [TabEntry] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if words.isEmpty { return e }
        return e.filter { x in
            let hay = (x.tab.title + " " + (x.tab.url ?? "") + " " + x.profileName + " " + x.windowTitle).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }

    struct TabGroup: Equatable { var key: String; var title: String; var entries: [TabEntry] }

    /// Groups keep the order of first appearance in `e` (so the sort order decides the order of the groups too).
    static func group(_ e: [TabEntry], by g: TabGroupBy) -> [TabGroup] {
        if g == .none { return [TabGroup(key: "all", title: "All tabs", entries: e)] }
        var order: [String] = [], map: [String: TabGroup] = [:]
        for x in e {
            let key = g == .profile ? "\(x.browserID)/\(x.profileName)" : "w\(x.tab.windowID)"
            let title = g == .profile ? x.profileName : (x.windowTitle.isEmpty ? "Window" : x.windowTitle)
            if map[key] == nil { order.append(key); map[key] = TabGroup(key: key, title: title, entries: []) }
            map[key]!.entries.append(x)
        }
        return order.compactMap { map[$0] }
    }

    static func entries(windows: [WindowItem], tabs: [UInt32: [TabInfo]], profileName: (WindowItem) -> String) -> [TabEntry] {
        var out: [TabEntry] = []
        for w in windows {
            for t in tabs[w.id] ?? [] {
                out.append(TabEntry(tab: t, windowTitle: w.pageTitle, profileName: profileName(w), browserID: w.browserID, windowZ: w.zIndex))
            }
        }
        return out
    }

    // MARK: window memory

    struct WindowMemory: Equatable { var mb: Double?; var known: Int; var total: Int
        var complete: Bool { known == total && total > 0 }
    }
    /// Sum of the tab figures Chrome reports. Partial sums are marked incomplete, nothing is invented for tabs without a figure.
    static func windowMemory(_ tabs: [TabInfo]) -> WindowMemory {
        let known = tabs.compactMap(\.memoryMB)
        return WindowMemory(mb: known.isEmpty ? nil : known.reduce(0, +), known: known.count, total: tabs.count)
    }

    static func formatMB(_ mb: Double) -> String {
        if mb >= 1024 { return String(format: "%.1f GB", mb / 1024) }
        if mb >= 10 { return "\(Int(mb.rounded())) MB" }
        return String(format: "%.1f MB", mb)
    }
    static func memoryLabel(_ m: WindowMemory) -> String? {
        guard let mb = m.mb else { return nil }
        return (m.complete ? "" : "≥ ") + formatMB(mb)
    }

    // MARK: window sorting

    static func sortWindows(_ w: [WindowItem], by s: WindowSort) -> [WindowItem] {
        switch s {
        case .profile, .recent: return w.sorted { ($0.zIndex, $0.id) < ($1.zIndex, $1.id) }
        case .title: return w.sorted {
            let c = $0.pageTitle.localizedCaseInsensitiveCompare($1.pageTitle)
            return c != .orderedSame ? c == .orderedAscending : $0.id < $1.id }
        case .memory: return w.sorted { a, b in
            switch (a.memoryMB, b.memoryMB) {
            case let (x?, y?): if x != y { return x > y }
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            return (a.zIndex, a.id) < (b.zIndex, b.id) }
        case .tabs: return w.sorted { a, b in
            switch (a.tabCount, b.tabCount) {
            case let (x?, y?): if x != y { return x > y }
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            return (a.zIndex, a.id) < (b.zIndex, b.id) }
        }
    }

    // MARK: matching AppleScript windows to tab-strip windows

    /// AppleScript windows only expose one profile and use Chrome's own ids. A script window is matched to a tab-strip
    /// window when their tab title sequences are identical (the strip's titles are first cleaned of memory text).
    static func matchScriptWindow(stripTitles: [String], script: [[String]]) -> Int? {
        let hits = script.indices.filter { script[$0] == stripTitles }
        return hits.count == 1 ? hits[0] : nil
    }
}

// MARK: - Confirmation text

struct ConfirmPlan: Equatable {
    var title: String
    var message: String
    var destructive: String
    var details: [String]
}

enum Confirm {
    static let caution = "Unsaved form data and downloads in progress may be lost. Chrome may still ask you before it closes."
    static func n(_ c: Int, _ one: String, _ many: String? = nil) -> String { c == 1 ? "1 \(one)" : "\(c) \(many ?? one + "s")" }

    static func tabs(count: Int, windows: Int) -> ConfirmPlan {
        ConfirmPlan(title: "Close \(n(count, "tab"))?",
                    message: "\(n(count, "tab")) in \(n(windows, "window")) will be closed. \(caution)",
                    destructive: "Close \(n(count, "tab"))", details: [])
    }
    static func window(tabs: Int, name: String?) -> ConfirmPlan {
        ConfirmPlan(title: "Close this window?",
                    message: "The window\(name.map { " “\($0)”" } ?? "") and its \(n(tabs, "tab")) will be closed. \(caution)",
                    destructive: "Close window", details: [])
    }
    static func profile(name: String, windows: Int, tabs: Int) -> ConfirmPlan {
        ConfirmPlan(title: "Close all windows of “\(name)”?",
                    message: "\(n(windows, "window")) with \(n(tabs, "tab")) in the profile “\(name)” will be closed. \(caution)",
                    destructive: "Close \(n(windows, "window"))", details: [])
    }
    static func quit(browser: String, windows: Int, tabs: Int) -> ConfirmPlan {
        ConfirmPlan(title: "Quit \(browser)?",
                    message: "\(browser) will quit, closing \(n(windows, "window")) with \(n(tabs, "tab")) in every profile. \(caution) Chrome is asked to quit normally, never forced.",
                    destructive: "Quit \(browser)", details: [])
    }
}

// MARK: - Undo

struct UndoEntry: Equatable {
    var id: Int
    var title: String
    var url: String?
    var windowID: UInt32
    var at: Double
}

struct UndoStack {
    static let lifetime: Double = 8
    private(set) var entries: [UndoEntry] = []
    private var nextID = 1

    mutating func push(title: String, url: String?, windowID: UInt32, now: Double) -> UndoEntry {
        let e = UndoEntry(id: nextID, title: title, url: url, windowID: windowID, at: now)
        nextID += 1
        entries.append(e)
        entries = entries.filter { now - $0.at < Self.lifetime }
        return e
    }
    /// The entry the toast offers: the most recent one that has not expired.
    func current(now: Double) -> UndoEntry? { entries.last { now - $0.at < Self.lifetime } }
    mutating func take(now: Double) -> UndoEntry? {
        guard let e = current(now: now) else { return nil }
        entries.removeAll { $0.id == e.id }
        return e
    }
    func remaining(now: Double) -> Double { max(0, Self.lifetime - (now - (entries.last?.at ?? now))) }
    mutating func prune(now: Double) { entries = entries.filter { now - $0.at < Self.lifetime } }
}

// MARK: - Processes

enum ProcKind: Equatable, Hashable {
    case browser, gpu, renderer, extensionRenderer, utility(String), crashpad, other
    var label: String {
        switch self {
        case .browser: return "Browser"
        case .gpu: return "GPU"
        case .renderer: return "Renderer"
        case .extensionRenderer: return "Extension"
        case .utility(let s): return s.isEmpty ? "Utility" : s
        case .crashpad: return "Crash handler"
        case .other: return "Other"
        }
    }
    /// Header buckets
    var bucket: String {
        switch self {
        case .browser: return "browser"
        case .gpu: return "GPU"
        case .renderer: return "renderers"
        case .extensionRenderer: return "extensions"
        default: return "other"
        }
    }
}

struct ProcInfo: Equatable {
    var pid: Int32
    var kind: ProcKind
    var footprintMB: Double
    var app: String          // "Google Chrome"
    var clientID: String? = nil
}

enum ProcessClassifier {
    static func classify(args: [String]) -> (ProcKind, clientID: String?) {
        func val(_ k: String) -> String? { args.first { $0.hasPrefix(k + "=") }.map { String($0.dropFirst(k.count + 1)) } }
        let client = val("--renderer-client-id")
        guard let type = val("--type") else { return (.browser, nil) }
        switch type {
        case "renderer": return (args.contains("--extension-process") ? .extensionRenderer : .renderer, client)
        case "gpu-process": return (.gpu, nil)
        case "utility":
            let sub = (val("--utility-sub-type") ?? "").components(separatedBy: ".").last(where: { !$0.isEmpty && $0 != "mojom" }) ?? ""
            let pretty = sub.replacingOccurrences(of: "Service", with: " service").replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            return (.utility(pretty.trimmingCharacters(in: .whitespaces)), nil)
        case "crashpad-handler": return (.crashpad, nil)
        default: return (.other, nil)
        }
    }

    struct Totals: Equatable { var total: Double; var byBucket: [(String, Double)]
        static func == (a: Totals, b: Totals) -> Bool { a.total == b.total && a.byBucket.map(\.0) == b.byBucket.map(\.0) && a.byBucket.map(\.1) == b.byBucket.map(\.1) }
    }
    static func totals(_ p: [ProcInfo]) -> Totals {
        var by: [String: Double] = [:]
        for x in p { by[x.kind.bucket, default: 0] += x.footprintMB }
        let order = ["renderers", "browser", "GPU", "extensions", "other"]
        return Totals(total: p.reduce(0) { $0 + $1.footprintMB }, byBucket: order.compactMap { k in by[k].map { (k, $0) } })
    }
    static func sorted(_ p: [ProcInfo]) -> [ProcInfo] { p.sorted { $0.footprintMB != $1.footprintMB ? $0.footprintMB > $1.footprintMB : $0.pid < $1.pid } }
}

// MARK: - Tab list layout

struct TabListLayout: Equatable {
    var headerFrames: [CGRect]
    var tabFrames: [CGRect]          // flattened in group order
    var contentHeight: CGFloat
}

enum TabListMath {
    /// One row per tab under a header per group (y grows downward).
    static func list(counts: [Int], width: CGFloat, rowHeight: CGFloat, headerHeight: CGFloat, gap: CGFloat, inset: CGFloat) -> TabListLayout {
        var y = inset
        var headers: [CGRect] = [], rows: [CGRect] = []
        for (gi, n) in counts.enumerated() {
            if gi > 0 { y += 12 }
            headers.append(CGRect(x: inset, y: y, width: width - 2 * inset, height: headerHeight))
            y += headerHeight + 4
            for _ in 0..<n { rows.append(CGRect(x: inset, y: y, width: width - 2 * inset, height: rowHeight)); y += rowHeight + gap }
        }
        return TabListLayout(headerFrames: headers, tabFrames: rows, contentHeight: y + inset)
    }

    /// Fixed-size cells flowing in columns under a header per group; the cell width stretches to fill the row.
    static func gallery(counts: [Int], width: CGFloat, minCell: CGFloat, cellHeight: CGFloat, headerHeight: CGFloat, gap: CGFloat, inset: CGFloat) -> TabListLayout {
        let usable = max(minCell, width - 2 * inset)
        let cols = max(1, Int((usable + gap) / (minCell + gap)))
        let cw = (usable - CGFloat(cols - 1) * gap) / CGFloat(cols)
        var y = inset
        var headers: [CGRect] = [], cells: [CGRect] = []
        for (gi, n) in counts.enumerated() {
            if gi > 0 { y += 14 }
            headers.append(CGRect(x: inset, y: y, width: usable, height: headerHeight))
            y += headerHeight + 6
            for k in 0..<n {
                cells.append(CGRect(x: inset + CGFloat(k % cols) * (cw + gap), y: y + CGFloat(k / cols) * (cellHeight + gap), width: cw, height: cellHeight))
            }
            if n > 0 { y += CGFloat((n + cols - 1) / cols) * (cellHeight + gap) - gap }
        }
        return TabListLayout(headerFrames: headers, tabFrames: cells, contentHeight: y + inset)
    }
}
