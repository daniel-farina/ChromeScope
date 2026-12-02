import Foundation
import CoreGraphics

// Pure merge of the two tab sources and the coverage report. Unit tested by scripts/test.sh.
//
//  * Accessibility (Chrome's tab strip): works for windows on the current Space (and minimized ones); gives titles,
//    Chrome's per-tab memory figure, select and close. It cannot see windows on other Spaces, and app/popup windows
//    have no tab strip at all.
//  * Chrome DevTools Protocol (optional, opt-in, Chrome 144+ "Allow remote debugging"): every page of every profile on
//    any Space, with titles, URLs and window bounds; no memory figure (at most the JS heap) and no tab order or
//    active-tab flag.
// CDP is the source of truth for the tab list, Accessibility supplies memory figures, order and the active tab.

struct ExtTab: Equatable {
    var id: String                   // CDP target id
    var index: Int
    var title: String
    var url: String?
    var pinned = false, audible = false, muted = false, discarded = false, active = false
}

struct ExtWindow: Equatable {
    var instance: String
    var id: Int
    var frame: CGRect
    var state: String
    var type: String
    var incognito: Bool
    var tabs: [ExtTab]
    var activeTitle: String { tabs.first { $0.active }?.title ?? tabs.first?.title ?? "" }
}

enum AXRead: Equatable {
    case tabs([TabInfo])
    case noTabStrip(String)      // the window is visible to Accessibility but has no tab strip (app or popup window)
    case notVisible              // not visible to Accessibility (other Space, hidden)
}

enum TabSourceKind: String { case accessibility, helper, both    // helper = Chrome DevTools Protocol
    var label: String { switch self { case .accessibility: return "Accessibility"; case .helper: return "remote debugging"; case .both: return "remote debugging + Accessibility" } } }

enum CoverageStatus: Equatable {
    case readable(Int, TabSourceKind)
    case noTabStrip(String)
    case unreadable(String)
    var tabCount: Int? { if case .readable(let n, _) = self { return n }; return nil }
}

struct MergeResult: Equatable {
    var tabs: [UInt32: [TabInfo]] = [:]
    var status: [UInt32: CoverageStatus] = [:]
    var extraWindows: [WindowItem] = []             // windows only the helper knows about
    var instanceProfile: [String: String] = [:]     // helper instance -> profile directory
    var profileForWindow: [UInt32: String] = [:]    // profiles learned through the helper for windows that had none
}

enum TabMerge {
    static let syntheticBase: UInt32 = 0x8000_0000
    static let otherSpace = "other Space: not visible to Accessibility"
    static let helperHint = "allow remote debugging in Chrome or switch Space"

    private static func close(_ a: CGRect, _ b: CGRect, tol: CGFloat = 4) -> Bool {
        abs(a.minX - b.minX) <= tol && abs(a.minY - b.minY) <= tol && abs(a.width - b.width) <= tol && abs(a.height - b.height) <= tol
    }

    /// ext window index -> CG window id. Frame first (screen coordinates agree), the active tab title breaks ties and
    /// is the fallback for windows whose frame does not match (minimized, other Space). Each window is used once.
    static func matchWindows(ext: [ExtWindow], windows: [WindowItem]) -> [Int: UInt32] {
        let cands = windows.filter { $0.kind == .browser }
        var used = Set<UInt32>(), out: [Int: UInt32] = [:]
        // pass 1: unique frame matches; pass 2: title tie-breaks and fallbacks
        for pass in 0..<2 {
            for (i, e) in ext.enumerated() where out[i] == nil {
                let byFrame = cands.filter { !used.contains($0.id) && close($0.frame, e.frame) }
                var pick: UInt32? = nil
                if byFrame.count == 1 { pick = byFrame[0].id }
                else if pass == 1 {
                    let t = TabTitleParser.parse(e.activeTitle).title
                    let pool = byFrame.isEmpty ? cands.filter { !used.contains($0.id) } : byFrame
                    let byTitle = pool.filter { $0.pageTitle == t || $0.pageTitle == e.activeTitle }
                    if byTitle.count == 1 { pick = byTitle[0].id }
                }
                if let p = pick { out[i] = p; used.insert(p) }
            }
        }
        return out
    }

    static func tabs(from e: ExtWindow, windowID: UInt32) -> [TabInfo] {
        e.tabs.enumerated().map { i, t in
            TabInfo(windowID: windowID, index: i, title: t.title, memoryMB: nil, memoryHigh: false, active: t.active, audible: t.audible,
                    muted: t.muted, pinned: t.pinned, url: t.url, discarded: t.discarded, extTabID: t.id, extWindowID: e.id, instance: e.instance)
        }
    }

    /// Copies Chrome's memory figures from the Accessibility tab list onto the helper's tab list (same window), matching
    /// by title in order, so identical titles pair up one to one.
    static func fillMemory(_ tabs: inout [TabInfo], from ax: [TabInfo]) {
        var pool = ax
        for i in tabs.indices {
            if let k = pool.firstIndex(where: { $0.title == tabs[i].title }) {
                tabs[i].memoryMB = pool[k].memoryMB
                tabs[i].memoryHigh = pool[k].memoryHigh
                pool.remove(at: k)
            }
        }
    }

    /// CDP has no tab order and no active-tab flag. When Accessibility read the same window, use its order and its
    /// selected tab; tabs it does not know (different title) follow in CDP order.
    static func reorder(_ tabs: inout [TabInfo], like ax: [TabInfo]) {
        var pool = tabs, ordered: [TabInfo] = []
        for a in ax {
            if let k = pool.firstIndex(where: { $0.title == a.title }) { var t = pool.remove(at: k); t.active = a.active; t.pinned = t.pinned || a.pinned; ordered.append(t) }
        }
        ordered += pool
        for i in ordered.indices { ordered[i].index = i }
        tabs = ordered
    }

