import Foundation
import SQLite3

var failures = 0
func check(_ ok: Bool, _ name: String, file: String = #file, line: Int = #line) {
    if !ok { failures += 1; print("FAIL \(name) (line \(line))") }
}

let profs = [ProfileInfo(dir: "Default", name: "Dan", colorARGB: 0xFF112233, order: 0),
             ProfileInfo(dir: "Profile 2", name: "Work", colorARGB: 0xFF445566, order: 1),
             ProfileInfo(dir: "Profile 3", name: "Work Two", colorARGB: 0xFF778899, order: 2)]
let names = ["Google Chrome"]

func titleTests() {
    var p = TitleParser.parse("Inbox - Google Chrome - Work", profiles: profs, browserNames: names)
    check(p.profileDir == "Profile 2" && p.page == "Inbox" && p.matched, "browser+profile suffix")
    p = TitleParser.parse("Inbox - Work", profiles: profs, browserNames: names)
    check(p.profileDir == "Profile 2" && p.page == "Inbox", "profile only suffix (macOS style)")
    let signed = [ProfileInfo(dir: "Default", name: "Personal", colorARGB: 0, order: 0, aliases: ["Alex (Personal)", "Alex"]), profs[1]]
    p = TitleParser.parse("Page - Google Chrome - Alex (Personal)", profiles: signed, browserNames: names)
    check(p.profileDir == "Default" && p.page == "Page", "signed-in profile title Given (Name)")
    p = TitleParser.parse("Plan - Q3 - Work Two", profiles: profs, browserNames: names)
    check(p.profileDir == "Profile 3" && p.page == "Plan - Q3", "longest name wins, dashes in page title kept")
    p = TitleParser.parse("Plan - Q3", profiles: profs, browserNames: names)
    check(!p.matched && p.page == "Plan - Q3" && p.profileDir == nil, "no suffix is unmatched")
    p = TitleParser.parse("Page - Google Chrome (Incognito)", profiles: profs, browserNames: names)
    check(p.label == "Incognito" && p.page == "Page", "incognito with browser name")
    p = TitleParser.parse("Page (Incognito)", profiles: profs, browserNames: names)
    check(p.label == "Incognito" && p.page == "Page", "incognito without browser name")
    p = TitleParser.parse("Page - Guest", profiles: profs, browserNames: names)
    check(p.label == "Guest" && p.page == "Page", "guest")
    p = TitleParser.parse("Page - Google Chrome", profiles: profs, browserNames: names)
    check(!p.matched && p.page == "Page", "browser name stripped, still unmatched")
    p = TitleParser.parse("- Work", profiles: profs, browserNames: names)
    check(p.profileDir == nil, "empty page title is not a profile match")
    check(TitleParser.resolve(ParsedTitle(page: "x", profileDir: nil, label: nil, matched: false), profiles: [profs[0]]) == "Default", "single profile owns unsuffixed windows")
    check(TitleParser.resolve(ParsedTitle(page: "x", profileDir: nil, label: nil, matched: false), profiles: profs) == nil, "several profiles: unsuffixed unknown")
    check(TitleParser.resolve(ParsedTitle(page: "x", profileDir: nil, label: "Guest", matched: true), profiles: [profs[0]]) == nil, "guest never resolves to a profile")
}

func metadataTests() {
    let json = """
    {"profile":{"profiles_order":["Profile 2","Default"],"info_cache":{
      "Default":{"name":"Dan","default_avatar_fill_color":-14933977,"user_name":"secret@example.com"},
      "Profile 2":{"name":"Work","profile_highlight_color":-15261648},
      "Profile 10":{"name":"","default_avatar_fill_color":-1,"gaia_given_name":"Gi"}
    }}}
    """.data(using: .utf8)!
    let r = ProfileMetadata.parse(localState: json)
    check(r.map(\.dir) == ["Profile 2", "Default", "Profile 10"], "order: profiles_order first, then natural")
    check(r[1].colorARGB == UInt32(truncatingIfNeeded: Int64(-14933977)), "signed colour to ARGB")
    check(r[0].colorARGB == UInt32(truncatingIfNeeded: Int64(-15261648)), "falls back to highlight colour")
    check(r[2].name == "Profile 10" && r[2].aliases == ["Gi (Profile 10)", "Gi"], "empty name falls back to dir, aliases from given name")
    check(r[0].initial == "W", "initial")
    check(ProfileMetadata.parse(localState: Data("nope".utf8)).isEmpty, "garbage input")
    check(ProfileMetadata.parse(localState: Data("{}".utf8)).isEmpty, "missing profile key")
    let natural = ProfileMetadata.parse(localState: "{\"profile\":{\"info_cache\":{\"Profile 10\":{\"name\":\"a\"},\"Profile 2\":{\"name\":\"b\"},\"Default\":{\"name\":\"c\"}}}}".data(using: .utf8)!)
    check(natural.map(\.dir) == ["Default", "Profile 2", "Profile 10"], "natural sort")
}

func win(_ id: UInt32, _ title: String, dir: String? = nil, label: String? = nil, z: Int, kind: WindowKind = .browser, browser: String = "com.google.Chrome", app: String = "Google Chrome") -> WindowItem {
    WindowItem(id: id, pid: 1, browserID: browser, kind: kind, appName: app, rawTitle: title, pageTitle: title, profileDir: dir,
               profileLabel: label, minimized: false, onScreen: true, zIndex: z, tabCount: nil, frame: .zero)
}

func groupingTests() {
    let items = [win(1, "A", dir: "Profile 2", z: 3), win(2, "B", dir: "Default", z: 1), win(3, "C", dir: "Profile 2", z: 0),
                 win(4, "D", z: 2), win(5, "Notes", z: 4, kind: .app, app: "Notes PWA"), win(6, "G", label: "Incognito", z: 5)]
    let g = Grouping.group(items, profiles: ["com.google.Chrome": profs])
    check(g.map(\.title) == ["Work", "Dan", "Incognito", "Other windows", "Apps"], "group order: recency, unknown, apps last; got \(g.map(\.title))")
    check(g[0].items.map(\.id) == [3, 1], "items in z-order")
    check(g[0].colorARGB == 0xFF445566 && g[0].initial == "W", "group colour and initial")
    check(g[4].isApps, "apps group")
    let two = Grouping.group([win(1, "A", dir: "Default", z: 0), win(2, "B", dir: "Default", z: 1, browser: "com.google.Chrome.canary")],
                             profiles: ["com.google.Chrome": profs, "com.google.Chrome.canary": profs])
    check(two.count == 2 && two[0].subtitle == "Google Chrome" && two[1].subtitle == "Chrome Canary", "two browsers get separate groups with subtitles")
    check(Grouping.group([], profiles: [:]).isEmpty, "empty")
    // filtering
    let f1 = Grouping.filter(g, query: "work")
    check(f1.count == 1 && f1[0].items.count == 2, "filter by profile name")
    let f2 = Grouping.filter(g, query: "  b DAN ")
    check(f2.count == 1 && f2[0].items.map(\.id) == [2], "filter words are AND, case-insensitive")
    check(Grouping.filter(g, query: "zzz").isEmpty, "no match")
    check(Grouping.filter(g, query: "").count == g.count, "empty query keeps all")
    check(Grouping.flatten(g).count == 6, "flatten")
}

func layoutTests() {
    let l = GridMath.layout(counts: [3, 0, 2], width: 700, card: CGSize(width: 200, height: 150), spacing: 10, headerHeight: 30, groupGap: 20, inset: 20)
    // usable 660 -> 3 per row
    check(l.cardFrames.count == 5, "card count")
    check(l.cardFrames[0].origin.x == 40 && l.cardFrames[0].origin.y == 60, "first card position (row centred)")
    check(l.cardFrames[2].minX == 40 + 2 * 210, "third card in same row")
    check(l.cardFrames[0].minY == l.cardFrames[2].minY, "same row")
    check(l.headerFrames.count == 3, "header per group")
    let narrow = GridMath.layout(counts: [3], width: 100, card: CGSize(width: 200, height: 150), spacing: 10, headerHeight: 30, groupGap: 20, inset: 20)
    check(narrow.cardFrames[1].minY > narrow.cardFrames[0].minY, "one column when too narrow")
    check(l.contentHeight > l.cardFrames.last!.maxY, "content height covers last card")
    let fr = GridMath.layout(counts: [5], width: 700, card: CGSize(width: 200, height: 150), spacing: 10, headerHeight: 30, groupGap: 20, inset: 20).cardFrames
    check(GridMath.move(from: 0, .right, frames: fr) == 1, "right")
    check(GridMath.move(from: 0, .left, frames: fr) == 0, "left clamps")
    check(GridMath.move(from: 4, .right, frames: fr) == 4, "right clamps")
    check(GridMath.move(from: 0, .down, frames: fr) == 3, "down to same column")
    check(GridMath.move(from: 4, .up, frames: fr) == 1, "up to same column")
    check(GridMath.move(from: 1, .down, frames: fr) == 4, "down")
    check(GridMath.move(from: 2, .down, frames: fr) == 4, "down picks nearest in a short row")
    check(GridMath.move(from: 0, .up, frames: fr) == 0, "up from first row stays")
    check(GridMath.move(from: 0, .down, frames: []) == 0, "empty")
}

