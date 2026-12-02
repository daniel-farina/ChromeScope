import Foundation
import CoreGraphics

// Pure data types and logic. No AppKit here, so everything in this file and the other
// "pure" files (ProfileMetadata, TitleParser, Grouping, GridLayout) is unit tested by scripts/test.sh.

/// A Chrome profile as listed in Local State's `profile.info_cache` (name and avatar colour only).
struct ProfileInfo: Equatable {
    var dir: String            // "Default", "Profile 3", ...
    var name: String           // display name
    var colorARGB: UInt32      // avatar fill colour
    var order: Int             // position in profiles_order
    var aliases: [String] = [] // other spellings Chrome puts in window titles, e.g. "Given (Name)"
    var initial: String { Self.initial(of: name) }

    static func initial(of name: String) -> String {
        guard let c = name.trimmingCharacters(in: .whitespaces).first else { return "?" }
        return String(c).uppercased()
    }
}

/// A Chromium-family browser we list windows for.
struct BrowserDef: Equatable {
    let bundleID: String
    let name: String           // "Google Chrome"
    let titleNames: [String]   // names that can appear in window titles
    let supportDir: String     // folder under ~/Library/Application Support holding Local State
    let appBundlePrefix: String // PWAs: bundle ids "<prefix>.app.<hash>"

    static let all: [BrowserDef] = [
        BrowserDef(bundleID: "com.google.Chrome", name: "Google Chrome", titleNames: ["Google Chrome"],
                   supportDir: "Google/Chrome", appBundlePrefix: "com.google.Chrome.app."),
        BrowserDef(bundleID: "com.google.Chrome.beta", name: "Chrome Beta", titleNames: ["Google Chrome Beta", "Chrome Beta"],
                   supportDir: "Google/Chrome Beta", appBundlePrefix: "com.google.Chrome.beta.app."),
        BrowserDef(bundleID: "com.google.Chrome.canary", name: "Chrome Canary", titleNames: ["Google Chrome Canary", "Chrome Canary"],
                   supportDir: "Google/Chrome Canary", appBundlePrefix: "com.google.Chrome.canary.app."),
        BrowserDef(bundleID: "org.chromium.Chromium", name: "Chromium", titleNames: ["Chromium"],
                   supportDir: "Chromium", appBundlePrefix: "org.chromium.Chromium.app."),
    ]
}

enum WindowKind: Equatable { case browser, app }

/// One Chrome window (or one PWA window).
struct WindowItem: Equatable {
    var id: UInt32                 // CGWindowID
    var pid: Int32
    var browserID: String          // BrowserDef.bundleID
    var kind: WindowKind
    var appName: String            // app name for PWAs, browser name otherwise
    var rawTitle: String           // title as macOS reports it
    var pageTitle: String          // rawTitle without the profile / browser suffix
    var profileDir: String?        // resolved profile directory, nil when unknown
    var profileLabel: String?      // "Incognito", "Guest" or similar when not a stored profile
    var minimized: Bool
    var onScreen: Bool             // visible on the current Space
    var zIndex: Int                // 0 = frontmost
    var tabCount: Int?
    var frame: CGRect
    var ownerBundleID: String = ""   // bundle id of the owning app (the PWA's own id for app windows)
    var memoryMB: Double? = nil       // sum of Chrome's per-tab figures (see TabLogic)
    var memoryComplete = false        // every tab had a figure
    var profileNote: String? = nil    // why the profile could not be determined
    var tabsUnreadable = false        // the tab list of this window could not be read (see coverage)
    var profileFromSession = false    // the profile came from matching the title against session data
    var profileMatchWeak = false      // ... against older session files only (may be a closed tab)
    var profileRemembered = false     // taken from the persisted window cache (resolved earlier, kept for the window's life)
}

/// What the panel shows as one section.
struct WindowGroup: Equatable {
    var key: String
    var title: String
    var subtitle: String?
    var colorARGB: UInt32?
    var initial: String
    var isApps: Bool
    var items: [WindowItem]
}

