import Foundation

// Identifies the profile of a window from the TITLES of the tabs in each profile's session files.
//
// Privacy: only tab titles are kept, in memory, as normalised strings. URLs are skipped by length without being read
// into any value, page state, history, cookies, form data and everything else in the files are ignored, and callers
// work on a temporary copy that is deleted right after parsing. Nothing is logged or stored.
//
// Format (Chrome's "SNSS" session files): 8-byte header ("SNSS", int32 version), then commands
// [uint16 size][uint8 id][size-1 payload bytes]. Command 6 (update tab navigation) carries a pickle:
// [int32 pickle size][int32 tab id][int32 navigation index][string url][string16 title]...

struct SessionSnapshot: Equatable {
    var titles: Set<String> = []          // normalised current titles of open tabs
    var activeTitles: Set<String> = []    // those that are the selected tab of their window
    var anyTitles: Set<String> = []       // every navigation-entry title of every open tab (weaker evidence)
    var tabCount = 0                      // tabs with a non-empty title
    var entryCount = 0                    // tabs with any navigation entry (titles can be empty for fresh pages)
}

enum SNSSError: Error, Equatable { case notSNSS, encrypted }

struct ClosedTab: Equatable { var title: String; var url: String; var closedAt: Date?; var windowClosed: Bool }

final class SessionModel {
    /// Only the Recently closed view keeps URLs (it needs them to reopen a tab); title matching never does.
    var keepURLs = false
    private var urls: [Int32: [Int32: String]] = [:]
    private var closedAt: [Int32: Date] = [:]
    private var windowClosedAt: [Int32: Date] = [:]
    private struct Tab { var window: Int32?; var index: Int32?; var navs: [Int32: String] = [:]; var selected: Int32 = -1; var closed = false }
    private var tabs: [Int32: Tab] = [:]
    private var selectedInWindow: [Int32: Int32] = [:]
    private var closedWindows = Set<Int32>()

    static func norm(_ t: String) -> String {
        t.lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func i32(_ d: Data, _ o: Int) -> Int32? {
        guard o >= 0, o + 4 <= d.count else { return nil }
        return Int32(bitPattern: UInt32(d[d.startIndex + o]) | UInt32(d[d.startIndex + o + 1]) << 8 | UInt32(d[d.startIndex + o + 2]) << 16 | UInt32(d[d.startIndex + o + 3]) << 24)
    }

    /// Feeds one session file (Session_* or Tabs_*). Unknown commands are skipped; truncated data ends parsing quietly.
    func feed(_ data: Data) throws {
        guard data.count >= 8, data[data.startIndex] == 0x53, data[data.startIndex + 1] == 0x4E, data[data.startIndex + 2] == 0x53, data[data.startIndex + 3] == 0x53 else { throw SNSSError.notSNSS }
        if Self.i32(data, 4) == 2 { throw SNSSError.encrypted }
        var o = 8
        while o + 3 <= data.count {
            let size = Int(data[data.startIndex + o]) | Int(data[data.startIndex + o + 1]) << 8
            guard size >= 1, o + 2 + size <= data.count else { break }
            let id = data[data.startIndex + o + 2]
            let payload = data.subdata(in: (data.startIndex + o + 3)..<(data.startIndex + o + 2 + size))
            handle(id, payload)
            o += 2 + size
        }
    }

    private func handle(_ id: UInt8, _ p: Data) {
        switch id {
        case 0:   // set tab window: window id, tab id
            if let w = Self.i32(p, 0), let t = Self.i32(p, 4) { tabs[t, default: Tab()].window = w }
        case 2:   // set tab index in window
            if let t = Self.i32(p, 0), let i = Self.i32(p, 4) { tabs[t, default: Tab()].index = i }
        case 5:   // path pruned from back: drop navigations with index >= n
            if let t = Self.i32(p, 0), let n = Self.i32(p, 4), let old = tabs[t]?.navs { tabs[t]?.navs = old.filter { $0.key < n } }
        case 11:  // path pruned from front: drop navigations with index < n
            if let t = Self.i32(p, 0), let n = Self.i32(p, 4), let old = tabs[t]?.navs { tabs[t]?.navs = old.filter { $0.key >= n } }
        case 6:   // update tab navigation (pickle)
            guard let tab = Self.i32(p, 4), let nav = Self.i32(p, 8), let urlLen = Self.i32(p, 12), urlLen >= 0 else { return }
            if keepURLs, urlLen < 4096, 16 + Int(urlLen) <= p.count { urls[tab, default: [:]][nav] = String(decoding: p.subdata(in: (p.startIndex + 16)..<(p.startIndex + 16 + Int(urlLen))), as: UTF8.self) }
            var o = 16 + (Int(urlLen) + 3) / 4 * 4          // the URL is skipped, never read (unless keepURLs, for Recently closed)
            guard let tl = Self.i32(p, o), tl >= 0, tl < 1_000_000 else { return }
            o += 4
            let bytes = Int(tl) * 2
            guard o + bytes <= p.count else { return }
            let slice = p.subdata(in: (p.startIndex + o)..<(p.startIndex + o + bytes))
            var units: [UInt16] = []
            units.reserveCapacity(Int(tl))
            for k in stride(from: 0, to: bytes, by: 2) { units.append(UInt16(slice[slice.startIndex + k]) | UInt16(slice[slice.startIndex + k + 1]) << 8) }
            let title = String(decoding: units, as: UTF16.self)
            tabs[tab, default: Tab()].navs[nav] = title
        case 7:   // set selected navigation index
            if let t = Self.i32(p, 0), let i = Self.i32(p, 4) { tabs[t, default: Tab()].selected = i }
        case 8:   // set selected tab in window: window id, index
            if let w = Self.i32(p, 0), let i = Self.i32(p, 4) { selectedInWindow[w] = i }
        case 16:  // tab closed (payload: id, then an int64 close time, padded to 8)
            if let t = Self.i32(p, 0) { tabs[t]?.closed = true; if let d = Self.closeTime(p) { closedAt[t] = d } }
        case 17:  // window closed
            if let w = Self.i32(p, 0) { closedWindows.insert(w); if let d = Self.closeTime(p) { windowClosedAt[w] = d } }
        default: break
        }
    }

    /// `includeClosed`: for OLD session files, whose tabs were mostly closed when that session ended. Everything that was
    /// ever in the file counts as (weak) evidence there.
    private static func closeTime(_ p: Data) -> Date? {
        for off in [8, 4] {
            guard p.count >= off + 8 else { continue }
            var v: UInt64 = 0
            for k in 0..<8 { v |= UInt64(p[p.startIndex + off + k]) << UInt64(8 * k) }
            let us = Int64(bitPattern: v)
            if us > 12_000_000_000_000_000 && us < 20_000_000_000_000_000 { return WebKitTime.date(us) }       // plausible Chrome time
        }
        return nil
    }

    /// Tabs that were closed (individually or with their window), newest first. Needs `keepURLs`.
    func closedTabs() -> [ClosedTab] {
        var out: [ClosedTab] = []
        for (id, t) in tabs {
            let windowGone = t.window.map { closedWindows.contains($0) } ?? false
            guard t.closed || windowGone else { continue }
            guard let nav = t.navs[t.selected] != nil ? t.selected : t.navs.keys.max(), let title = t.navs[nav], let url = urls[id]?[nav], !url.isEmpty else { continue }
            if url.hasPrefix("chrome://newtab") || url == "about:blank" { continue }
            let when = closedAt[id] ?? t.window.flatMap { windowClosedAt[$0] }
            out.append(ClosedTab(title: title, url: url, closedAt: when, windowClosed: !t.closed && windowGone))
        }
        return out.sorted { ($0.closedAt ?? .distantPast) > ($1.closedAt ?? .distantPast) }
    }

    func snapshot(includeClosed: Bool = false) -> SessionSnapshot {
        var s = SessionSnapshot()
        for (_, t) in tabs where includeClosed || !t.closed {
            if !includeClosed, let w = t.window, closedWindows.contains(w) { continue }
            let nav = t.navs[t.selected] ?? t.navs.max { $0.key < $1.key }?.value
            guard let title = nav else { continue }
            s.entryCount += 1
            for (_, nt) in t.navs { let nn = Self.norm(nt); if !nn.isEmpty { s.anyTitles.insert(nn) } }
            let n = Self.norm(title)
            if n.isEmpty { continue }
            s.tabCount += 1
            s.titles.insert(n)
            if let w = t.window, let i = t.index, selectedInWindow[w] == i { s.activeTitles.insert(n) }
        }
        return s
    }
}

extension SessionMatch {
    /// A window can only belong to a profile that is loaded in this Chrome (its session files are open). Elimination.
    static func restrict(_ s: [String: SessionSnapshot], to loaded: Set<String>) -> [String: SessionSnapshot] {
        loaded.isEmpty ? s : s.filter { loaded.contains($0.key) }
    }
}

enum SessionMatch: Equatable {
    case profile(String)
    case ambiguous([String])
    case none(String)         // reason