func storeTests() {
    let now = 1_700_000_000.0
    var d = UsageData()
    Usage.bump(&d, key: "b/Default", now: now); Usage.bump(&d, key: "b/Default", now: now)
    Usage.bump(&d, key: "b/Profile 2", now: now)
    var o = Usage.ordered(profs, browserID: "b", data: d, now: now)
    check(o.map(\.dir) == ["Default", "Profile 2", "Profile 3"], "ordered by score, ties by profile order")
    check(abs(Usage.score(d, "b/Default", now: now + Usage.halfLife) - 1.0) < 1e-9, "score halves after the half life")
    Usage.bump(&d, key: "b/Profile 3", now: now + 60 * 86400)
    o = Usage.ordered(profs, browserID: "b", data: d, now: now + 60 * 86400)
    check(o[0].dir == "Profile 3", "recent use beats old heavier use: \(o.map(\.dir))")
    Usage.togglePin(&d, key: "b/Profile 2")
    Usage.togglePin(&d, key: "b/Default")
    o = Usage.ordered(profs, browserID: "b", data: d, now: now + 60 * 86400)
    check(o.map(\.dir) == ["Profile 2", "Default", "Profile 3"], "pinned first in pin order")
    Usage.togglePin(&d, key: "b/Profile 2")
    check(d.pinned == ["b/Default"], "unpin")

    check(PreviewKeys.normalizedTitle("  Inbox (12)   - Mail ") == "inbox - mail", "normalised title")
    check(PreviewKeys.siteKey("Inbox (12) - Mail") == "mail", "site key: last segment")
    check(PreviewKeys.siteKey("Inbox (3) - Mail") == PreviewKeys.siteKey("Sent - Mail"), "site key stable across pages")
    check(PreviewKeys.siteKey("localhost:5173") == "localhost:5173", "no separator: whole title")
    check(PreviewKeys.siteKey("A | B · C") == "c" || PreviewKeys.siteKey("A | B · C") == "b · c", "mixed separators do not crash")
    check(PreviewKeys.siteKey("x - y") == "x - y" && PreviewKeys.siteKey("x - ") == "x -", "very short last segment falls back")
    var w1 = win(1, "Inbox (12) - Mail", dir: "Default", z: 0)
    w1.ownerBundleID = "com.google.Chrome"
    var w2 = win(2, "Sent - Mail", dir: "Default", z: 1); w2.ownerBundleID = "com.google.Chrome"
    var w3 = win(3, "Sent - Mail", dir: "Profile 2", z: 2); w3.ownerBundleID = "com.google.Chrome"
    var app = win(4, "", z: 3, kind: .app, app: "GodTerm"); app.ownerBundleID = "com.google.Chrome.app.abc"
    let open = [w1, w2, w3, app]
    check(PreviewKeys.siteKey(w1) == PreviewKeys.siteKey(w2) && PreviewKeys.siteKey(w1) != PreviewKeys.siteKey(w3), "site key: same profile and site segment")
    check(PreviewKeys.exactKey(w1) != PreviewKeys.exactKey(w2), "exact keys differ for different full titles")
    check(PreviewKeys.exactKey(w1) == PreviewKeys.exactKey(win(9, "inbox - mail", dir: "Default", z: 0)), "exact key ignores case and unread counts")
    check(PreviewKeys.appKey(app) == "app:com.google.Chrome.app.abc" && PreviewKeys.profileKey(app) == nil && PreviewKeys.appKey(w1) == nil, "kind specific keys")
    var rules = PreviewRules()
    check(!open.contains { rules.isHidden($0) }, "nothing hidden by default")

    // THE BUG: hiding one window must hide only that window
    PreviewKeys.apply(.hideWindow, to: &rules, window: w1, profileName: "Dan", open: open)
    check(rules.isHidden(w1), "hidden window is hidden")
    check(!rules.isHidden(w2), "another window of the same profile and site stays visible")
    check(!rules.isHidden(w3), "a window of another profile stays visible")
    check(rules.windows.count == 1 && rules.sites.isEmpty && rules.profiles.isEmpty, "default hide creates a window rule only")
    check(rules.count == 1, "rule count")
    // an explicit site rule hides both windows of that site in that profile
    PreviewKeys.apply(.hideSite, to: &rules, window: w1, profileName: "Dan", open: open)
    check(rules.isHidden(w2) && rules.isHidden(w1) && !rules.isHidden(w3), "site rule hides all windows of the site in the profile")
    check(rules.matches(.site, key: PreviewKeys.siteKey(w1), in: open) == 2, "site rule shows how many open windows it affects")
    PreviewKeys.apply(.showSite, to: &rules, window: w1, profileName: nil, open: open)
    check(!rules.isHidden(w2) && rules.isHidden(w1), "removing the site rule leaves the window rule")
    // identical full titles: the exact key cannot tell them apart, so the rule is session-only and affects one window
    let twinA = win(10, "Dashboard - Mail", dir: "Default", z: 0), twinB = win(11, "Dashboard - Mail", dir: "Default", z: 1)
    var r2 = PreviewRules()
    PreviewKeys.apply(.hideWindow, to: &r2, window: twinA, profileName: "Dan", open: [twinA, twinB])
    check(r2.isHidden(twinA) && !r2.isHidden(twinB), "identical titles: only the chosen window is hidden")
    check(r2.isSessionOnly(twinA) && r2.windows.isEmpty, "identical titles: remembered for this session only, nothing persisted")
    // following a title change while the window lives
    var navigated = w1; navigated.pageTitle = "Compose - Mail"
    rules.sync([navigated, w2, w3])
    check(rules.isHidden(navigated) && !rules.isHidden(w2), "per-window rule follows the window through a title change")
    check(rules.windows[PreviewKeys.exactKey(navigated)] != nil && rules.windows[PreviewKeys.exactKey(w1)] == nil, "persisted key is re-keyed to the new title")
    // closed windows: the session entry lapses, the exact key stays for the next launch
    rules.sync([w2, w3])
    check(rules.sessionWindows.isEmpty && rules.windows.count == 1, "closed window: session rule lapses, exact key kept")
    var relaunched = navigated; relaunched.id = 99
    rules.sync([relaunched, w2])
    check(rules.isHidden(relaunched), "after a relaunch (new window id) the exact key still matches")
    rules.openExactCounts = [PreviewKeys.exactKey(relaunched): 2]
    check(!rules.isHidden(relaunched), "an exact rule never applies when two open windows share the key")
    rules.sync([relaunched, w2])
    PreviewKeys.apply(.hideProfile, to: &rules, window: w3, profileName: "Work", open: open)
    check(rules.isHidden(w3) && rules.matches(.profile, key: PreviewKeys.profileKey(w3)!, in: open) == 1, "profile rule")
    PreviewKeys.apply(.hideApp, to: &rules, window: app, profileName: nil, open: open)
    check(rules.isHidden(app) && rules.appRuleActive(app), "app rule")
    PreviewKeys.apply(.showApp, to: &rules, window: app, profileName: nil, open: open)
    PreviewKeys.apply(.showProfile, to: &rules, window: w3, profileName: nil, open: open)
    PreviewKeys.removeRule(.window, key: PreviewKeys.exactKey(navigated), from: &rules)
    check(rules.isEmpty, "all rules removed")

    // migration of rules written by older versions (all broad "profile + site" keys)
    let old = """
    {"windows":{"win:com.google.Chrome/Default|mail":"Dan · mail","app:x.y":"X"},"profiles":{"prof:com.google.Chrome/Profile 9":"Nine"},"apps":{}}
    """.data(using: .utf8)!
    let migrated = try! JSONDecoder().decode(PreviewRules.self, from: old)
    check(migrated.windows.isEmpty && migrated.sites.count == 1 && migrated.legacy == ["win:com.google.Chrome/Default|mail"], "old broad rules become site rules flagged as legacy")
    check(migrated.apps["app:x.y"] == "X" && migrated.profiles.count == 1, "old app and profile rules are kept")
    check(migrated.isHidden(w1) && migrated.isHidden(w2) && !migrated.isHidden(w3), "legacy site rule still hides what it used to (so it can be seen and removed)")
    var m2 = migrated
    PreviewKeys.removeRule(.site, key: "win:com.google.Chrome/Default|mail", from: &m2)
    check(!m2.isHidden(w1) && m2.legacy.isEmpty, "legacy rule can be removed")

    // persistence
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cs-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let rs = JSONStore<PreviewRules>(url: dir.appendingPathComponent("sub/rules.json"))
    check(rs.load() == nil, "missing file loads nil")
    var persist = PreviewRules()
    PreviewKeys.apply(.hideWindow, to: &persist, window: w1, profileName: "Dan", open: open)
    PreviewKeys.apply(.hideSite, to: &persist, window: w3, profileName: "Work", open: open)
    rs.save(persist)
    let loaded = rs.load()
    check(loaded.map { $0 == persist } == true, "rules round trip")
    check(loaded?.sessionWindows.isEmpty == true && loaded?.version == 2, "session rules are not persisted, version written")
    check(loaded?.isHidden(w1) == true && loaded?.isHidden(w3) == true && loaded?.isHidden(w2) == false, "reloaded rules behave the same")
    let us = JSONStore<UsageData>(url: dir.appendingPathComponent("usage.json"))
    us.save(d)
    check(us.load() == d, "usage round trip")
    try? "garbage".write(to: us.url, atomically: true, encoding: .utf8)
    check(us.load() == nil, "corrupt file loads nil")
}

func groupingExtraTests() {
    var a1 = win(1, "x", z: 5, kind: .app, app: "Zeta"); a1.ownerBundleID = "z"
    var a2 = win(2, "y", z: 6, kind: .app, app: "Alpha"); a2.ownerBundleID = "a"
    let g = Grouping.group([win(3, "t", z: 1), a1, a2], profiles: ["com.google.Chrome": profs], axMissing: true)
    check(g.map(\.title) == ["Chrome windows", "Apps"], "ax missing names the unidentified group: \(g.map(\.title))")
    check(g[0].subtitle?.contains("Accessibility") == true, "ax missing subtitle")
    check(g[1].items.map(\.appName) == ["Alpha", "Zeta"], "apps sorted by app name")
    let h = Grouping.group([win(3, "t", z: 1)], profiles: ["com.google.Chrome": profs])
    check(h[0].title == "Other windows", "without the flag it stays Other")
}