// MARK: - Profile metadata

enum ProfileMetadata {
    /// Reads only `profile.info_cache.<dir>.{name, gaia_given_name, gaia_name, default_avatar_fill_color | profile_highlight_color}` and
    /// `profile.profiles_order`. Nothing else in Local State (account names, emails, ...) is looked at.
    static func parse(localState data: Data) -> [ProfileInfo] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let profile = root["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: Any] else { return [] }
        let order = (profile["profiles_order"] as? [String]) ?? []
        var out: [ProfileInfo] = []
        for (dir, v) in cache {
            guard let entry = v as? [String: Any] else { continue }
            var name = (entry["name"] as? String) ?? ""
            if name.isEmpty { name = dir }
            let colourNumber = (entry["default_avatar_fill_color"] as? NSNumber) ?? (entry["profile_highlight_color"] as? NSNumber)
            let argb = UInt32(truncatingIfNeeded: colourNumber?.int64Value ?? 0xFF6B7280)
            var aliases: [String] = []
            if let given = entry["gaia_given_name"] as? String, !given.isEmpty { aliases = ["\(given) (\(name))", given] }
            if let gaia = entry["gaia_name"] as? String, !gaia.isEmpty { aliases.append(gaia) }
            out.append(ProfileInfo(dir: dir, name: name, colorARGB: argb | 0xFF00_0000, order: order.firstIndex(of: dir) ?? Int.max, aliases: aliases))
        }
        return out.sorted { ($0.order, naturalKey($0.dir)) < ($1.order, naturalKey($1.dir)) }
    }

    /// "Default" first, then "Profile 2" < "Profile 10".
    static func naturalKey(_ dir: String) -> String {
        if dir == "Default" { return "0" }
        let digits = dir.filter(\.isNumber)
        return "1" + String(repeating: "0", count: max(0, 8 - digits.count)) + digits + dir
    }
}

enum ProfileMatcher {
    /// Windows that belong to no stored profile: the avatar button says "Incognito" or "Guest".
    static func special(buttonLabels: [String]) -> String? {
        for l in buttonLabels.map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if l == "Incognito" || l.hasPrefix("Incognito (") || l == "Incognito mode" { return "Incognito" }
            if l == "Guest" || l == "Guest profile" || l == "Guest mode" { return "Guest" }
        }
        return nil
    }

    /// Chrome's avatar button in the toolbar is labelled with the profile's display name ("Work", "Given (Name)").
    /// Returns the profile directory when exactly one profile matches one of the labels exactly.
    static func resolve(buttonLabels: [String], profiles: [ProfileInfo]) -> String? {
        var hits = Set<String>()
        for l in buttonLabels.map({ $0.trimmingCharacters(in: .whitespaces) }) where !l.isEmpty {
            for p in profiles where p.name == l || p.aliases.contains(l) { hits.insert(p.dir) }
        }
        return hits.count == 1 ? hits.first : nil
    }
}

// MARK: - Title parsing

struct ParsedTitle: Equatable {
    var page: String
    var profileDir: String?     // matched stored profile
    var label: String?          // "Incognito", "Guest"
    var matched: Bool           // a profile suffix was recognised
}

