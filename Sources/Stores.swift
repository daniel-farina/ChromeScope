import Foundation

// Pure persistence and ranking logic: profile usage / pins, hidden-preview rules and their key derivation.
// Only counters and rule keys are stored. No window titles history, no URLs.

/// Small JSON file store with atomic writes.
struct JSONStore<T: Codable> {
    let url: URL
    func load() -> T? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
    func save(_ v: T) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(v) { try? d.write(to: url, options: .atomic) }
    }
}

// MARK: - Profile usage and pins

struct UsageData: Codable, Equatable {
    var score: [String: Double] = [:]     // decayed use count at `stamp`
    var stamp: [String: Double] = [:]     // seconds since 1970 of the last update
    var pinned: [String] = []             // pin order
}

enum Usage {
    static let halfLife: Double = 14 * 86400

    static func key(_ browserID: String, _ dir: String) -> String { "\(browserID)/\(dir)" }

    static func decayed(_ s: Double, from: Double, to: Double) -> Double {
        s * pow(0.5, max(0, to - from) / halfLife)
    }

    static func score(_ d: UsageData, _ key: String, now: Double) -> Double {
        decayed(d.score[key] ?? 0, from: d.stamp[key] ?? now, to: now)
    }

    /// One use (a window of that profile selected, or its chip used).
    static func bump(_ d: inout UsageData, key: String, now: Double) {
        d.score[key] = score(d, key, now: now) + 1
        d.stamp[key] = now
    }

    static func togglePin(_ d: inout UsageData, key: String) {
        if let i = d.pinned.firstIndex(of: key) { d.pinned.remove(at: i) } else { d.pinned.append(key) }
    }

    /// Pinned profiles first (in pin order), then by decayed score, ties by Chrome's own order.
    static func ordered(_ profiles: [ProfileInfo], browserID: String, data: UsageData, now: Double) -> [ProfileInfo] {
        let pinIndex = Dictionary(uniqueKeysWithValues: data.pinned.enumerated().map { ($1, $0) })
        return profiles.enumerated().sorted { a, b in
            let ka = key(browserID, a.element.dir), kb = key(browserID, b.element.dir)
            switch (pinIndex[ka], pinIndex[kb]) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                let sa = score(data, ka, now: now), sb = score(data, kb, now: now)
                if abs(sa - sb) > 1e-9 { return sa > sb }
                return a.offset < b.offset
            }
        }.map(\.element)
    }
}

// MARK: - Hidden previews

enum PreviewAction { case hideWindow, showWindow, hideSite, showSite, hideProfile, showProfile, hideApp, showApp }

/// Hidden-preview rules, narrowest first:
///  * window  : only that window. While it is open it is identified by its window id (`sessionWindows`, follows title
///              changes); across relaunches by an exact key (browser + profile + FULL normalised title). If another open
///              window has the same exact key the rule is session-only.
///  * site    : every window of a profile whose title ends with the same site name (explicit, off by default).
///  * profile : every window of a profile.
///  * app     : a Chrome app.
/// Rules from versions before 2 were all site-style; they are loaded as site rules and flagged in `legacy`.
struct PreviewRules: Codable, Equatable {
    var version = 2
    var windows: [String: String] = [:]     // exact key -> label (persisted)
    var sites: [String: String] = [:]
    var profiles: [String: String] = [:]
    var apps: [String: String] = [:]
    var legacy: [String] = []               // keys created by an older version

    struct SessionRule: Equatable { var label: String; var exactKey: String?; var sessionOnly: Bool }
    var sessionWindows: [UInt32: SessionRule] = [:]      // not persisted
    var openExactCounts: [String: Int] = [:]             // not persisted