func fitTests() {
    let counts = [4, 3, 2]
    let big = GridMath.fitCardWidth(counts: counts, width: 3000, height: 1900, minW: 210, maxW: 700, spacing: 16, inset: 22, groupGap: 22)
    check(big == 700, "few windows on a big screen: max width \(big)")
    let small = GridMath.fitCardWidth(counts: counts, width: 1400, height: 900, minW: 210, maxW: 700, spacing: 16, inset: 22, groupGap: 22)
    let l = GridMath.layout(counts: counts, width: 1400, card: CardMetrics.size(small), spacing: 16, headerHeight: CardMetrics.header(small), groupGap: 22, inset: 22)
    check(small < 700 && small >= 210 && l.contentHeight <= 900.5, "shrinks until it fits: \(small) \(l.contentHeight)")
    let many = GridMath.fitCardWidth(counts: [60], width: 1000, height: 500, minW: 210, maxW: 700, spacing: 16, inset: 22, groupGap: 22)
    check(many == 210, "too many windows stop at the minimum: \(many)")
    check(GridMath.fitCardWidth(counts: [], width: 1000, height: 500, minW: 210, maxW: 700, spacing: 16, inset: 22, groupGap: 22) == 700, "empty")
    check(CardMetrics.height(300) > CardMetrics.previewHeight(300), "card taller than its preview")
    check(CardMetrics.scale(200) == 1 && CardMetrics.scale(2000) <= 1.6, "scale clamps")
}
func onboardingTests() {
    var st = OnboardingState()
    var s = PermSnapshot()
    let t0 = 1000.0
    check(Onboarding.currentStep(s, st) == .accessibility, "starts at Accessibility")
    check(Onboarding.shouldShowAtLaunch(s, st), "first launch shows onboarding")
    check(Onboarding.status(.accessibility, s, st, now: t0) == .notAsked, "not asked yet")
    Onboarding.markRequested(&st, .accessibility, now: t0)
    check(Onboarding.status(.accessibility, s, st, now: t0 + 2) == .waiting, "waiting after the request")
    check(Onboarding.status(.accessibility, s, st, now: t0 + 11) == .stuck, "stuck after 10 s")
    s.accessibility = true
    check(Onboarding.status(.accessibility, s, st, now: t0 + 12) == .granted, "granted")
    check(Onboarding.currentStep(s, st) == .screenRecording, "moves on to Screen Recording")
    Onboarding.markRequested(&st, .screenRecording, now: t0 + 20)
    check(Onboarding.status(.screenRecording, s, st, now: t0 + 22) == .waiting && Onboarding.status(.screenRecording, s, st, now: t0 + 25) == .stuck, "screen recording gets stuck after 4 s")
    // restart handling
    Onboarding.beginRestart(&st, for: .screenRecording)
    check(st.awaitingRestart && st.restartFor == "screenRecording", "restart recorded before relaunch")
    let data = try! JSONEncoder().encode(st)
    var st2 = try! JSONDecoder().decode(OnboardingState.self, from: data)
    check(st2 == st, "state survives the restart (persistence round trip)")
    var s2 = s; s2.screenRecording = true       // after the relaunch the grant is effective
    check(Onboarding.shouldShowAtLaunch(s2, st2), "after a restart the window shows even though required is met")
    check(Onboarding.resumeAfterLaunch(&st2) == true && !st2.awaitingRestart, "resume flag consumed")
    check(Onboarding.resumeAfterLaunch(&st2) == false, "second launch is not a resume")
    check(Onboarding.currentStep(s2, st2) == .extras, "resumes at the optional step with permissions green")
    check(Onboarding.status(.screenRecording, s2, st2, now: t0 + 30) == .granted, "just-granted permission is green")
    Onboarding.passExtras(&st2)
    check(Onboarding.currentStep(s2, st2) == .allSet, "all set")
    check(Onboarding.shouldShowAtLaunch(s2, st2), "not finished yet: still shown")
    Onboarding.finish(&st2)
    check(!Onboarding.shouldShowAtLaunch(s2, st2), "finished and satisfied: never shown again")
    // regressions
    var lost = s2; lost.accessibility = false
    check(Onboarding.shouldShowAtLaunch(lost, st2), "regression shows onboarding at launch")
    check(Onboarding.panelNeedsSetup(lost, st2), "Accessibility regression at panel open goes to setup")
    var lostSR = s2; lostSR.screenRecording = false
    check(!Onboarding.panelNeedsSetup(lostSR, st2), "Screen Recording regression only shows the card")
    check(Onboarding.shouldShowAtLaunch(lostSR, st2), "but is still reported at launch")
    check(!Onboarding.panelNeedsSetup(lost, OnboardingState()), "never finished: the panel card handles it")
    // granted on paper but not effective
    var stale = s2; stale.screenRecordingUsable = false
    check(Onboarding.status(.screenRecording, stale, st2, now: t0) == .needsRestart, "preflight true but capture fails: needs restart")
    var staleAX = s2; staleAX.accessibilityUsable = false
    check(Onboarding.status(.accessibility, staleAX, st2, now: t0) == .needsRestart && Onboarding.currentStep(staleAX, st2) == .accessibility, "stale Accessibility entry")
    // skipping previews
    var st3 = OnboardingState(); var s3 = PermSnapshot(); s3.accessibility = true
    check(Onboarding.currentStep(s3, st3) == .screenRecording, "SR step")
    Onboarding.skipPreviews(&st3)
    check(Onboarding.currentStep(s3, st3) == .extras && Onboarding.missingRequired(s3, st3).isEmpty, "skip previews: nothing required missing")
    s3.screenRecording = true
    Onboarding.normalise(&st3, s3)
    check(!st3.previewsSkipped, "skip forgotten once granted")
    // view model
    let vm0 = Onboarding.viewModel(PermSnapshot(), OnboardingState(), now: 0)
    check(vm0.step == .accessibility && vm0.rows.count == 7, "vm rows")
    check(vm0.rows[1].buttons.first?.kind == .requestAX && vm0.rows[1].buttons.first?.enabled == true, "AX button enabled on its step")
    check(vm0.rows[2].buttons.first?.enabled == false && vm0.rows[3].buttons.first?.enabled == false, "later steps are locked: prompts come one at a time")
    check(vm0.primary == nil && vm0.secondary == nil, "no footer on the first step")
    var sOK = PermSnapshot(); sOK.accessibility = true
    let vm1 = Onboarding.viewModel(sOK, OnboardingState(), now: 0)
    check(vm1.rows[1].state == .granted && vm1.rows[2].buttons.first?.enabled == true && vm1.secondary?.kind == .skipPreviews, "SR step with skip option")
    var stuckSt = OnboardingState(); stuckSt.requested["screenRecording"] = 0
    let vm2 = Onboarding.viewModel(sOK, stuckSt, now: 30)
    check(vm2.rows[2].buttons.map(\.kind) == [.restart, .openSRPane] && vm2.rows[2].hint != nil, "stuck SR offers restart and settings")
    check(Onboarding.viewModel(sOK, stuckSt, now: 30, canRestart: false).rows[2].buttons.map(\.kind) == [.openSRPane], "no restart button when it cannot restart")
    var allOK = PermSnapshot(); allOK.accessibility = true; allOK.screenRecording = true
    var done = OnboardingState(); done.extrasSeen = true
    let vm3 = Onboarding.viewModel(allOK, done, now: 0)
    check(vm3.step == .allSet && vm3.title == "All set" && vm3.primary?.kind == .done, "all set shows Done")
    let vm4 = Onboarding.viewModel(allOK, OnboardingState(), now: 0)
    check(vm4.step == .extras && vm4.primary?.kind == .continueExtras && vm4.rows[3].buttons.first?.enabled == true, "extras step enables optional rows")
    var noChrome = allOK; noChrome.chromeInstalled = false
    check(Onboarding.viewModel(noChrome, done, now: 0).rows[6].state == .warning, "Chrome missing is a warning, not a blocker")
    // Full Disk Access is the first, required step
    var fda = PermSnapshot(); fda.chromeDataReadable = false; fda.accessibility = true; fda.screenRecording = true
    check(Onboarding.currentStep(fda, OnboardingState()) == .fullDiskAccess && Onboarding.missingRequired(fda, OnboardingState()) == [.fullDiskAccess], "Full Disk Access comes first and is required")
    let fdaVM = Onboarding.viewModel(fda, OnboardingState(), now: 0)
    check(fdaVM.rows[0].id == "fullDiskAccess" && fdaVM.rows[0].buttons.first?.kind == .openFullDiskAccess && fdaVM.rows[0].buttons.first?.enabled == true, "one button opens the Full Disk Access pane")
    var fda2 = PermSnapshot(); fda2.chromeDataReadable = false
    check(Onboarding.viewModel(fda2, OnboardingState(), now: 0).rows[1].buttons.first?.enabled == false, "later steps wait until Full Disk Access is granted")
    var fdaDone = OnboardingState(); fdaDone.finished = true; fdaDone.extrasSeen = true
    check(Onboarding.shouldShowAtLaunch(fda, fdaDone) && Onboarding.panelNeedsSetup(fda, fdaDone), "a later Full Disk Access failure (after an upgrade) brings Setup back at launch and at panel open")
    var fdaReq = OnboardingState(); fdaReq.requested["fullDiskAccess"] = 0
    check(Onboarding.status(.fullDiskAccess, fda, fdaReq, now: 2) == .waiting && Onboarding.status(.fullDiskAccess, fda, fdaReq, now: 6) == .stuck, "waiting, then stuck after 4 s")
    check(Onboarding.viewModel(fda, fdaReq, now: 6).rows[0].buttons.map(\.kind) == [.restart, .openFullDiskAccess], "stuck: restart and settings")
    var fdaOK = fda; fdaOK.chromeDataReadable = true; fdaOK.probes = ["fullDiskAccess": "read Local State (40 KB); listed 31 entries"]
    let fdaGreen = Onboarding.viewModel(fdaOK, OnboardingState(), now: 0)
    check(fdaGreen.rows[0].state == .granted && fdaGreen.rows[0].detail == "read Local State (40 KB); listed 31 entries" && fdaGreen.step == .extras, "granted: green check, probe detail shown, moves on")
    // remote debugging row (opt-in)
    var rdSnap = allOK
    let rdOff = Onboarding.viewModel(rdSnap, OnboardingState(), now: 0).rows[5]
    check(rdOff.id == "remoteDebugging" && rdOff.state == .optionalOff && rdOff.buttons.first?.kind == .openChromeSwitch && rdOff.buttons.first?.enabled == true, "remote debugging is off by default and offered at the extras step")
    check(rdOff.why.contains("approve") && rdOff.why.contains("any program"), "security implications are stated")
    check(Onboarding.viewModel(PermSnapshot(), OnboardingState(), now: 0).rows[5].buttons.first?.enabled == false, "not offered before the required steps")
    rdSnap.remoteDebugging = .noPortFile
    let rdWait = Onboarding.viewModel(rdSnap, OnboardingState(), now: 0).rows[5]
    check(rdWait.state == .active && rdWait.hint?.contains("chrome://inspect/#remote-debugging") == true && rdWait.buttons.map(\.kind) == [.openChromeSwitch, .disableRD], "waiting for Chrome's switch")
    rdSnap.remoteDebugging = .ready
    check(Onboarding.viewModel(rdSnap, OnboardingState(), now: 0).rows[5].buttons.first?.kind == .connectRD, "ready: Connect")
    rdSnap.remoteDebugging = .connecting
    check(Onboarding.viewModel(rdSnap, OnboardingState(), now: 0).rows[5].statusText.contains("Approve"), "connecting: asks the user to approve")
    rdSnap.remoteDebugging = .connected(tabs: 26, profiles: 3)
    let rdOn = Onboarding.viewModel(rdSnap, OnboardingState(), now: 0).rows[5]
    check(rdOn.state == .granted && rdOn.statusText == "Connected: 26 tabs, 3 profiles", "connected summary")
    rdSnap.remoteDebugging = .failed("Chrome refused or closed the connection")
    let rdFail = Onboarding.viewModel(rdSnap, OnboardingState(), now: 0).rows[5]
    check(rdFail.state == .warning && rdFail.buttons.first?.title == "Try again", "failed: try again")
    check(Onboarding.parseFake("rd=connected").remoteDebugging == .connected(tabs: 26, profiles: 3) && Onboarding.parseFake("rd=nopf").remoteDebugging == .noPortFile, "fake rd states")
    check(Onboarding.parseFake("ax=1,sr=0,srusable=0,junk,chrome=1") == PermSnapshot(accessibility: true, accessibilityUsable: nil, screenRecording: false, screenRecordingUsable: false, chromeInstalled: true, launchAtLogin: false, automation: false), "fake permission parser")
}

