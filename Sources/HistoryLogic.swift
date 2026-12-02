import Foundation

// Pure logic for the Recently closed, Most visited and History views: Chrome's timestamps, ranking, grouping by site,
// merging profiles, pagination cursors and relative times. Unit tested by scripts/test.sh.

enum WebKitTime {
    /// Chrome stores microseconds since 1601-01-01 UTC.
    static let secondsFrom1601To1970: Double = 11_644_473_600
    static func date(_ us: Int64) -> Date { Date(timeIntervalSince1970: Double(us) / 1_000_000 - secondsFrom1601To1970) }
    static func micros(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 + secondsFrom1601To1970) * 1_000_000) }
}

struct LinkRow: Equatable {
    var title: String
    var url: String
    var profileDir: String
    var profileName: String
    var date: Date?
    var count: Int? = nil
    var seconds: Double? = nil        // time spent (visit_duration), when Chrome recorded it
    var typed: Int? = nil
    var host: String { TabLogic.host(url) ?? url }
    var key: String { "\(profileDir)|\(url)|\(date?.timeIntervalSince1970 ?? 0)" }
}

enum RelativeTime {
    static func ago(_ d: Date, now: Date) -> String {
        let s = Int(now.timeIntervalSince(d))
        if s < 45 { return "just now" }
        if s < 90 { return "1 min ago" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 7200 { return "1 hour ago" }
        if s < 86400 { return "\(s / 3600) hours ago" }
        let days = s / 86400
        return days == 1 ? "yesterday" : (days < 60 ? "\(days) days ago" : "\(days / 30) months ago")
    }
    static func duration(_ seconds: Double) -> String {
        if seconds < 90 { return "\(Int(seconds)) s" }
        if seconds < 5400 { return "\(Int((seconds / 60).rounded())) min" }
        return String(format: "%.1f h", seconds / 3600)
    }
}

enum HistoryRange: String, CaseIterable {
    case today, week, month, all
    var label: String { switch self { case .today: return "Today"; case .week: return "7 days"; case .month: return "30 days"; case .all: return "All time" } }
    func since(now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .today: return calendar.startOfDay(for: now)
        case .week: return now.addingTimeInterval(-7 * 86400)
        case .month: return now.addingTimeInterval(-30 * 86400)
        case .all: return nil
        }
    }
}

enum VisitedMode: String, CaseIterable { case count, activity
    var label: String { self == .count ? "By visits" : "By time spent" }
}

enum HistoryLogic {
    static func filter(_ rows: [LinkRow], query: String, profile: String?) -> [LinkRow] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return rows.filter { r in
            if let p = profile, r.profileDir != p { return false }
            if words.isEmpty { return true }
            let hay = (r.title + " " + r.url + " " + r.profileName).lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
    }

    /// Top pages. Without grouping, rows are per profile and URL; the same URL in two profiles stays two rows.
    /// Grouped by site, counts and time add up per host (and per profile).
    static func mostVisited(_ rows: [LinkRow], mode: VisitedMode, groupBySite: Bool, limit: Int = 100) -> [LinkRow] {
        var list = rows
        if groupBySite {
            var order: [String] = [], map: [String: LinkRow] = [:]
            for r in rows {
                let k = r.profileDir + "|" + r.host
                if var g = map[k] {
                    g.count = (g.count ?? 0) + (r.count ?? 0)
                    g.seconds = (g.seconds ?? 0) + (r.seconds ?? 0)
                    g.typed = (g.typed ?? 0) + (r.typed ?? 0)
                    if let d = r.date, d > (g.date ?? .distantPast) { g.date = d }
                    map[k] = g
                } else {
                    order.append(k)
                    map[k] = LinkRow(title: r.host, url: "https://\(r.host)/", profileDir: r.profileDir, profileName: r.profileName, date: r.date, count: r.count ?? 0, seconds: r.seconds ?? 0, typed: r.typed ?? 0)
                }
            }
            list = order.compactMap { map[$0] }
        }
        list.sort { a, b in
            let (x, y): (Double, Double) = mode == .count ? (Double(a.count ?? 0), Double(b.count ?? 0)) : (a.seconds ?? 0, b.seconds ?? 0)
            if x != y { return x > y }
            let (cx, cy) = (a.count ?? 0, b.count ?? 0)
            return cx != cy ? cx > cy : a.url < b.url
        }
        return Array(list.prefix(limit))
    }

    /// Newest-first merge of per-profile lists (each already newest first).
    static func mergeNewest(_ lists: [[LinkRow]], limit: Int) -> [LinkRow] {
        Array(lists.flatMap { $0 }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }.prefix(limit))
    }

    /// Pages of the history use a cursor (the time of the last visit shown); "newer" pops the stack.
    struct Pager: Equatable {
        var cursors: [Int64?] = [nil]                // before-time of each page shown so far, nil = newest
        var page: Int { cursors.count }
        var before: Int64? { cursors.last ?? nil }
        mutating func older(lastShown: Date?) { if let d = lastShown { cursors.append(WebKitTime.micros(d)) } }
        mutating func newer() { if cursors.count > 1 { cursors.removeLast() } }
        mutating func jump(to before: Date?) { cursors = [before.map(WebKitTime.micros)] }
    }

    static func jumpTargets(now: Date, calendar: Calendar = .current) -> [(String, Date?)] {
        let sod = calendar.startOfDay(for: now)
        func back(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: sod)! }
        return [("Newest", nil), ("Yesterday", sod), ("A week ago", back(6)), ("A month ago", back(29)), ("3 months ago", back(89)), ("A year ago", back(364))]
    }
}
