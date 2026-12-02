import Foundation

// Pure logic that gives Chrome's processes human names: Chrome's own Task Manager rows (read through Accessibility on
// user request), value matching against Chrome's per-tab memory figures, grouping and filtering for the Processes view.
// Unit tested by scripts/test.sh. Nothing here ever guesses silently: every identity carries a confidence and a reason.

enum TaskKind: String, Equatable {
    case browser, gpu, tab, subframe, extensionTask, background, serviceWorker, utility, worker, app, spare, other
    var label: String {
        switch self {
        case .browser: return "Browser"; case .gpu: return "GPU"; case .tab: return "Tab"; case .subframe: return "Subframe"
        case .extensionTask: return "Extension"; case .background: return "Background page"; case .serviceWorker: return "Service worker"
        case .utility: return "Utility"; case .worker: return "Worker"; case .app: return "App"; case .spare: return "Spare renderer"; case .other: return "Other"
        }
    }
}

struct TaskRow: Equatable {
    var kind: TaskKind
    var detail: String            // tab title, extension name, site, service name
    var memoryMB: Double?
    var pid: Int32?
    var raw: String
}

enum TaskManagerTable {
    /// "84,812K" / "1.2 GB" / "512 MB" -> MB. Chrome's Task Manager shows kilobytes with a K suffix.
    static func memoryMB(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        guard let r = t.range(of: #"^([0-9]+(?:\.[0-9]+)?)\s*(K|KB|M|MB|G|GB)?$"#, options: .regularExpression) else { return nil }
        let body = String(t[r])
        let digits = body.prefix { $0.isNumber || $0 == "." }
        guard let v = Double(digits) else { return nil }
        let unit = body.dropFirst(digits.count).trimmingCharacters(in: .whitespaces).uppercased()
        switch unit { case "G", "GB": return v * 1024; case "M", "MB": return v; default: return v / 1024 }
    }

    static func classify(_ name: String) -> (TaskKind, String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n == "Browser" { return (.browser, "") }
        if n == "GPU Process" || n == "GPU process" { return (.gpu, "") }
        if n == "Spare Renderer" || n == "Spare renderer" { return (.spare, "") }
        let prefixes: [(String, TaskKind)] = [("Tab: ", .tab), ("Subframe: ", .subframe), ("Extension: ", .extensionTask), ("Background Page: ", .background),
                                              ("Service Worker: ", .serviceWorker), ("Utility: ", .utility), ("Dedicated Worker: ", .worker),
                                              ("Shared Worker: ", .worker), ("App: ", .app), ("Prerender: ", .tab)]
        for (p, k) in prefixes where n.hasPrefix(p) { return (k, String(n.dropFirst(p.count))) }
        return (.other, n)
    }

    /// Rows of Chrome's Task Manager table. Columns are found by header text; without headers the first column is the
    /// task name and the second the memory footprint.
    static func parse(headers: [String], rows: [[String]]) -> [TaskRow] {
        func col(_ needles: [String], default d: Int?) -> Int? {
            headers.firstIndex { h in needles.contains { h.localizedCaseInsensitiveContains($0) } } ?? d
        }
        let nameCol = col(["task"], default: 0) ?? 0
        let memCol = col(["memory"], default: headers.isEmpty ? 1 : nil)
        let pidCol = col(["process id", "pid"], default: nil)
        return rows.compactMap { r in
            guard r.indices.contains(nameCol), !r[nameCol].isEmpty else { return nil }
            let (k, d) = classify(r[nameCol])
            let mem = memCol.flatMap { r.indices.contains($0) ? memoryMB(r[$0]) : nil }
            let pid = pidCol.flatMap { r.indices.contains($0) ? Int32(r[$0].trimmingCharacters(in: .whitespaces)) : nil }
            return TaskRow(kind: k, detail: d, memoryMB: mem, pid: pid, raw: r[nameCol])
        }
    }
}

enum Confidence: String, Equatable {
    case matched      // Chrome itself said which process this is
    case probable     // matched by name and memory, not by process id
    case ambiguous    // several tabs share the title
    case unknown
    var label: String { switch self { case .matched: return "matched"; case .probable: return "probable"; case .ambiguous: return "ambiguous"; case .unknown: return "unknown" } }
}

struct ProcIdentity: Equatable {
    var pid: Int32
    var name: String
    var kind: String
    var profile: String? = nil
    var windowTitle: String? = nil
    var tabTitle: String? = nil
    var windowID: UInt32? = nil
    var tabKey: String? = nil
    var confidence: Confidence
    var reason: String
    var sharedBy = 1                  // tabs served by this process, when known
}

enum ProcessIdentifier {
    static func norm(_ t: String) -> String {
        t.lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    static func site(_ s: String) -> String { TabLogic.host(s) ?? s }

    /// Chrome's Task Manager rows -> identities. With a Process ID column the match is exact. Without one, a row is
    /// matched to a process by memory (unique within a small tolerance) and marked "probable".
    static func fromTaskManager(procs: [ProcInfo], rows: [TaskRow], tabs: [TabEntry]) -> [Int32: ProcIdentity] {
        var out: [Int32: ProcIdentity] = [:]
        let withPID = rows.filter { $0.pid != nil }
        func tabInfo(_ title: String, base: inout ProcIdentity) {
            let hits = tabs.filter { $0.tab.note == nil && norm($0.tab.title) == norm(title) }
            base.tabTitle = title
            if hits.count == 1, let h = hits.first {
                base.profile = h.profileName; base.windowTitle = h.windowTitle; base.windowID = h.tab.windowID; base.tabKey = h.tab.key
            } else if hits.count > 1 {
                base.confidence = .ambiguous
                base.reason = "\(hits.count) tabs share this title (profiles: " + Array(Set(hits.map(\.profileName))).sorted().joined(separator: ", ") + ")"
            } else {
                base.reason += (base.reason.isEmpty ? "" : "; ") + "tab not in ChromeScope's lists"
            }
        }
        func identity(for row: TaskRow, pid: Int32, conf: Confidence, reason: String) -> ProcIdentity {
            var id = ProcIdentity(pid: pid, name: row.detail.isEmpty ? row.kind.label : row.detail, kind: row.kind.label, confidence: conf, reason: reason)
            switch row.kind {
            case .tab: tabInfo(row.detail, base: &id)
            case .subframe, .serviceWorker, .worker: id.name = site(row.detail)
            case .extensionTask, .background: id.name = row.detail
            case .utility: id.name = row.detail
            default: break
            }
            return id
        }
        if !withPID.isEmpty {
            for (pid, rs) in Dictionary(grouping: withPID, by: { $0.pid! }) {
                let tabRows = rs.filter { $0.kind == .tab }
                var id = identity(for: tabRows.first ?? rs[0], pid: pid, conf: .matched, reason: "from Chrome's Task Manager (process id)")
                if tabRows.count > 1 {
                    id.sharedBy = tabRows.count
                    if id.confidence == .matched { id.reason = "shared by \(tabRows.count) tabs, from Chrome's Task Manager (process id)" }
                }
                out[pid] = id
            }
            return out
        }
        // no Process ID column: unique memory matches only
        for row in rows {
            guard let mem = row.memoryMB else { continue }
            let tol = max(mem * 0.02, 8)
            let cands = procs.filter { abs($0.footprintMB - mem) <= tol }
            let rival = rows.filter { r in r.memoryMB.map { abs($0 - mem) <= tol } ?? false }
            if cands.count == 1, rival.count == 1, out[cands[0].pid] == nil {
                out[cands[0].pid] = identity(for: row, pid: cands[0].pid, conf: .probable, reason: "name and memory matched (no Process ID column): \(TabLogic.formatMB(mem)) vs \(TabLogic.formatMB(cands[0].footprintMB))")
            }
        }
        return out
    }

    /// Renderer processes whose footprint is close to exactly one tab's Chrome memory figure (and the other way round).
    static func fromValues(procs: [ProcInfo], tabs: [TabEntry]) -> [Int32: ProcIdentity] {
        let renderers = procs.filter { $0.kind == .renderer }
        let figs = tabs.filter { $0.tab.note == nil && $0.tab.memoryMB != nil }
        var out: [Int32: ProcIdentity] = [:]
        for t in figs {
            let m = t.tab.memoryMB!
            let tol = max(m * 0.03, 6)
            let ps = renderers.filter { abs($0.footprintMB - m) <= tol }
            guard ps.count == 1 else { continue }
            let p = ps[0]
            let rivals = figs.filter { abs(($0.tab.memoryMB ?? -1e9) - p.footprintMB) <= max(($0.tab.memoryMB ?? 0) * 0.03, 6) }
            guard rivals.count == 1 else { continue }
            out[p.pid] = ProcIdentity(pid: p.pid, name: t.tab.title, kind: "Tab", profile: t.profileName, windowTitle: t.windowTitle, tabTitle: t.tab.title,
                                      windowID: t.tab.windowID, tabKey: t.tab.key, confidence: .probable,
                                      reason: "footprint \(TabLogic.formatMB(p.footprintMB)) is the only one near Chrome's figure of \(TabLogic.formatMB(m)) for this tab")
        }
        return out
    }

    /// Stronger information replaces weaker; "matched" is never replaced by a guess.
    static func merge(_ base: [Int32: ProcIdentity], _ stronger: [Int32: ProcIdentity]) -> [Int32: ProcIdentity] {
        var o = base
        for (k, v) in stronger {
            if let b = o[k], b.confidence == .matched, v.confidence != .matched { continue }
            o[k] = v
        }
        return o
    }
}

// MARK: - Rows, grouping, filtering for the Processes view

enum ProcGroupBy: String, CaseIterable { case none, profile, window, type
    var label: String { switch self { case .none: return "None"; case .profile: return "Profile"; case .window: return "Window"; case .type: return "Type" } }
}

struct ProcRow: Equatable {
    var proc: ProcInfo
    var identity: ProcIdentity?
    var typeLabel: String { if let k = identity?.kind { return k }; if case .utility = proc.kind { return "Utility" }; return proc.kind.label }
    /// Best human name: the identity's, else a friendly name from the process type, never a bare client id.
    var name: String {
        if let i = identity, !i.name.isEmpty { return i.name }
        switch proc.kind {
        case .gpu: return "GPU process"
        case .browser: return "Browser process"
        case .utility(let s): return s.isEmpty ? "Utility process" : s
        case .extensionRenderer: return "Extension process"
        case .renderer: return "Renderer (not identified)"
        case .crashpad: return "Crash handler"
        case .other: return "Other process"
        }
    }
    var profile: String? { identity?.profile }
    var confidence: Confidence { identity?.confidence ?? (proc.kind == .renderer || proc.kind == .extensionRenderer ? .unknown : .matched) }
    /// "Profile · Window · Tab" when known, otherwise why it is unknown.
    var detail: String {
        if let i = identity {
            var parts: [String] = []
            if let p = i.profile { parts.append(p) }
            if let w = i.windowTitle, !w.isEmpty { parts.append(w) }
            if let t = i.tabTitle, !t.isEmpty, t != i.name { parts.append(t) }
            if !parts.isEmpty { return parts.joined(separator: " · ") }
            return i.reason
        }
        switch proc.kind {
        case .renderer: return "Chrome does not say which tab this serves. Use “Identify processes”."
        case .extensionRenderer: return "Extension process. Use “Identify processes” to see its name."
        case .gpu: return "Chrome's graphics process"
        case .browser: return "Chrome's main process"
        case .utility: return "Chrome service process"
        default: return ""
        }
    }
    var isTab: Bool { identity?.tabKey != nil }
}

enum ProcGrouping {
    struct Group: Equatable { var title: String; var rows: [ProcRow]; var totalMB: Double }