enum TitleParser {
    /// The Accessibility title of a Chrome window ends with the profile: "<page title> - Google Chrome - <profile>"
    /// (the CGWindowList title has no suffix). The profile text is the stored name, or "Given (Name)" for
    /// signed-in profiles. The known profile names
    /// (from Local State) make this unambiguous even when the page title itself contains " - ".
    static func parse(_ raw: String, profiles: [ProfileInfo], browserNames: [String]) -> ParsedTitle {
        var s = raw
        func stripBrowser(_ t: String) -> String {
            for n in browserNames.sorted(by: { $0.count > $1.count }) where t.hasSuffix(" - " + n) {
                return String(t.dropLast(n.count + 3))
            }
            return t
        }
        for n in browserNames where s.hasSuffix(" - \(n) (Incognito)") || s.hasSuffix(" - \(n) (InPrivate)") {
            let cut = s.hasSuffix("(Incognito)") ? " (Incognito)".count : " (InPrivate)".count
            return ParsedTitle(page: String(s.dropLast(cut + n.count + 3)), profileDir: nil, label: "Incognito", matched: true)
        }
        if s.hasSuffix(" (Incognito)") {
            s = String(s.dropLast(" (Incognito)".count))
            return ParsedTitle(page: stripBrowser(s), profileDir: nil, label: "Incognito", matched: true)
        }
        // longest candidate first, so "Work Two" wins over "Two" and "Dan (Work)" over "Work"
        let candidates = profiles.flatMap { p in ([p.name] + p.aliases).map { (p, $0) } }
            .filter { !$0.1.isEmpty }.sorted { $0.1.count > $1.1.count }
        for (p, n) in candidates where s.hasSuffix(" - " + n) {
            let rest = String(s.dropLast(n.count + 3))
            if rest.isEmpty { continue }
            return ParsedTitle(page: stripBrowser(rest), profileDir: p.dir, label: nil, matched: true)
        }
        if s.hasSuffix(" - Guest") {
            return ParsedTitle(page: stripBrowser(String(s.dropLast(8))), profileDir: nil, label: "Guest", matched: true)
        }
        return ParsedTitle(page: stripBrowser(s), profileDir: nil, label: nil, matched: false)
    }

    /// Final profile for a parsed title. With a single stored profile Chrome shows no suffix, so every window
    /// belongs to it. With several profiles an unsuffixed window cannot be attributed (returns nil).
    static func resolve(_ p: ParsedTitle, profiles: [ProfileInfo]) -> String? {
        if let d = p.profileDir { return d }
        if p.label != nil { return nil }
        return profiles.count == 1 ? profiles[0].dir : nil
    }
}

// MARK: - Grouping, sorting, filtering

enum Grouping {
    /// Groups by (browser, profile). `axMissing` renames the unidentified group so it is never presented as a
    /// plain "Other" when the real cause is the missing Accessibility permission. Order: groups holding the most recently used window first (z-order),
    /// "other / unidentified" and PWA groups at the end. Inside a group windows are in z-order (most recent first).
    static func group(_ items: [WindowItem], profiles: [String: [ProfileInfo]], browsers: [BrowserDef] = BrowserDef.all,
                      axMissing: Bool = false, sort: WindowSort = .profile) -> [WindowGroup] {
        if sort != .profile {
            let sorted = TabLogic.sortWindows(items, by: sort)
            return sorted.isEmpty ? [] : [WindowGroup(key: "all", title: "All windows", subtitle: "sorted by \(sort.label.lowercased())", colorARGB: nil, initial: "W", isApps: false, items: sorted)]
        }
        var buckets: [String: [WindowItem]] = [:]
        var meta: [String: WindowGroup] = [:]
        let multiBrowser = Set(items.filter { $0.kind == .browser }.map(\.browserID)).count > 1
        for w in items {
            let key: String
            var g: WindowGroup
            if w.kind == .app {
                key = "app"
                g = WindowGroup(key: key, title: "Apps", subtitle: "Chrome app windows", colorARGB: nil, initial: "A", isApps: true, items: [])
            } else {
                let b = browsers.first { $0.bundleID == w.browserID }
                let suffix = multiBrowser ? b?.name : nil
                if let d = w.profileDir, let p = profiles[w.browserID]?.first(where: { $0.dir == d }) {
                    key = "\(w.browserID)/\(d)"
                    g = WindowGroup(key: key, title: p.name, subtitle: suffix, colorARGB: p.colorARGB, initial: p.initial, isApps: false, items: [])
                } else if let l = w.profileLabel {
                    key = "\(w.browserID)/label/\(l)"
                    g = WindowGroup(key: key, title: l, subtitle: suffix, colorARGB: nil, initial: ProfileInfo.initial(of: l), isApps: false, items: [])
                } else {
                    key = "\(w.browserID)/unknown"
                    if axMissing {
                        g = WindowGroup(key: key, title: "Chrome windows", subtitle: "grant Accessibility to group by profile", colorARGB: nil, initial: "C", isApps: false, items: [])
                    } else {
                        g = WindowGroup(key: key, title: "Other windows", subtitle: suffix ?? "profile not identified", colorARGB: nil, initial: "?", isApps: false, items: [])
                    }
                }
            }
            if meta[key] == nil { meta[key] = g }
            buckets[key, default: []].append(w)
        }
        var groups = buckets.map { (k, v) -> WindowGroup in
            var g = meta[k]!
            if g.isApps {
                g.items = v.sorted { (a, b) in
                    let na = a.appName.lowercased(), nb = b.appName.lowercased()
                    return na != nb ? na < nb : (a.zIndex, a.id) < (b.zIndex, b.id)
                }
            } else {
                g.items = v.sorted { ($0.zIndex, $0.id) < ($1.zIndex, $1.id) }
            }
            return g
        }
        func rank(_ g: WindowGroup) -> Int { g.isApps ? 2 : (g.key.hasSuffix("/unknown") ? 1 : 0) }
        groups.sort {
            if rank($0) != rank($1) { return rank($0) < rank($1) }
            let a = $0.items.first?.zIndex ?? 0, b = $1.items.first?.zIndex ?? 0
            return a != b ? a < b : $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        return groups
    }

    /// Case-insensitive; every whitespace separated word must appear in the page title, profile name or app name.
    static func filter(_ groups: [WindowGroup], query: String) -> [WindowGroup] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if words.isEmpty { return groups }
        return groups.compactMap { g in
            var g = g
            g.items = g.items.filter { w in
                let hay = (w.pageTitle + " " + g.title + " " + w.appName).lowercased()
                return words.allSatisfy { hay.contains($0) }
            }
            return g.items.isEmpty ? nil : g
        }
    }