    static func merge(ax: [UInt32: AXRead], windows: [WindowItem], ext: [ExtWindow], knownInstances: [String: String] = [:]) -> MergeResult {
        var r = MergeResult()
        let match = matchWindows(ext: ext, windows: windows)
        var votes: [String: [String: Int]] = [:]
        for (i, id) in match { if let d = windows.first(where: { $0.id == id })?.profileDir { votes[ext[i].instance, default: [:]][d, default: 0] += 1 } }
        r.instanceProfile = knownInstances
        for (inst, v) in votes {
            let top = v.sorted { $0.value > $1.value }
            if top.count == 1 || top[0].value > top[1].value { r.instanceProfile[inst] = top[0].key }
        }
        let matchedExt = Dictionary(uniqueKeysWithValues: match.map { ($1, $0) })     // cg id -> ext index
        for w in windows where w.kind == .browser {
            let a = ax[w.id]
            if let ei = matchedExt[w.id] {
                var list = tabs(from: ext[ei], windowID: w.id)
                var src = TabSourceKind.helper
                if case .tabs(let axTabs)? = a { fillMemory(&list, from: axTabs); reorder(&list, like: axTabs); src = .both }
                r.tabs[w.id] = list
                r.status[w.id] = .readable(list.count, src)
                if w.profileDir == nil, let d = r.instanceProfile[ext[ei].instance] { r.profileForWindow[w.id] = d }
                continue
            }
            switch a {
            case .tabs(let list)?: r.tabs[w.id] = list; r.status[w.id] = .readable(list.count, .accessibility)
            case .noTabStrip(let why)?: r.status[w.id] = .noTabStrip(why)
            case .notVisible?, nil: r.status[w.id] = .unreadable(otherSpace)
            }
        }
        // windows only the helper knows about
        for (i, e) in ext.enumerated() where match[i] == nil {
            let id = syntheticBase | UInt32(truncatingIfNeeded: e.id & 0x7FFF_FFFF)
            let title = TabTitleParser.parse(e.activeTitle).title
            var item = WindowItem(id: id, pid: 0, browserID: BrowserDef.all[0].bundleID, kind: .browser, appName: BrowserDef.all[0].name,
                                  rawTitle: title, pageTitle: title, profileDir: r.instanceProfile[e.instance], profileLabel: e.incognito ? "Incognito" : nil,
                                  minimized: e.state == "minimized", onScreen: false, zIndex: 5000 + i, tabCount: e.tabs.count, frame: e.frame)
            item.profileNote = item.profileDir == nil && !e.incognito ? "profile of this helper not known yet" : nil
            r.extraWindows.append(item)
            r.tabs[id] = tabs(from: e, windowID: id)
            r.status[id] = .readable(e.tabs.count, .helper)
        }
        return r
    }

    // MARK: coverage

    struct Coverage: Equatable {
        var text: String
        var hasGaps: Bool
        var unreadable: [(WindowItem, String)]
        static func == (a: Coverage, b: Coverage) -> Bool { a.text == b.text && a.hasGaps == b.hasGaps && a.unreadable.map { $0.0.id } == b.unreadable.map { $0.0.id } }
    }

    /// "Work: 3 tabs · Personal: 23 tabs · Other windows: not readable (other Space) — enable the helper extension or switch Space"
    static func coverage(windows: [WindowItem], status: [UInt32: CoverageStatus], profileName: (WindowItem) -> String, helperConnected: Bool) -> Coverage {
        var order: [String] = [], tabs: [String: Int] = [:], unread: [String: Int] = [:], reasons: [String: Set<String>] = [:], noStrip = 0
        var list: [(WindowItem, String)] = []
        for w in windows where w.kind == .browser {
            let name = profileName(w)
            if !order.contains(name) { order.append(name) }
            switch status[w.id] {
            case .readable(let n, _)?: tabs[name, default: 0] += n
            case .noTabStrip?: noStrip += 1
            case .unreadable(let why)?:
                unread[name, default: 0] += 1
                reasons[name, default: []].insert(why.components(separatedBy: ":").first ?? why)
                list.append((w, why))
            case nil: break
            }
        }
        var parts: [String] = []
        for n in order.sorted(by: { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }) {
            var s = "\(n): "
            if let t = tabs[n] { s += "\(t) tab\(t == 1 ? "" : "s")" }
            if let u = unread[n] {
                let why = (reasons[n] ?? []).sorted().joined(separator: ", ")
                s += (tabs[n] != nil ? " + " : "") + "\(u) window\(u == 1 ? "" : "s") not readable (\(why))"
            }
            if tabs[n] == nil && unread[n] == nil { s += "no tab strip" }
            parts.append(s)
        }
        var text = parts.joined(separator: "  ·  ")
        let gaps = !list.isEmpty
        if gaps && !helperConnected { text += " — \(helperHint)" }
        if noStrip > 0 { text += "  ·  \(noStrip) app/popup window\(noStrip == 1 ? "" : "s") without tabs" }
        return Coverage(text: text, hasGaps: gaps, unreadable: list)
    }

    /// Entries for windows whose tabs cannot be read, so they are never silently omitted from the tab list.
    static func noteTabs(for list: [(WindowItem, String)]) -> [UInt32: TabInfo] {
        var out: [UInt32: TabInfo] = [:]
        for (w, why) in list {
            var t = TabInfo(windowID: w.id, index: -1, title: w.pageTitle.isEmpty ? "Window" : w.pageTitle)
            t.note = "Tabs not readable: \(why)"
            out[w.id] = t
        }
        return out
    }
}