    static func filter(_ rows: [ProcRow], query: String) -> [ProcRow] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if words.isEmpty { return rows }
        return rows.filter { r in
            let hay = [r.name, r.typeLabel, r.profile ?? "", r.identity?.tabTitle ?? "", r.identity?.windowTitle ?? "", "\(r.proc.pid)"].joined(separator: " ").lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }

    /// Groups keep the order of the largest member first; every group has a total.
    static func group(_ rows: [ProcRow], by g: ProcGroupBy) -> [Group] {
        let sorted = rows.sorted { $0.proc.footprintMB != $1.proc.footprintMB ? $0.proc.footprintMB > $1.proc.footprintMB : $0.proc.pid < $1.proc.pid }
        if g == .none { return [Group(title: "All processes", rows: sorted, totalMB: sorted.reduce(0) { $0 + $1.proc.footprintMB })] }
        var order: [String] = [], map: [String: [ProcRow]] = [:]
        for r in sorted {
            let key: String
            switch g {
            case .profile: key = r.profile ?? "Not tied to a profile"
            case .window: key = r.identity?.windowTitle.flatMap { $0.isEmpty ? nil : $0 } ?? "Not tied to a window"
            case .type: key = r.typeLabel
            case .none: key = ""
            }
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(r)
        }
        // groups of things that are not tied to anything go last
        let tail = order.filter { $0.hasPrefix("Not tied to") }
        return (order.filter { !$0.hasPrefix("Not tied to") } + tail).map { Group(title: $0, rows: map[$0]!, totalMB: map[$0]!.reduce(0) { $0 + $1.proc.footprintMB }) }
    }
}