func tabTests() {
    var p = TabTitleParser.parse("Inbox - Mail - Memory usage - 115 MB")
    check(p.title == "Inbox - Mail" && p.memoryMB == 115 && !p.high, "memory suffix parsed, dashes in title kept")
    p = TabTitleParser.parse("Chat | Teams - High memory usage - 1,009 MB")
    check(p.title == "Chat | Teams" && p.memoryMB == 1009 && p.high, "thousands separator and high flag")
    p = TabTitleParser.parse("Page - Memory usage - 96.6 MB")
    check(p.memoryMB == 96.6, "decimal")
    p = TabTitleParser.parse("Big - Memory usage - 1.5 GB")
    check(p.memoryMB == 1536, "GB")
    p = TabTitleParser.parse("Tiny - Memory usage - 512 KB")
    check(p.memoryMB == 0.5, "KB")
    p = TabTitleParser.parse("Song - Audio playing - Memory usage - 80 MB")
    check(p.title == "Song" && p.audible && p.memoryMB == 80, "audio marker")
    p = TabTitleParser.parse("Docs, Pinned - Memory usage - 70 MB")
    check(p.title == "Docs" && p.pinned, "pinned marker")
    p = TabTitleParser.parse("Plain title")
    check(p.title == "Plain title" && p.memoryMB == nil, "no metadata: nothing invented")
    p = TabTitleParser.parse("Memory usage - 5 MB")
    check(p.memoryMB == nil && p.title == "Memory usage - 5 MB", "title that only looks like metadata")
    check(TabLogic.host("https://www.example.com/a?b=1#c") == "example.com", "host strips www")
    check(TabLogic.host("chrome://settings/privacy") == "settings", "chrome scheme host")
    check(TabLogic.host(nil) == nil && TabLogic.host("not a url") == nil, "bad urls")
    check(TabLogic.normalizedURL("HTTPS://A.com/x/#frag") == "https://a.com/x", "url normalisation")
    var tabs = [TabInfo(windowID: 1, index: 0, title: "a", url: "https://x.com/a"), TabInfo(windowID: 1, index: 1, title: "b", url: "https://x.com/a#top"),
                TabInfo(windowID: 1, index: 2, title: "c", url: "https://y.com"), TabInfo(windowID: 1, index: 3, title: "d", url: nil),
                TabInfo(windowID: 1, index: 4, title: "e", url: "https://x.com/a/")]
    check(TabLogic.duplicates(tabs) == [1, 4], "duplicates keep the first, ignore fragments and trailing slash")
    tabs[4].active = true
    check(TabLogic.duplicates(tabs) == [0, 1], "active duplicate is kept")
    tabs[1].pinned = true
    check(TabLogic.duplicates(tabs) == [0, 4], "pinned duplicate is kept")
    check(TabLogic.duplicates([TabInfo(windowID: 1, index: 0, title: "n", url: nil), TabInfo(windowID: 1, index: 1, title: "n", url: nil)]).isEmpty, "unknown urls are never duplicates")
    check(TabLogic.duplicates([TabInfo(windowID: 1, index: 0, title: "n", url: "chrome://newtab/"), TabInfo(windowID: 1, index: 1, title: "n", url: "chrome://newtab/")]).isEmpty, "new tabs are not duplicates")

    func e(_ w: UInt32, _ i: Int, _ t: String, _ mb: Double?, _ prof: String = "P", z: Int = 0, url: String? = nil) -> TabEntry {
        TabEntry(tab: TabInfo(windowID: w, index: i, title: t, memoryMB: mb, url: url), windowTitle: "W\(w)", profileName: prof, browserID: "b", windowZ: z)
    }
    let es = [e(1, 0, "beta", 100), e(1, 1, "Alpha", nil), e(2, 0, "gamma", 900, "Q", z: 1), e(2, 1, "delta", 100, "Q", z: 1)]
    check(TabLogic.sort(es, by: .memory).map(\.tab.title) == ["gamma", "beta", "delta", "Alpha"], "memory desc, unknown last, stable ties")
    check(TabLogic.sort(es, by: .title).map(\.tab.title) == ["Alpha", "beta", "delta", "gamma"], "title sort")
    check(TabLogic.sort(es.reversed(), by: .window).map(\.tab.title) == ["beta", "Alpha", "gamma", "delta"], "window order then tab index")
    check(TabLogic.filter(es, query: "q delta").count == 1 && TabLogic.filter(es, query: "").count == 4, "filter by profile and title")
    check(TabLogic.filter([e(1, 0, "x", nil, url: "https://site.org/p")], query: "site.org").count == 1, "filter by url")
    let g = TabLogic.group(TabLogic.sort(es, by: .memory), by: .profile)
    check(g.map(\.title) == ["Q", "P"] && g[0].entries.count == 2, "groups follow the sort order")
    check(TabLogic.group(es, by: .window).map(\.key) == ["w1", "w2"], "group by window")
    check(TabLogic.group(es, by: .none).count == 1, "no grouping")
    let wm = TabLogic.windowMemory([TabInfo(windowID: 1, index: 0, title: "", memoryMB: 100), TabInfo(windowID: 1, index: 1, title: "", memoryMB: 50)])
    check(wm.mb == 150 && wm.complete && TabLogic.memoryLabel(wm) == "150 MB", "window memory sums complete data")
    let part = TabLogic.windowMemory([TabInfo(windowID: 1, index: 0, title: "", memoryMB: 2048), TabInfo(windowID: 1, index: 1, title: "")])
    check(!part.complete && TabLogic.memoryLabel(part) == "≥ 2.0 GB", "partial sums are marked, not presented as totals")
    check(TabLogic.memoryLabel(TabLogic.windowMemory([TabInfo(windowID: 1, index: 0, title: "")])) == nil, "no data: no number")
    check(TabLogic.formatMB(5.25) == "5.2 MB" || TabLogic.formatMB(5.25) == "5.3 MB", "format small")
    var w1 = win(1, "A", z: 2); w1.memoryMB = 50; w1.tabCount = 3
    var w2 = win(2, "b", z: 0); w2.memoryMB = 900; w2.tabCount = 1
    let w3 = win(3, "C", z: 1)
    check(TabLogic.sortWindows([w1, w2, w3], by: .memory).map(\.id) == [2, 1, 3], "window memory sort, unknown last")
    check(TabLogic.sortWindows([w1, w2, w3], by: .tabs).map(\.id) == [1, 2, 3], "window tab count sort")
    check(TabLogic.sortWindows([w1, w2, w3], by: .title).map(\.id) == [1, 2, 3], "window title sort")
    check(TabLogic.sortWindows([w1, w2, w3], by: .recent).map(\.id) == [2, 3, 1], "window recent sort")
    let flat = Grouping.group([w1, w2, w3], profiles: [:], sort: .memory)
    check(flat.count == 1 && flat[0].items.map(\.id) == [2, 1, 3] && flat[0].title == "All windows", "non-profile window sort gives one flat group")
    check(TabLogic.matchScriptWindow(stripTitles: ["a", "b"], script: [["x"], ["a", "b"]]) == 1, "script window matched by title sequence")
    check(TabLogic.matchScriptWindow(stripTitles: ["a"], script: [["a"], ["a"]]) == nil, "ambiguous match refused")
    check(TabLogic.matchScriptWindow(stripTitles: ["a"], script: []) == nil, "no script windows")
}

func confirmTests() {
    let c = Confirm.tabs(count: 3, windows: 2)
    check(c.title == "Close 3 tabs?" && c.destructive == "Close 3 tabs" && c.message.contains("3 tabs in 2 windows") && c.message.contains("Unsaved"), "tabs confirmation states counts and warns")
    check(Confirm.tabs(count: 1, windows: 1).message.hasPrefix("1 tab in 1 window"), "singular")
    check(Confirm.window(tabs: 5, name: "Docs").message.contains("5 tabs") && Confirm.window(tabs: 1, name: nil).message.contains("1 tab"), "window confirmation")
    let p = Confirm.profile(name: "Work", windows: 2, tabs: 14)
    check(p.title.contains("Work") && p.message.contains("2 windows with 14 tabs") && p.destructive == "Close 2 windows", "profile confirmation")
    let q = Confirm.quit(browser: "Google Chrome", windows: 7, tabs: 40)
    check(q.destructive == "Quit Google Chrome" && q.message.contains("7 windows") && q.message.contains("never forced"), "quit confirmation")
}

func undoTests() {
    var u = UndoStack()
    check(u.current(now: 0) == nil, "empty undo")
    let a = u.push(title: "a", url: "https://a", windowID: 1, now: 100)
    check(u.current(now: 105)?.id == a.id, "toast within 8 s")
    check(u.current(now: 108.5) == nil, "toast expires")
    let b = u.push(title: "b", url: nil, windowID: 2, now: 110)
    check(u.current(now: 111)?.id == b.id, "latest entry wins")
    check(u.remaining(now: 114) == 4, "remaining time")
    check(u.take(now: 111)?.title == "b" && u.current(now: 111) == nil, "undo consumes the entry")
    _ = u.push(title: "c", url: nil, windowID: 1, now: 200)
    _ = u.push(title: "d", url: nil, windowID: 1, now: 220)
    check(u.entries.count == 1, "expired entries are dropped on push")
}

func processTests() {
    check(ProcessClassifier.classify(args: ["/x/Google Chrome"]).0 == .browser, "no --type is the browser")
    check(ProcessClassifier.classify(args: ["h", "--type=renderer", "--renderer-client-id=5"]) == (.renderer, "5"), "renderer with client id")
    check(ProcessClassifier.classify(args: ["h", "--type=renderer", "--extension-process"]).0 == .extensionRenderer, "extension renderer")
    check(ProcessClassifier.classify(args: ["h", "--type=gpu-process"]).0 == .gpu, "gpu")
    check(ProcessClassifier.classify(args: ["h", "--type=utility", "--utility-sub-type=network.mojom.NetworkService"]).0 == .utility("Network service"), "utility subtype name: \(ProcessClassifier.classify(args: ["h", "--type=utility", "--utility-sub-type=network.mojom.NetworkService"]).0)")
    check(ProcessClassifier.classify(args: ["h", "--type=utility"]).0 == .utility(""), "utility without subtype")
    let ps = [ProcInfo(pid: 1, kind: .browser, footprintMB: 500, app: "c"), ProcInfo(pid: 2, kind: .renderer, footprintMB: 300, app: "c"),
              ProcInfo(pid: 3, kind: .renderer, footprintMB: 700, app: "c"), ProcInfo(pid: 4, kind: .gpu, footprintMB: 200, app: "c"), ProcInfo(pid: 5, kind: .utility("x"), footprintMB: 50, app: "c")]
    let t = ProcessClassifier.totals(ps)
    check(t.total == 1750 && t.byBucket.map(\.0) == ["renderers", "browser", "GPU", "other"] && t.byBucket[0].1 == 1000, "totals by bucket")
    check(ProcessClassifier.sorted(ps).map(\.pid) == [3, 1, 2, 4, 5], "processes sorted by memory")
}