    /// Evidence levels, strongest first: 1 current title of an open tab in the live session files, 2 any navigation
    /// title of an open tab in those files, 3 any title in older session files of the profile (weak: may be a closed tab).
    struct Detailed: Equatable { var result: SessionMatch; var tier: Int }

    static func match(windowTitle: String, sessions: [String: SessionSnapshot], older: [String: SessionSnapshot] = [:], generic: Set<String> = ["new tab", "untitled"]) -> SessionMatch {
        detailed(windowTitle: windowTitle, sessions: sessions, older: older, generic: generic).result
    }

    static func detailed(windowTitle: String, sessions: [String: SessionSnapshot], older: [String: SessionSnapshot] = [:], generic: Set<String> = ["new tab", "untitled"]) -> Detailed {
        let n = SessionModel.norm(windowTitle)
        if n.isEmpty { return Detailed(result: .none("window title not available (needs Screen Recording)"), tier: 0) }
        if generic.contains(n) { return Detailed(result: .none("title too generic to match"), tier: 0) }
        if sessions.isEmpty && older.isEmpty { return Detailed(result: .none("no session data read"), tier: 0) }
        func decide(_ pool: [String: SessionSnapshot], _ keyPath: KeyPath<SessionSnapshot, Set<String>>, prefer: Bool) -> SessionMatch? {
            let hits = pool.filter { $0.value[keyPath: keyPath].contains(n) }.map(\.key)
            if hits.count == 1 { return .profile(hits[0]) }
            if hits.isEmpty { return nil }
            if prefer {
                let act = hits.filter { pool[$0]!.activeTitles.contains(n) }
                if act.count == 1 { return .profile(act[0]) }
            }
            return .ambiguous(hits.sorted())
        }
        if let r = decide(sessions, \.titles, prefer: true) { return Detailed(result: r, tier: 1) }
        if let r = decide(sessions, \.anyTitles, prefer: false) { return Detailed(result: r, tier: 2) }
        if let r = decide(older, \.anyTitles, prefer: false) { return Detailed(result: r, tier: 3) }
        return Detailed(result: .none("title not found in any profile's session data (changed since the last session write, or a private window)"), tier: 0)
    }
}