    enum CodingKeys: String, CodingKey { case version, windows, sites, profiles, apps, legacy }

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let v = try c.decodeIfPresent(Int.self, forKey: .version)
        windows = try c.decodeIfPresent([String: String].self, forKey: .windows) ?? [:]
        profiles = try c.decodeIfPresent([String: String].self, forKey: .profiles) ?? [:]
        apps = try c.decodeIfPresent([String: String].self, forKey: .apps) ?? [:]
        if v == nil {
            // version 1: "windows" held broad profile + site keys. Keep them as site rules and say where they came from.
            sites = [:]
            for (k, label) in windows {
                if k.hasPrefix("app:") { apps[k] = label } else { sites[k] = label; legacy.append(k) }
            }
            windows = [:]
            legacy.sort()
        } else {
            version = v ?? 2
            sites = try c.decodeIfPresent([String: String].self, forKey: .sites) ?? [:]
            legacy = try c.decodeIfPresent([String].self, forKey: .legacy) ?? []
        }
    }

    static func == (a: PreviewRules, b: PreviewRules) -> Bool {
        a.windows == b.windows && a.sites == b.sites && a.profiles == b.profiles && a.apps == b.apps && a.legacy == b.legacy
    }

    var isEmpty: Bool { windows.isEmpty && sites.isEmpty && profiles.isEmpty && apps.isEmpty && sessionWindows.isEmpty }
    var count: Int { windows.count + sites.count + profiles.count + apps.count + sessionWindows.filter { $0.value.exactKey == nil }.count }

    // MARK: matching

    func isHidden(_ w: WindowItem) -> Bool {
        if let a = PreviewKeys.appKey(w), apps[a] != nil { return true }
        if let p = PreviewKeys.profileKey(w), profiles[p] != nil { return true }
        if windowRuleActive(w) { return true }
        return siteRuleActive(w)
    }
    func windowRuleActive(_ w: WindowItem) -> Bool {
        if sessionWindows[w.id] != nil { return true }
        guard w.kind == .browser else { return false }
        let k = PreviewKeys.exactKey(w)
        return windows[k] != nil && (openExactCounts[k] ?? 1) <= 1
    }
    func siteRuleActive(_ w: WindowItem) -> Bool {
        guard w.kind == .browser else { return false }
        return sites[PreviewKeys.siteKey(w)] != nil || sites[PreviewKeys.legacyKey(w)] != nil
    }
    func profileRuleActive(_ w: WindowItem) -> Bool { PreviewKeys.profileKey(w).map { profiles[$0] != nil } ?? false }
    func appRuleActive(_ w: WindowItem) -> Bool { PreviewKeys.appKey(w).map { apps[$0] != nil } ?? false }
    func isSessionOnly(_ w: WindowItem) -> Bool { sessionWindows[w.id]?.sessionOnly == true }

    // MARK: bookkeeping with the currently open windows

    /// Call whenever the window list changes: counts exact keys (to detect identical titles) and lets per-window rules
    /// follow their window when the title changes. Rules of closed windows keep their exact key for the next launch.
    mutating func sync(_ open: [WindowItem]) {
        var counts: [String: Int] = [:]
        for w in open where w.kind == .browser { counts[PreviewKeys.exactKey(w), default: 0] += 1 }
        openExactCounts = counts
        let alive = Set(open.map(\.id))
        for (id, sr) in sessionWindows {
            guard alive.contains(id), let w = open.first(where: { $0.id == id }) else { sessionWindows[id] = nil; continue }
            guard w.kind == .browser else { continue }
            let now = PreviewKeys.exactKey(w)
            if sr.exactKey != now {
                if let old = sr.exactKey { windows[old] = nil }
                if (counts[now] ?? 1) <= 1 { windows[now] = sr.label; sessionWindows[id]?.exactKey = now; sessionWindows[id]?.sessionOnly = false }
                else { sessionWindows[id]?.exactKey = nil; sessionWindows[id]?.sessionOnly = true }
            }
        }
    }

    /// How many open windows a rule matches (for menus and the Manage list).
    func matches(_ scope: RuleScope, key: String, in open: [WindowItem]) -> Int {
        switch scope {
        case .window: return open.filter { $0.kind == .browser && PreviewKeys.exactKey($0) == key }.count
        case .site: return open.filter { $0.kind == .browser && (PreviewKeys.siteKey($0) == key || PreviewKeys.legacyKey($0) == key) }.count
        case .profile: return open.filter { PreviewKeys.profileKey($0) == key }.count
        case .app: return open.filter { PreviewKeys.appKey($0) == key }.count
        }
    }
}