func tabLayoutTests() {
    let l = TabListMath.list(counts: [2, 1], width: 500, rowHeight: 40, headerHeight: 30, gap: 4, inset: 20)
    check(l.tabFrames.count == 3 && l.headerFrames.count == 2, "list layout counts")
    check(l.tabFrames[1].minY == l.tabFrames[0].maxY + 4 && l.tabFrames[0].width == 460, "list rows stack")
    check(l.tabFrames[2].minY > l.tabFrames[1].maxY && l.contentHeight > l.tabFrames[2].maxY, "next group below the previous")
    let g = TabListMath.gallery(counts: [5], width: 700, minCell: 200, cellHeight: 90, headerHeight: 30, gap: 10, inset: 20)
    check(g.tabFrames.count == 5 && g.tabFrames[0].minY == g.tabFrames[2].minY && g.tabFrames[3].minY > g.tabFrames[0].minY, "gallery wraps (3 columns)")
    check(abs(g.tabFrames[2].maxX - (700 - 20)) < 0.01, "gallery cells stretch to the row width")
    let n = TabListMath.gallery(counts: [2], width: 100, minCell: 200, cellHeight: 90, headerHeight: 30, gap: 10, inset: 20)
    check(n.tabFrames[1].minY > n.tabFrames[0].minY, "narrow: one column")
    check(TabListMath.list(counts: [], width: 500, rowHeight: 40, headerHeight: 30, gap: 4, inset: 20).tabFrames.isEmpty, "empty list")
}

func profileMatcherTests() {
    let ps = [ProfileInfo(dir: "Default", name: "Personal", colorARGB: 0, order: 0, aliases: ["Alex (Personal)", "Alex"]),
              ProfileInfo(dir: "Profile 2", name: "Work", colorARGB: 0, order: 1),
              ProfileInfo(dir: "Profile 3", name: "Work", colorARGB: 0, order: 2),
              ProfileInfo(dir: "Profile 4", name: "Studio", colorARGB: 0, order: 3)]
    check(ProfileMatcher.resolve(buttonLabels: ["Back", "Alex (Personal)", "Reload"], profiles: ps) == "Default", "avatar button with Given (Name)")
    check(ProfileMatcher.resolve(buttonLabels: ["Studio"], profiles: ps) == "Profile 4", "plain name")
    check(ProfileMatcher.resolve(buttonLabels: ["Work"], profiles: ps) == nil, "two profiles with the same name are ambiguous")
    check(ProfileMatcher.resolve(buttonLabels: ["Studio Menace bookmark folder"], profiles: ps) == nil, "labels must match exactly, not contain the name")
    check(ProfileMatcher.resolve(buttonLabels: [], profiles: ps) == nil, "no buttons")
    check(ProfileMatcher.special(buttonLabels: ["Back", "Incognito"]) == "Incognito" && ProfileMatcher.special(buttonLabels: ["Guest"]) == "Guest" && ProfileMatcher.special(buttonLabels: ["Work"]) == nil, "incognito and guest windows are recognised")
}

func mergeTests() {
    func w(_ id: UInt32, _ title: String, dir: String? = "Default", frame: CGRect, kind: WindowKind = .browser) -> WindowItem {
        var x = win(id, title, dir: dir, z: Int(id), kind: kind); x.frame = frame; return x
    }
    func ew(_ inst: String, _ id: Int, frame: CGRect, titles: [String], active: Int = 0, state: String = "normal") -> ExtWindow {
        ExtWindow(instance: inst, id: id, frame: frame, state: state, type: "normal", incognito: false,
                  tabs: titles.enumerated().map { ExtTab(id: "\(id * 100 + $0.offset)", index: $0.offset, title: $0.element, url: "https://x.test/\($0.offset)", active: $0.offset == active) })
    }
    let f1 = CGRect(x: 0, y: 0, width: 1000, height: 800), f2 = CGRect(x: 100, y: 50, width: 900, height: 700), f3 = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let wins = [w(1, "Alpha", frame: f1), w(2, "Beta", dir: "Profile 2", frame: f2)]
    // matching
    check(TabMerge.matchWindows(ext: [ew("a", 10, frame: f2.offsetBy(dx: 2, dy: 1), titles: ["Beta"])], windows: wins) == [0: 2], "match by frame within tolerance")
    let twin = [w(1, "Alpha", frame: f1), w(3, "Gamma", frame: f3)]
    check(TabMerge.matchWindows(ext: [ew("a", 10, frame: f1, titles: ["Gamma"])], windows: twin) == [0: 3], "same frame: the active tab title breaks the tie")
    check(TabMerge.matchWindows(ext: [ew("a", 10, frame: CGRect(x: 5000, y: 5000, width: 800, height: 600), titles: ["Beta"], state: "minimized")], windows: wins) == [0: 2], "frame mismatch falls back to a unique title")
    check(TabMerge.matchWindows(ext: [ew("a", 10, frame: f1, titles: ["Nope"])], windows: twin).isEmpty, "ambiguous same-frame window without a title match stays unmatched")
    check(TabMerge.matchWindows(ext: [ew("a", 10, frame: f1, titles: ["Alpha"]), ew("a", 11, frame: f1, titles: ["Alpha"])], windows: [wins[0]]).count == 1, "a window is matched once")
    // merge: helper is the source of truth, accessibility supplies memory
    var axTabs = [TabInfo(windowID: 1, index: 0, title: "Alpha", memoryMB: 120), TabInfo(windowID: 1, index: 1, title: "Dup", memoryMB: 50, memoryHigh: false), TabInfo(windowID: 1, index: 2, title: "Dup", memoryMB: 900, memoryHigh: true)]
    axTabs[0].active = true
    let e1 = ew("inst1", 10, frame: f1, titles: ["Alpha", "Dup", "Dup", "Only in helper"])
    let r = TabMerge.merge(ax: [1: .tabs(axTabs), 2: .notVisible], windows: wins, ext: [e1])
    check(r.tabs[1]?.count == 4 && r.status[1] == .readable(4, .both), "helper tab list wins (4 tabs), source both")
    check(r.tabs[1]?.map(\.memoryMB) == [120, 50, 900, nil], "memory figures paired by title in order, none invented")
    check(r.tabs[1]?.map(\.title) == ["Alpha", "Dup", "Dup", "Only in helper"] && r.tabs[1]?.map(\.index) == [0, 1, 2, 3] && r.tabs[1]?[0].active == true, "Accessibility order and active tab applied to the CDP list")
    var shuffled = [TabInfo(windowID: 1, index: 0, title: "c"), TabInfo(windowID: 1, index: 1, title: "a"), TabInfo(windowID: 1, index: 2, title: "z")]
    TabMerge.reorder(&shuffled, like: [TabInfo(windowID: 1, index: 0, title: "a", active: true), TabInfo(windowID: 1, index: 1, title: "c")])
    check(shuffled.map(\.title) == ["a", "c", "z"] && shuffled[0].active && !shuffled[1].active, "reorder: known tabs in Accessibility order, unknown ones last")
    check(r.tabs[1]?[2].memoryHigh == true && r.tabs[1]?[0].extTabID == "1000", "flags and helper ids carried")
    check(r.status[2] == .unreadable(TabMerge.otherSpace) && r.tabs[2] == nil, "window nobody can read is marked, not dropped")
    check(r.instanceProfile == ["inst1": "Default"], "instance profile voted from matched windows")
    // ax only
    let r2 = TabMerge.merge(ax: [1: .tabs(axTabs), 2: .noTabStrip("popup")], windows: wins, ext: [])
    check(r2.status[1] == .readable(3, .accessibility) && r2.status[2] == .noTabStrip("popup") && r2.tabs[2] == nil, "without a helper: accessibility tabs and no-strip windows")
    // helper-only window with profile known from a previous session
    let r3 = TabMerge.merge(ax: [:], windows: [wins[0]], ext: [ew("inst9", 77, frame: CGRect(x: 9000, y: 0, width: 500, height: 500), titles: ["Hidden"])], knownInstances: ["inst9": "Profile 5"])
    check(r3.extraWindows.count == 1 && r3.extraWindows[0].profileDir == "Profile 5" && r3.extraWindows[0].id >= TabMerge.syntheticBase, "helper-only window gets a synthetic id and the remembered profile")
    check(r3.tabs[r3.extraWindows[0].id]?.count == 1, "helper-only tabs are kept")
    // a window with no profile learns it from the helper
    var noProf = wins[0]; noProf.profileDir = nil
    let r4 = TabMerge.merge(ax: [:], windows: [noProf], ext: [e1], knownInstances: ["inst1": "Profile 7"])
    check(r4.profileForWindow[1] == "Profile 7", "profile learned through the helper")
    // coverage
    func pn(_ x: WindowItem) -> String { x.profileDir ?? "Other windows" }
    let cov = TabMerge.coverage(windows: wins + [w(3, "Pop", dir: nil, frame: f3)], status: [1: .readable(7, .accessibility), 2: .unreadable(TabMerge.otherSpace), 3: .noTabStrip("popup")], profileName: pn, helperConnected: false)
    check(cov.hasGaps && cov.text.contains("Default: 7 tabs") && cov.text.contains("Profile 2: 1 window not readable (other Space)") && cov.text.contains("allow remote debugging in Chrome or switch Space") && cov.text.contains("1 app/popup window without tabs"), "coverage text names the gap: \(cov.text)")
    check(cov.unreadable.map { $0.0.id } == [2], "unreadable list")
    let cov2 = TabMerge.coverage(windows: wins, status: [1: .readable(7, .both), 2: .readable(2, .helper)], profileName: pn, helperConnected: true)
    check(!cov2.hasGaps && cov2.text == "Default: 7 tabs  ·  Profile 2: 2 tabs", "complete coverage has no gaps: \(cov2.text)")
    let notes = TabMerge.noteTabs(for: cov.unreadable)
    check(notes[2]?.note?.hasPrefix("Tabs not readable") == true && notes[2]?.index == -1, "note rows for unreadable windows")
}