    static func flatten(_ groups: [WindowGroup]) -> [WindowItem] { groups.flatMap(\.items) }
}

// MARK: - Grid layout and keyboard navigation

enum CardMetrics {
    static let pad: CGFloat = 9
    static func scale(_ w: CGFloat) -> CGFloat { min(1.6, max(1, w / 300)) }
    static func previewHeight(_ w: CGFloat) -> CGFloat { ((w - 2 * pad) * 0.62).rounded() }
    static func textBlock(_ w: CGFloat) -> CGFloat { (46 * scale(w)).rounded() }
    static func height(_ w: CGFloat) -> CGFloat { pad + previewHeight(w) + textBlock(w) + 8 }
    static func header(_ w: CGFloat) -> CGFloat { (32 * scale(w)).rounded() }
    static func size(_ w: CGFloat) -> CGSize { CGSize(width: w, height: height(w)) }
}

struct GridLayout: Equatable {
    var headerFrames: [CGRect]          // one per group
    var cardFrames: [CGRect]            // flattened, in group order
    var contentHeight: CGFloat
}

enum GridMath {
    /// Top-down layout (y grows downward; the view flips it). Each group is a block (header + its cards, at most as
    /// many columns as fit). Blocks are packed left to right in shelves, so several small groups share a row;
    /// a shelf is centred horizontally. Cards stay in group order.
    static func layout(counts: [Int], width: CGFloat, card: CGSize, spacing: CGFloat, headerHeight: CGFloat,
                       groupGap: CGFloat, inset: CGFloat) -> GridLayout {
        let usable = max(card.width, width - 2 * inset)
        let perRow = max(1, Int((usable + spacing) / (card.width + spacing)))
        struct Block { var group: Int; var cols: Int; var rows: Int; var w: CGFloat; var h: CGFloat }
        let blockGap = groupGap + 6
        var blocks: [Block] = []
        for (gi, n) in counts.enumerated() where n > 0 {
            let cols = min(n, perRow), rows = (n + cols - 1) / cols
            blocks.append(Block(group: gi, cols: cols, rows: rows,
                                w: CGFloat(cols) * (card.width + spacing) - spacing,
                                h: headerHeight + spacing + CGFloat(rows) * (card.height + spacing) - spacing))
        }
        var headers = [CGRect](repeating: .zero, count: counts.count)
        var cardFrames: [[CGRect]] = Array(repeating: [], count: counts.count)
        var y = inset
        var i = 0
        while i < blocks.count {
            var shelf: [Block] = [blocks[i]]
            var wsum = blocks[i].w
            var j = i + 1
            while j < blocks.count, wsum + blockGap + blocks[j].w <= usable { shelf.append(blocks[j]); wsum += blockGap + blocks[j].w; j += 1 }
            var x = inset + max(0, (usable - wsum) / 2)
            for b in shelf {
                headers[b.group] = CGRect(x: x, y: y, width: b.w, height: headerHeight)
                for k in 0..<counts[b.group] {
                    let r = k / b.cols, c = k % b.cols
                    cardFrames[b.group].append(CGRect(x: x + CGFloat(c) * (card.width + spacing),
                                                      y: y + headerHeight + spacing + CGFloat(r) * (card.height + spacing),
                                                      width: card.width, height: card.height))
                }
                x += b.w + blockGap
            }
            y += (shelf.map(\.h).max() ?? 0) + groupGap
            i = j
        }
        return GridLayout(headerFrames: headers, cardFrames: cardFrames.flatMap { $0 }, contentHeight: y - (blocks.isEmpty ? 0 : groupGap) + inset)
    }