enum RuleScope: String { case window, site, profile, app
    var label: String { switch self { case .window: return "Window"; case .site: return "Site"; case .profile: return "Profile"; case .app: return "App" } }
}

enum PreviewKeys {
    /// Lower-cases, drops unread-count noise like "(12)" / "(3+)" and collapses spaces.
    static func normalizedTitle(_ t: String) -> String {
        var s = t.lowercased()
        s = s.replacingOccurrences(of: #"\(\d+\+?\)"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// The last segment of a title after a separator, i.e. usually the site name ("Inbox (12) - Mail" gives "mail").
    static func siteKey(_ title: String) -> String {
        let n = normalizedTitle(title)
        var parts = [n]
        for sep in [" - ", " – ", " — ", " | ", " · "] {
            let p = n.components(separatedBy: sep)
            if p.count > 1 { parts = p; break }
        }
        let last = parts.last!.trimmingCharacters(in: .whitespaces)
        return last.count >= 2 ? last : n
    }

    private static func profilePart(_ w: WindowItem) -> String { "\(w.browserID)/\(w.profileDir ?? w.profileLabel ?? "?")" }

    /// Most specific persistent key of one window: profile + the FULL normalised title.
    static func exactKey(_ w: WindowItem) -> String { "exact:\(profilePart(w))|\(normalizedTitle(w.pageTitle))" }
    /// Explicit "all windows of this site" key.
    static func siteKey(_ w: WindowItem) -> String { "site:\(profilePart(w))|\(siteKey(w.pageTitle))" }
    /// The key older versions used for every window rule (profile + site segment).
    static func legacyKey(_ w: WindowItem) -> String { "win:\(profilePart(w))|\(siteKey(w.pageTitle))" }

    static func profileKey(_ w: WindowItem) -> String? {
        guard w.kind == .browser else { return nil }
        if let d = w.profileDir { return "prof:\(w.browserID)/\(d)" }
        if let l = w.profileLabel { return "prof:\(w.browserID)/label/\(l)" }
        return nil
    }
    static func appKey(_ w: WindowItem) -> String? {
        w.kind == .app ? "app:\(w.ownerBundleID.isEmpty ? w.appName : w.ownerBundleID)" : nil
    }

    static func windowLabel(_ w: WindowItem, profileName: String?) -> String {
        w.kind == .app ? w.appName : "\(profileName ?? w.profileLabel ?? "Chrome") · \(String(w.pageTitle.prefix(60)))"
    }

    /// Applies an action. `open` is the list of currently open windows (needed to spot identical titles).
    static func apply(_ a: PreviewAction, to rules: inout PreviewRules, window w: WindowItem, profileName: String?, open: [WindowItem] = []) {
        switch a {
        case .hideWindow:
            let label = windowLabel(w, profileName: profileName)
            var sr = PreviewRules.SessionRule(label: label, exactKey: nil, sessionOnly: false)
            let ek = exactKey(w)
            let duplicate = open.contains { $0.id != w.id && $0.kind == .browser && exactKey($0) == ek }
            if w.kind == .app { rules.apps[appKey(w) ?? ""] = w.appName; return }
            if duplicate { sr.sessionOnly = true } else { rules.windows[ek] = label; sr.exactKey = ek }
            rules.sessionWindows[w.id] = sr
            if !open.isEmpty { rules.sync(open) }
        case .showWindow:
            if let sr = rules.sessionWindows[w.id] { if let k = sr.exactKey { rules.windows[k] = nil }; rules.sessionWindows[w.id] = nil }
            rules.windows[exactKey(w)] = nil
        case .hideSite:
            rules.sites[siteKey(w)] = "\(profileName ?? w.profileLabel ?? "Chrome") · site “\(siteKey(w.pageTitle))”"
        case .showSite:
            rules.sites[siteKey(w)] = nil; rules.sites[legacyKey(w)] = nil
            rules.legacy.removeAll { $0 == legacyKey(w) }
        case .hideProfile: if let k = profileKey(w) { rules.profiles[k] = profileName ?? w.profileLabel ?? k }
        case .showProfile: if let k = profileKey(w) { rules.profiles[k] = nil }
        case .hideApp: if let k = appKey(w) { rules.apps[k] = w.appName }
        case .showApp: if let k = appKey(w) { rules.apps[k] = nil }
        }
    }

    static func removeRule(_ scope: RuleScope, key: String, from rules: inout PreviewRules) {
        switch scope {
        case .window:
            rules.windows[key] = nil
            for (id, sr) in rules.sessionWindows where sr.exactKey == key { rules.sessionWindows[id] = nil }
        case .site: rules.sites[key] = nil; rules.legacy.removeAll { $0 == key }
        case .profile: rules.profiles[key] = nil
        case .app: rules.apps[key] = nil
        }
    }
}

// MARK: - Window -> profile cache

enum ProfileStrength: Int, Codable, Comparable {
    case weak = 1          // session match from older files, or an elimination guess
    case session = 2       // title found among the live session tabs
    case exact = 3         // window title suffix or the toolbar's avatar button
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

struct CachedProfile: Codable, Equatable { var dir: String; var strength: ProfileStrength; var source: String }

/// Remembers which profile a window belongs to for the life of the window, across relaunches. Key: Chrome pid and window
/// id (never the title). A weaker result never overwrites a stronger one; entries go when the window id disappears.
struct ProfileCache: Codable, Equatable {
    var entries: [String: CachedProfile] = [:]

    static func key(pid: Int32, window: UInt32) -> String { "\(pid)/\(window)" }

    @discardableResult
    mutating func record(_ key: String, dir: String, strength: ProfileStrength, source: String) -> Bool {
        if let e = entries[key] {
            if strength < e.strength { return false }
            if e == CachedProfile(dir: dir, strength: strength, source: source) { return false }
            if strength == e.strength && strength != .exact && e.dir != dir { return false }     // equal weaker evidence: keep the first
        }
        entries[key] = CachedProfile(dir: dir, strength: strength, source: source)
        return true
    }

    @discardableResult
    mutating func prune(alive: Set<String>) -> Bool {
        let before = entries.count
        entries = entries.filter { alive.contains($0.key) }
        return entries.count != before
    }
}

enum CandidateRanking {
    struct Result: Equatable { var candidates: [String]; var likelier: String?; var reason: String }

    /// For a window nobody could place: the loaded profiles are the candidates; a profile that already has a *resolved*
    /// window with the very same title is less likely to own this one too (duplicates usually sit in different profiles).
    static func rank(title: String, pool: [String], resolved: [(title: String, dir: String)]) -> Result {
        let n = title.lowercased()
        let has = Set(resolved.filter { $0.title.lowercased() == n }.map(\.dir))
        let rest = pool.filter { !has.contains($0) }
        if pool.count > 1, rest.count == 1 {
            return Result(candidates: pool, likelier: rest[0], reason: "the other candidate already has a window with this title")
        }
        return Result(candidates: pool, likelier: nil, reason: "")
    }
}

// MARK: - Snapshot freshness

/// Decides whether a window snapshot taken earlier may still be shown. Space changes, wake, unlock and app activation
/// invalidate it, so the panel never paints a stale (for example locked-screen) listing.
struct SnapshotGate: Equatable {
    var takenAt: Date? = nil
    var invalidated = true
    var maxAge: TimeInterval = 5
    mutating func invalidate() { invalidated = true }
    mutating func took(at d: Date) { takenAt = d; invalidated = false }
    func usable(now: Date) -> Bool {
        guard !invalidated, let t = takenAt else { return false }
        return now.timeIntervalSince(t) <= maxAge
    }
}

enum RetryPolicy {
    /// Delay before the next background pass while windows are still unresolved; nil when there is nothing to retry
    /// (everything resolved, or the screen is locked: nothing can be read until the unlock notification).
    static func nextDelay(unresolved: Int, locked: Bool, attempt: Int) -> TimeInterval? {
        guard unresolved > 0, !locked, attempt < 20 else { return nil }
        return min(30 + Double(attempt) * 15, 180)
    }
}