func processIdentityTests() {
    check(TaskManagerTable.memoryMB("84,812K") == 84812.0 / 1024, "memory in K")
    check(TaskManagerTable.memoryMB("1.5 GB") == 1536 && TaskManagerTable.memoryMB("512 MB") == 512, "memory in GB and MB")
    check(TaskManagerTable.memoryMB("n/a") == nil && TaskManagerTable.memoryMB("") == nil, "bad memory text")
    check(TaskManagerTable.classify("Tab: Inbox - Mail") == (.tab, "Inbox - Mail"), "tab row")
    check(TaskManagerTable.classify("Extension: Ad Blocker") == (.extensionTask, "Ad Blocker") && TaskManagerTable.classify("GPU Process").0 == .gpu && TaskManagerTable.classify("Browser").0 == .browser, "other rows")
    check(TaskManagerTable.classify("Subframe: https://ads.example.com/").0 == .subframe && TaskManagerTable.classify("Service Worker: https://a.example/sw.js").0 == .serviceWorker && TaskManagerTable.classify("Utility: Network Service") == (.utility, "Network Service"), "frames, workers, utility")
    let rows = TaskManagerTable.parse(headers: ["Task", "Memory footprint", "CPU", "Network", "Process ID"],
        rows: [["Browser", "98,000K", "1.0", "0", "100"], ["Tab: Inbox", "420,000K", "2.0", "0", "201"], ["Tab: Docs", "300,000K", "0.0", "0", "202"], ["Tab: Docs", "310,000K", "0.0", "0", "203"], ["Extension: Ad Blocker", "50,000K", "0", "0", "301"], ["Tab: Shared A", "100,000K", "0", "0", "400"], ["Tab: Shared B", "100,000K", "0", "0", "400"], ["", "1K", "0", "0", "9"]])
    check(rows.count == 7 && rows[1].pid == 201 && rows[1].kind == .tab, "table parsed with a Process ID column, empty names skipped")
    check(TaskManagerTable.parse(headers: [], rows: [["Tab: X", "10,240K"]]).first?.memoryMB == 10, "no headers: name then memory")
    check(TaskManagerTable.parse(headers: ["Memory footprint", "Task"], rows: [["5,120K", "Tab: Y"]]).first?.detail == "Y", "columns found by header text")
    func tab(_ title: String, _ prof: String, _ win: UInt32, _ idx: Int, mem: Double? = nil) -> TabEntry {
        TabEntry(tab: TabInfo(windowID: win, index: idx, title: title, memoryMB: mem), windowTitle: "W\(win)", profileName: prof, browserID: "b", windowZ: 0)
    }
    let procs = [ProcInfo(pid: 100, kind: .browser, footprintMB: 96, app: "c"), ProcInfo(pid: 201, kind: .renderer, footprintMB: 410, app: "c", clientID: "5"),
                 ProcInfo(pid: 202, kind: .renderer, footprintMB: 293, app: "c"), ProcInfo(pid: 203, kind: .renderer, footprintMB: 303, app: "c"),
                 ProcInfo(pid: 301, kind: .extensionRenderer, footprintMB: 49, app: "c"), ProcInfo(pid: 400, kind: .renderer, footprintMB: 97, app: "c"), ProcInfo(pid: 500, kind: .renderer, footprintMB: 20, app: "c")]
    let tabs = [tab("Inbox", "Work", 1, 0), tab("Docs", "Work", 1, 1), tab("Docs", "Personal", 2, 0), tab("Shared A", "Work", 1, 2), tab("Shared B", "Work", 1, 3)]
    let ids = ProcessIdentifier.fromTaskManager(procs: procs, rows: rows, tabs: tabs)
    check(ids[201]?.confidence == .matched && ids[201]?.profile == "Work" && ids[201]?.windowTitle == "W1" && ids[201]?.tabKey == "1#0", "tab row matched to its tab, profile and window by process id")
    check(ids[202]?.confidence == .ambiguous && ids[202]?.reason.contains("2 tabs share this title") == true && ids[202]?.reason.contains("Personal, Work") == true && ids[202]?.profile == nil, "same title in two profiles is ambiguous, never guessed")
    check(ids[301]?.name == "Ad Blocker" && ids[301]?.kind == "Extension" && ids[301]?.confidence == .matched, "extension name")
    check(ids[400]?.sharedBy == 2 && ids[400]?.reason.contains("shared by 2 tabs") == true, "a process shared by two tabs says so")
    check(ids[500] == nil && ids[100]?.kind == "Browser", "processes Chrome did not list stay unidentified")
    // no Process ID column: memory matching, probable only
    let noPID = TaskManagerTable.parse(headers: ["Task", "Memory footprint"], rows: [["Tab: Inbox", "420,000K"], ["GPU Process", "2,000K"], ["Tab: Twin A", "98,000K"], ["Tab: Twin B", "98,500K"]])
    let ids2 = ProcessIdentifier.fromTaskManager(procs: procs, rows: noPID, tabs: tabs)
    check(ids2[201]?.confidence == .probable && ids2[201]?.reason.contains("no Process ID column") == true, "without Process ID: unique memory match is only probable")
    check(ids2[400] == nil && ids2[100] == nil, "ambiguous memory (two rows near one process) is not matched")
    // value matching against Chrome's per-tab figures
    let figTabs = [tab("Inbox", "Work", 1, 0, mem: 412), tab("Docs", "Work", 1, 1, mem: 290), tab("Far", "Work", 1, 2, mem: 5000), tab("Twin1", "Work", 1, 3, mem: 303), tab("Twin2", "Work", 1, 4, mem: 304)]
    let vals = ProcessIdentifier.fromValues(procs: procs, tabs: figTabs)
    check(vals[201]?.tabTitle == "Inbox" && vals[201]?.confidence == .probable && vals[201]?.reason.contains("only one near") == true, "value match: probable with a reason")
    check(vals[202]?.tabTitle == "Docs", "value match within tolerance")
    check(vals[203] == nil, "two tabs near one process: no guess")
    check(vals[100] == nil, "only renderer processes are value-matched")
    let strong = ProcIdentity(pid: 201, name: "Inbox", kind: "Tab", confidence: .matched, reason: "tm")
    check(ProcessIdentifier.merge([201: strong], vals)[201]?.confidence == .matched, "a guess never replaces a matched identity")
    check(ProcessIdentifier.merge(vals, [201: strong])[201]?.confidence == .matched, "a matched identity replaces a guess")
    // rows, grouping, filter
    let all = procs.map { ProcRow(proc: $0, identity: ids[$0.pid]) }
    check(all.first { $0.proc.pid == 500 }?.name == "Renderer (not identified)" && all.first { $0.proc.pid == 500 }?.confidence == .unknown, "unknown renderer: friendly label, unknown badge")
    check(all.first { $0.proc.pid == 500 }?.detail.contains("Identify processes") == true, "unknown rows explain what to do")
    check(all.first { $0.proc.pid == 100 }?.confidence == .matched && ProcRow(proc: ProcInfo(pid: 7, kind: .gpu, footprintMB: 1, app: "c"), identity: nil).name == "GPU process", "non-tab processes get friendly names")
    check(ProcRow(proc: ProcInfo(pid: 8, kind: .utility("Network service"), footprintMB: 1, app: "c"), identity: nil).name == "Network service", "utility name")
    check(all.first { $0.proc.pid == 201 }?.detail == "Work · W1", "detail line: profile and window (tab title equals the name)")
    check(ProcGrouping.filter(all, query: "personal").count == 0 && ProcGrouping.filter(all, query: "work").count >= 2 && ProcGrouping.filter(all, query: "ad block").count == 1 && ProcGrouping.filter(all, query: "201").count == 1, "filter matches profile, extension name, pid")
    let byProfile = ProcGrouping.group(all, by: .profile)
    check(byProfile.first?.title == "Work" || byProfile.first?.title == "Not tied to a profile", "groups ordered by their largest member")
    check(abs(byProfile.reduce(0) { $0 + $1.totalMB } - procs.reduce(0) { $0 + $1.footprintMB }) < 0.001, "group totals add up")
    check(ProcGrouping.group(all, by: .type).map(\.title).contains("Tab") && ProcGrouping.group(all, by: .none).count == 1, "group by type and none")
    check(ProcGrouping.group(all, by: .window).contains { $0.title == "W1" }, "group by window")
}

// synthetic SNSS files (the same layout Chrome writes) for the session parser
func sCmd(_ id: UInt8, _ payload: [UInt8]) -> [UInt8] { let n = payload.count + 1; return [UInt8(n & 0xFF), UInt8(n >> 8), id] + payload }
func le(_ v: Int32) -> [UInt8] { let u = UInt32(bitPattern: v); return [UInt8(u & 0xFF), UInt8((u >> 8) & 0xFF), UInt8((u >> 16) & 0xFF), UInt8(u >> 24)] }
func sNav(tab: Int32, index: Int32, title: String, url: String = "https://never.example/secret?token=abc") -> [UInt8] {
    var body: [UInt8] = le(tab) + le(index) + le(Int32(url.utf8.count)) + Array(url.utf8)
    while body.count % 4 != 0 { body.append(0) }
    let t = Array(title.utf16)
    body += le(Int32(t.count)); for u in t { body += [UInt8(u & 0xFF), UInt8(u >> 8)] }
    while body.count % 4 != 0 { body.append(0) }
    body += le(0) + le(0)                       // trailing fields (page state length, transition) that the parser ignores
    return sCmd(6, le(Int32(body.count)) + body)
}
func sFile(_ cmds: [[UInt8]], version: Int32 = 1) -> Data { Data([0x53, 0x4E, 0x53, 0x53] + le(version) + cmds.flatMap { $0 }) }