    /// Largest card width (down to `minW`) at which every group fits in `height` without scrolling.
    static func fitCardWidth(counts: [Int], width: CGFloat, height: CGFloat, minW: CGFloat, maxW: CGFloat,
                             spacing: CGFloat, inset: CGFloat, groupGap: CGFloat) -> CGFloat {
        guard counts.contains(where: { $0 > 0 }) else { return maxW }
        var w = maxW
        while w > minW {
            let l = layout(counts: counts, width: width, card: CardMetrics.size(w), spacing: spacing,
                           headerHeight: CardMetrics.header(w), groupGap: groupGap, inset: inset)
            if l.contentHeight <= height { return w }
            w -= 4
        }
        return minW
    }

    enum Direction { case left, right, up, down }

    /// Next selection index for an arrow key. Left/right walk the flat order; up/down pick the card in the
    /// nearest row above/below whose centre is closest horizontally.
    static func move(from i: Int, _ d: Direction, frames: [CGRect]) -> Int {
        guard !frames.isEmpty else { return 0 }
        let i = min(max(i, 0), frames.count - 1)
        switch d {
        case .left: return max(0, i - 1)
        case .right: return min(frames.count - 1, i + 1)
        case .up, .down:
            let cur = frames[i]
            let rows = Set(frames.map { $0.minY })
            let targetRows = rows.filter { d == .down ? $0 > cur.minY + 0.5 : $0 < cur.minY - 0.5 }
            guard let row = (d == .down ? targetRows.min() : targetRows.max()) else { return i }
            var best = i, bestDist = CGFloat.greatestFiniteMagnitude
            for (j, f) in frames.enumerated() where f.minY == row {
                let dist = abs(f.midX - cur.midX)
                if dist < bestDist { bestDist = dist; best = j }
            }
            return best
        }
    }
}

// MARK: - Profile chips (pure part)

struct ChipModel: Equatable {
    var dir: String
    var name: String
    var colorARGB: UInt32
    var initial: String
    var pinned: Bool
    var active = false           // the profile has an open window (or is loaded in Chrome)
}

/// Profiles split into those with an open window and the rest, each group keeping the incoming order
/// (pinned first, then most used).
enum ChipGrouping {
    static func split(_ chips: [ChipModel]) -> (active: [ChipModel], inactive: [ChipModel]) {
        (chips.filter(\.active), chips.filter { !$0.active })
    }
    /// The order shown (and numbered for Cmd-1..9): active first, then not active.
    static func ordered(_ chips: [ChipModel]) -> [ChipModel] { let s = split(chips); return s.active + s.inactive }
}