func sessionTests() {
    func snap(_ files: [Data]) -> SessionSnapshot { let m = SessionModel(); for f in files { try? m.feed(f) }; return m.snapshot() }
    let f1 = sFile([sCmd(0, le(10) + le(1)), sCmd(2, le(1) + le(0)), sNav(tab: 1, index: 0, title: "First page"), sNav(tab: 1, index: 1, title: "Second  Page"), sCmd(7, le(1) + le(1)),
                    sCmd(0, le(10) + le(2)), sCmd(2, le(2) + le(1)), sNav(tab: 2, index: 0, title: "Other tab"), sCmd(7, le(2) + le(0)), sCmd(8, le(10) + le(1))])
    let s1 = snap([f1])
    check(s1.titles == ["second page", "other tab"], "current navigation entry per tab, normalised: \(s1.titles)")
    check(s1.activeTitles == ["other tab"] && s1.tabCount == 2, "selected tab of the window is the active one")
    let closed = sFile([sCmd(16, le(2) + le(0) + le(0))])
    check(snap([f1, closed]).titles == ["second page"], "closed tab disappears")
    check(snap([f1, sFile([sCmd(17, le(10) + le(0) + le(0))])]).titles.isEmpty, "closed window removes its tabs")
    check(snap([f1, sFile([sCmd(5, le(1) + le(1))])]).titles == ["first page", "other tab"], "pruned from back falls back to the remaining entry")
    let uni = snap([sFile([sNav(tab: 5, index: 0, title: "Café – 日本語 ✓")])])
    check(uni.titles == ["café – 日本語 ✓"], "UTF-16 titles survive")
    check(!"\(s1)".contains("secret") && !"\(uni)".contains("never.example"), "URLs never reach the snapshot")
    check(snap([Data(f1.prefix(f1.count - 5))]).tabCount >= 1, "a truncated file is parsed as far as it goes")
    do { try SessionModel().feed(Data("garbage-data".utf8)); check(false, "garbage") } catch { check(error as? SNSSError == .notSNSS, "garbage is rejected") }
    do { try SessionModel().feed(sFile([], version: 2)); check(false, "encrypted") } catch { check(error as? SNSSError == .encrypted, "encrypted files are reported, not guessed") }
    check(snap([sFile([sCmd(6, [1, 2, 3])])]).tabCount == 0, "malformed navigation command is ignored")
    // tab and session files are merged
    let tabsFile = sFile([sNav(tab: 7, index: 0, title: "From the tabs file")]), sessFile = sFile([sCmd(0, le(3) + le(7)), sCmd(2, le(7) + le(0)), sCmd(8, le(3) + le(0))])
    let merged = snap([tabsFile, sessFile])
    check(merged.titles == ["from the tabs file"] && merged.activeTitles == merged.titles, "Tabs_ and Session_ files are merged")

    // evidence levels
    let weakA = SessionSnapshot(titles: ["x"], activeTitles: [], anyTitles: ["x", "back page"], tabCount: 1, entryCount: 1)
    let oldB = SessionSnapshot(titles: [], activeTitles: [], anyTitles: ["old only"], tabCount: 0, entryCount: 1)
    check(SessionMatch.detailed(windowTitle: "X", sessions: ["A": weakA], older: [:]).tier == 1, "tier 1: current title of an open tab")
    check(SessionMatch.detailed(windowTitle: "back page", sessions: ["A": weakA], older: [:]) == SessionMatch.Detailed(result: .profile("A"), tier: 2), "tier 2: any navigation title of an open tab")
    check(SessionMatch.detailed(windowTitle: "old only", sessions: ["A": weakA], older: ["B": oldB]) == SessionMatch.Detailed(result: .profile("B"), tier: 3), "tier 3: older session files, flagged weak")
    check(SessionMatch.detailed(windowTitle: "old only", sessions: ["A": weakA], older: ["B": oldB, "C": oldB]).result == .ambiguous(["B", "C"]), "weak matches in two profiles are ambiguous")
    check(SessionMatch.detailed(windowTitle: "x", sessions: ["A": weakA], older: ["B": SessionSnapshot(titles: [], activeTitles: [], anyTitles: ["x"], tabCount: 0, entryCount: 1)]).result == .profile("A"), "a strong match is never overridden by older files")
    // old sessions: closed tabs count, and files of different sessions must not be mixed (tab ids restart)
    let oldA = sFile([sNav(tab: 1, index: 0, title: "Old Orbit Page"), sCmd(16, le(1) + le(0) + le(0))])
    let oldModel = SessionModel(); try? oldModel.feed(oldA)
    check(oldModel.snapshot().anyTitles.isEmpty && oldModel.snapshot(includeClosed: true).anyTitles == ["old orbit page"], "closed tabs only count as weak evidence for old files")
    let sessX = sFile([sNav(tab: 1, index: 0, title: "Session X tab")]), sessY = sFile([sNav(tab: 1, index: 0, title: "Session Y tab")])
    let mixed = SessionModel(); try? mixed.feed(sessX); try? mixed.feed(sessY)
    check(mixed.snapshot().titles == ["session y tab"], "same tab id in two files collides, which is why old files are parsed one pair at a time")
    // elimination by loaded profiles
    let pool: [String: SessionSnapshot] = ["P1": SessionSnapshot(titles: ["sketch"], activeTitles: [], anyTitles: ["sketch"], tabCount: 1, entryCount: 1), "P2": SessionSnapshot(titles: ["sketch"], activeTitles: [], anyTitles: ["sketch"], tabCount: 1, entryCount: 1)]
    check(SessionMatch.match(windowTitle: "SKETCH", sessions: pool) == .ambiguous(["P1", "P2"]), "same title in two profiles is ambiguous")
    check(SessionMatch.match(windowTitle: "SKETCH", sessions: SessionMatch.restrict(pool, to: ["P2", "P9"])) == .profile("P2"), "a profile that is not loaded cannot own a window: elimination narrows to one")
    check(SessionMatch.restrict(pool, to: []).count == 2, "no loaded-profile information: no elimination")
    // persistent window -> profile cache
    var pc = ProfileCache()
    let k = ProfileCache.key(pid: 100, window: 7)
    check(pc.record(k, dir: "A", strength: .exact, source: "toolbar"), "record")
    check(!pc.record(k, dir: "B", strength: .session, source: "session"), "a weaker result never overwrites a stronger one")
    check(pc.entries[k]?.dir == "A", "stronger value kept")
    check(pc.record(k, dir: "C", strength: .exact, source: "title"), "a newer exact result replaces an exact one")
    var pc2 = ProfileCache(); _ = pc2.record("k", dir: "X", strength: .weak, source: "old")
    check(pc2.record("k", dir: "Y", strength: .session, source: "live") && pc2.entries["k"]?.dir == "Y", "a stronger result upgrades a weak one")
    check(!pc2.record("k", dir: "Z", strength: .session, source: "live2"), "equal non-exact evidence: first one stays")
    check(pc.prune(alive: ["200/1"]) && pc.entries.isEmpty, "entries of vanished windows are dropped")
    let enc = try! JSONEncoder().encode(ProfileCache(entries: ["1/2": CachedProfile(dir: "P", strength: .exact, source: "s")]))
    check(try! JSONDecoder().decode(ProfileCache.self, from: enc).entries["1/2"]?.dir == "P", "cache survives a round trip (relaunch)")
    check(ProfileCache.key(pid: 5, window: 9) == "5/9", "key is pid and window id, never the title")
    // candidate ranking
    let rk = CandidateRanking.rank(title: "SKETCH", pool: ["Personal", "Work"], resolved: [(title: "sketch", dir: "Work")])
    check(rk.candidates == ["Personal", "Work"] && rk.likelier == "Personal" && !rk.reason.isEmpty, "the profile that already has a window with this title is less likely")
    check(CandidateRanking.rank(title: "Orbit", pool: ["Personal", "Work"], resolved: []).likelier == nil, "no evidence: candidates only")
    check(CandidateRanking.rank(title: "x", pool: ["A"], resolved: []).likelier == nil, "a single candidate is not ranked")
    // snapshot freshness (the panel must not paint a stale, e.g. locked-screen, listing)
    var gate = SnapshotGate()
    let t0 = Date()
    check(!gate.usable(now: t0), "no snapshot yet")
    gate.took(at: t0)
    check(gate.usable(now: t0.addingTimeInterval(3)) && !gate.usable(now: t0.addingTimeInterval(6)), "a snapshot is usable for a few seconds only")
    gate.invalidate()
    check(!gate.usable(now: t0.addingTimeInterval(1)), "unlock, wake, Space change and activation invalidate it")
    gate.took(at: t0.addingTimeInterval(10))
    check(gate.usable(now: t0.addingTimeInterval(11)), "a new snapshot is usable again")
    check(RetryPolicy.nextDelay(unresolved: 0, locked: false, attempt: 0) == nil && RetryPolicy.nextDelay(unresolved: 2, locked: true, attempt: 0) == nil, "nothing to retry when everything is resolved or the screen is locked")
    check(RetryPolicy.nextDelay(unresolved: 2, locked: false, attempt: 0) == 30 && RetryPolicy.nextDelay(unresolved: 2, locked: false, attempt: 3) == 75 && RetryPolicy.nextDelay(unresolved: 2, locked: false, attempt: 19) == 180, "slow, growing delay")
    check(RetryPolicy.nextDelay(unresolved: 2, locked: false, attempt: 20) == nil, "the retries are bounded")
    // matching
    let a = SessionSnapshot(titles: ["inbox", "docs", "shared"], activeTitles: ["inbox"], tabCount: 3)
    let b = SessionSnapshot(titles: ["board", "shared"], activeTitles: ["shared"], tabCount: 2)
    let c = SessionSnapshot(titles: ["shared"], activeTitles: [], tabCount: 1)
    let all = ["Work": a, "Personal": b, "Other": c]
    check(SessionMatch.match(windowTitle: "  INBOX ", sessions: all) == .profile("Work"), "unique title match, case and spaces ignored")
    check(SessionMatch.match(windowTitle: "board", sessions: all) == .profile("Personal"), "match in another profile")
    check(SessionMatch.match(windowTitle: "shared", sessions: all) == .profile("Personal"), "several matches: the profile where it is the selected tab wins")
    check(SessionMatch.match(windowTitle: "docs", sessions: ["A": a, "B": SessionSnapshot(titles: ["docs"], activeTitles: [], tabCount: 1)]) == .ambiguous(["A", "B"]), "ambiguous matches list the candidates")
    if case .none(let why) = SessionMatch.match(windowTitle: "nothing here", sessions: all) { check(why.contains("not found"), "no match says why") } else { check(false, "no match") }
    if case .none(let why) = SessionMatch.match(windowTitle: "", sessions: all) { check(why.contains("Screen Recording"), "no title says why") } else { check(false, "empty title") }
    if case .none = SessionMatch.match(windowTitle: "New Tab", sessions: all) { check(true, "generic titles are not matched") } else { check(false, "generic") }
    if case .none(let why) = SessionMatch.match(windowTitle: "x", sessions: [:]) { check(why.contains("no session data"), "no sessions") } else { check(false, "no sessions") }
}

func historyLogicTests() {
    let epoch = Date(timeIntervalSince1970: 0)
    check(WebKitTime.micros(epoch) == 11_644_473_600 * 1_000_000, "unix epoch in Chrome time")
    check(WebKitTime.date(13_300_000_000_000_000).timeIntervalSince1970 == 13_300_000_000 - 11_644_473_600, "Chrome time to date")
    let d = Date(timeIntervalSince1970: 1_700_000_123.5)
    check(abs(WebKitTime.date(WebKitTime.micros(d)).timeIntervalSince(d)) < 0.001, "round trip")
    let now = Date(timeIntervalSince1970: 1_700_100_000)
    check(RelativeTime.ago(now.addingTimeInterval(-10), now: now) == "just now" && RelativeTime.ago(now.addingTimeInterval(-300), now: now) == "5 min ago" && RelativeTime.ago(now.addingTimeInterval(-3 * 3600), now: now) == "3 hours ago", "relative times")
    check(RelativeTime.ago(now.addingTimeInterval(-86400 * 1 - 10), now: now) == "yesterday" && RelativeTime.ago(now.addingTimeInterval(-86400 * 12), now: now) == "12 days ago", "relative days")
    check(RelativeTime.duration(40) == "40 s" && RelativeTime.duration(600) == "10 min" && RelativeTime.duration(7200) == "2.0 h", "durations")
    func row(_ t: String, _ u: String, _ p: String, c: Int? = nil, s: Double? = nil, at: Double = 0) -> LinkRow { LinkRow(title: t, url: u, profileDir: p, profileName: p.uppercased(), date: Date(timeIntervalSince1970: at), count: c, seconds: s) }
    let rows = [row("A", "https://a.example/1", "p1", c: 5, s: 10), row("A2", "https://a.example/2", "p1", c: 7, s: 900), row("B", "https://b.example/", "p1", c: 6, s: 5), row("A", "https://a.example/1", "p2", c: 2, s: 1)]
    check(HistoryLogic.mostVisited(rows, mode: .count, groupBySite: false).map(\.title) == ["A2", "B", "A", "A"], "ranked by visit count")
    check(HistoryLogic.mostVisited(rows, mode: .activity, groupBySite: false).first?.title == "A2" && HistoryLogic.mostVisited(rows, mode: .activity, groupBySite: false)[1].title == "A", "ranked by time spent")
    let sites = HistoryLogic.mostVisited(rows, mode: .count, groupBySite: true)
    check(sites.first?.host == "a.example" && sites.first?.count == 12 && sites.first?.profileDir == "p1" && sites.count == 3, "group by site adds counts per host and profile")
    check(HistoryLogic.mostVisited(rows, mode: .count, groupBySite: false, limit: 2).count == 2, "limit")
    check(HistoryLogic.filter(rows, query: "a.example /2", profile: nil).count == 1 && HistoryLogic.filter(rows, query: "", profile: "p2").count == 1 && HistoryLogic.filter(rows, query: "p2", profile: nil).count == 1, "filter by words, profile name and profile")
    check(HistoryLogic.mergeNewest([[row("n1", "u", "p1", at: 30), row("n2", "u", "p1", at: 10)], [row("m1", "u", "p2", at: 20)]], limit: 2).map(\.title) == ["n1", "m1"], "newest-first merge across profiles")
    var pager = HistoryLogic.Pager()
    check(pager.page == 1 && pager.before == nil, "first page is the newest")
    pager.older(lastShown: Date(timeIntervalSince1970: 500)); pager.older(lastShown: Date(timeIntervalSince1970: 400))
    check(pager.page == 3 && pager.before == WebKitTime.micros(Date(timeIntervalSince1970: 400)), "older pages push cursors")
    pager.newer(); check(pager.page == 2 && pager.before == WebKitTime.micros(Date(timeIntervalSince1970: 500)), "newer pops")
    pager.newer(); pager.newer(); check(pager.page == 1, "cannot go newer than the newest")
    pager.jump(to: Date(timeIntervalSince1970: 100)); check(pager.page == 1 && pager.before == WebKitTime.micros(Date(timeIntervalSince1970: 100)), "jump to a date restarts paging there")
    let cal = Calendar(identifier: .gregorian)
    check(HistoryRange.today.since(now: now, calendar: cal) != nil && HistoryRange.all.since(now: now) == nil && abs(HistoryRange.week.since(now: now)!.timeIntervalSince(now) + 7 * 86400) < 1, "ranges")
    check(HistoryLogic.jumpTargets(now: now, calendar: cal).first?.1 == nil && HistoryLogic.jumpTargets(now: now, calendar: cal).count == 6, "jump presets")
}

func chipGroupingTests() {
    func c(_ d: String, pinned: Bool = false, active: Bool) -> ChipModel { ChipModel(dir: d, name: d, colorARGB: 0, initial: "X", pinned: pinned, active: active) }
    let incoming = [c("pinnedOff", pinned: true, active: false), c("a1", active: true), c("b1", active: false), c("pinnedOn", pinned: true, active: true), c("a2", active: true)]
    let s = ChipGrouping.split(incoming)
    check(s.active.map(\.dir) == ["a1", "pinnedOn", "a2"] && s.inactive.map(\.dir) == ["pinnedOff", "b1"], "split keeps the incoming order inside each group (pinned inactive stay first in Not active)")
    check(ChipGrouping.ordered(incoming).map(\.dir) == ["a1", "pinnedOn", "a2", "pinnedOff", "b1"], "active first, then not active: this order is numbered for Cmd-1..9")
    check(ChipGrouping.ordered([]).isEmpty && ChipGrouping.split([c("x", active: false)]).active.isEmpty, "empty and all-inactive")
}

func le64(_ v: Int64) -> [UInt8] { let u = UInt64(bitPattern: v); return (0..<8).map { UInt8((u >> UInt64(8 * $0)) & 0xFF) } }

func historyDBTests() {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cs-histtest-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("History")
    var db: OpaquePointer?
    sqlite3_open(file.path, &db)
    func exec(_ s: String) { sqlite3_exec(db, s, nil, nil, nil) }
    exec("CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, typed_count INTEGER, last_visit_time INTEGER, hidden INTEGER DEFAULT 0)")
    exec("CREATE TABLE visits (id INTEGER PRIMARY KEY, url INTEGER, visit_time INTEGER, from_visit INTEGER, transition INTEGER, visit_duration INTEGER)")
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    func t(_ daysAgo: Double) -> Int64 { WebKitTime.micros(now.addingTimeInterval(-daysAgo * 86400)) }
    exec("INSERT INTO urls VALUES (1, 'https://a.example/', 'Site A', 50, 3, \(t(0.1)), 0), (2, 'https://b.example/', 'Site B', 9, 0, \(t(2)), 0), (3, 'https://ads.example/', 'Ad', 5, 0, \(t(0.2)), 0), (4, 'https://hidden.example/', 'Hidden', 7, 0, \(t(1)), 1)")
    // a: 2 visits today (10 s and 30 s), 3 visits 20 days ago; b: 4 visits 2 days ago with long durations; ads: subframe (transition 3); hidden url
    exec("INSERT INTO visits (url, visit_time, transition, visit_duration) VALUES (1, \(t(0.1)), 0, 10000000), (1, \(t(0.3)), 0, 30000000), (1, \(t(20)), 0, 1000000), (1, \(t(20.1)), 0, 1000000), (1, \(t(20.2)), 0, 1000000), (2, \(t(2)), 0, 600000000), (2, \(t(2.1)), 0, 600000000), (2, \(t(2.2)), 0, 600000000), (2, \(t(2.3)), 0, 600000000), (3, \(t(0.2)), 3, 0), (4, \(t(1)), 0, 0)")
    sqlite3_close(db)
    let before = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]) as? Date
    let recent = HistoryDB.withCopy(of: file) { HistoryDB.recent($0, before: nil, limit: 100) } ?? []
    check(recent.count == 9 && recent.first?.url == "https://a.example/" && !recent.contains { $0.url.contains("ads") || $0.url.contains("hidden") }, "recent: newest first, subframes and hidden urls excluded (\(recent.count) rows)")
    check(recent.map(\.time) == recent.map(\.time).sorted(by: >), "recent is ordered newest first")
    let page2 = HistoryDB.withCopy(of: file) { HistoryDB.recent($0, before: recent[2].time, limit: 3) } ?? []
    check(page2.count == 3 && page2.first?.time == recent[3].time, "keyset pagination: strictly older than the cursor")
    check((HistoryDB.withCopy(of: file) { HistoryDB.recent($0, before: nil, limit: 2) } ?? []).count == 2, "limit")
    let week = HistoryDB.withCopy(of: file) { HistoryDB.visited($0, since: WebKitTime.micros(now.addingTimeInterval(-7 * 86400)), byDuration: false, limit: 10) } ?? []
    check(week.map(\.url) == ["https://b.example/", "https://a.example/"] && week.map(\.count) == [4, 2], "most visited in 7 days: counts from the visits table")
    let allTime = HistoryDB.withCopy(of: file) { HistoryDB.visited($0, since: nil, byDuration: false, limit: 10) } ?? []
    check(allTime.first?.url == "https://a.example/" && allTime.first?.count == 50 && allTime.first?.typed == 3 && !allTime.contains { $0.url.contains("hidden") }, "all time uses Chrome's stored counters (typed count too), hidden excluded")
    let activity = HistoryDB.withCopy(of: file) { HistoryDB.visited($0, since: WebKitTime.micros(now.addingTimeInterval(-30 * 86400)), byDuration: true, limit: 10) } ?? []
    check(activity.first?.url == "https://b.example/" && abs((activity.first?.seconds ?? 0) - 2400) < 0.01, "by time spent: 4 x 600 s")
    check(HistoryDB.withCopy(of: dir.appendingPathComponent("missing")) { HistoryDB.recent($0, before: nil, limit: 1) } == nil, "missing database is nil, not a crash")
    let after = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]) as? Date
    check(before == after, "the original History file is never modified")
    let leftovers = ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix("cs-hist-") }
    check(leftovers.isEmpty, "temporary copies are deleted")

    // closed tabs from session data (URLs kept only for this view)
    let ct = Int64(13_350_000_000_000_000)
    let sess = sFile([sCmd(0, le(10) + le(1)), sNav(tab: 1, index: 0, title: "Closed one", url: "https://closed.example/a"), sCmd(7, le(1) + le(0)), sCmd(16, le(1) + le(0) + le64(ct)),
                      sCmd(0, le(10) + le(2)), sNav(tab: 2, index: 0, title: "Still open", url: "https://open.example/"), sCmd(7, le(2) + le(0)),
                      sCmd(0, le(11) + le(3)), sNav(tab: 3, index: 0, title: "In closed window", url: "https://w.example/"), sCmd(7, le(3) + le(0)), sCmd(17, le(11) + le(0) + le64(ct + 5_000_000))])
    let m = SessionModel(); m.keepURLs = true; try? m.feed(sess)
    let closed = m.closedTabs()
    check(closed.map(\.title) == ["In closed window", "Closed one"] && closed[0].windowClosed && !closed[1].windowClosed, "closed tabs and tabs of closed windows, newest first")
    check(closed[1].url == "https://closed.example/a" && closed[1].closedAt == WebKitTime.date(ct), "URL and close time kept for Recently closed")
    let plain = SessionModel(); try? plain.feed(sess)
    check(plain.closedTabs().isEmpty, "without keepURLs nothing with a URL is ever produced")
}

titleTests(); historyDBTests(); chipGroupingTests(); historyLogicTests(); profileMatcherTests(); sessionTests(); processIdentityTests(); mergeTests(); metadataTests(); fitTests(); tabLayoutTests(); onboardingTests(); tabTests(); confirmTests(); undoTests(); processTests(); groupingTests(); layoutTests(); storeTests(); groupingExtraTests()
print(failures == 0 ? "all tests passed" : "\(failures) test(s) failed")
exit(failures == 0 ? 0 : 1)
