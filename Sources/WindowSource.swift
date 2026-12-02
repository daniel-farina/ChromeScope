import AppKit
import ApplicationServices

@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ out: UnsafeMutablePointer<CGWindowID>) -> AXError

@_silgen_name("_AXUIElementCreateWithRemoteToken")
func _AXUIElementCreateWithRemoteToken(_ data: CFData) -> Unmanaged<AXUIElement>?

struct Snapshot {
    var windows: [WindowItem] = []
    var profiles: [String: [ProfileInfo]] = [:]
    var screenRecording = false
    var accessibility = false
    var chromeRunning = false
    var titlesAvailable = true
    var axWindows: [UInt32: AXUIElement] = [:]     // AX elements of Chrome windows by CG window id
    var screenLocked = false                       // the console is locked: Accessibility and capture return nothing
}

/// Reads Chrome's per-profile session files (titles only, see SessionTitles.swift) from a temporary copy that is
/// deleted right away. Results are cached by file signature, so unchanged files are not read again.
final class SessionReader {
    struct Result { var live: [String: SessionSnapshot]; var older: [String: SessionSnapshot]; var files: [String: [String]]; var openFiles: Int; var loaded: Set<String> }
    private var cache: [String: (signature: String, snap: SessionSnapshot)] = [:]
    private var last: Result?
    private var lastRead = Date.distantPast

    private func files(in dir: URL, prefix: String) -> [(URL, Date, Int)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) }.compactMap { n in
            let u = dir.appendingPathComponent(n)
            guard let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]), let d = v.contentModificationDate else { return nil }
            return (u, d, v.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
    }

    /// Session files Chrome itself has open right now, per profile directory (process metadata from lsof, read-only).
    static func openSessionFiles(pid: pid_t) -> [String: Set<String>] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        p.arguments = ["-nP", "-p", "\(pid)", "-F", "n"]
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var out: [String: Set<String>] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.hasPrefix("n") && line.contains("/Sessions/") {
            let comps = line.dropFirst().split(separator: "/").map(String.init)
            guard let i = comps.lastIndex(of: "Sessions"), i >= 1, i + 1 < comps.count else { continue }
            out[comps[i - 1], default: []].insert(comps[i + 1])
        }
        return out
    }

    /// Recently closed tabs per profile from the live session files (URLs kept for this view only).
    func closedTabs(profiles: [ProfileInfo], def: BrowserDef) -> [LinkRow] {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(def.supportDir)")
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: def.bundleID).first(where: { $0.activationPolicy == .regular })?.processIdentifier
        let open = pid.map { Self.openSessionFiles(pid: $0) } ?? [:]
        var out: [LinkRow] = []
        for p in profiles {
            let sessions = base.appendingPathComponent(p.dir).appendingPathComponent("Sessions")
            let all = files(in: sessions, prefix: "Session_") + files(in: sessions, prefix: "Tabs_")
            var chosen = all.filter { open[p.dir]?.contains($0.0.lastPathComponent) == true }
            if chosen.isEmpty { chosen = [files(in: sessions, prefix: "Session_").first, files(in: sessions, prefix: "Tabs_").first].compactMap { $0 } }
            guard !chosen.isEmpty else { continue }
            let model = SessionModel(); model.keepURLs = true
            for f in chosen {
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cs-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: tmp) }
                guard (try? FileManager.default.copyItem(at: f.0, to: tmp)) != nil, let data = try? Data(contentsOf: tmp), data.count < 40_000_000 else { continue }
                try? model.feed(data)
            }
            out += model.closedTabs().map { LinkRow(title: $0.title, url: $0.url, profileDir: p.dir, profileName: p.name, date: $0.closedAt, count: nil) }
        }
        return out.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    private func parse(_ urls: [URL], includeClosed: Bool = false) -> SessionSnapshot {
        let model = SessionModel()
        for u in urls {
            // read-only: copy first (Chrome keeps these files open), parse in memory, delete the copy
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cs-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard (try? FileManager.default.copyItem(at: u, to: tmp)) != nil, let data = try? Data(contentsOf: tmp), data.count < 40_000_000 else { continue }
            try? model.feed(data)
        }
        return model.snapshot(includeClosed: includeClosed)
    }

    /// Live snapshots (files Chrome has open, else the newest Session_/Tabs_) and older ones (the previous files of the
    /// same profile). At most every 15 seconds; call from a background queue.
    func read(profiles: [ProfileInfo], def: BrowserDef, force: Bool = false) -> Result {
        if !force, Date().timeIntervalSince(lastRead) < 15, let l = last { return l }
        lastRead = Date()
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(def.supportDir)")
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: def.bundleID).first?.processIdentifier
        let open = pid.map { Self.openSessionFiles(pid: $0) } ?? [:]
        var live: [String: SessionSnapshot] = [:], older: [String: SessionSnapshot] = [:], used: [String: [String]] = [:]
        for p in profiles {
            let dir = base.appendingPathComponent(p.dir)
            let sessions = dir.appendingPathComponent("Sessions")
            var all = files(in: sessions, prefix: "Session_") + files(in: sessions, prefix: "Tabs_")
            if all.isEmpty { all = ["Current Session", "Current Tabs"].compactMap { n in files(in: dir, prefix: n).first } }
            guard !all.isEmpty else { continue }
            var chosen = all.filter { open[p.dir]?.contains($0.0.lastPathComponent) == true }
            if chosen.isEmpty { chosen = [files(in: sessions, prefix: "Session_").first, files(in: sessions, prefix: "Tabs_").first].compactMap { $0 } }
            if chosen.isEmpty { chosen = all }
            let sig = chosen.map { "\($0.0.lastPathComponent)/\($0.1.timeIntervalSince1970)/\($0.2)" }.joined(separator: "|")
            used[p.dir] = chosen.map { $0.0.lastPathComponent }
            if let c = cache[p.dir], c.signature == sig { live[p.dir] = c.snap } else {
                let s = parse(chosen.map { $0.0 }); cache[p.dir] = (sig, s); live[p.dir] = s
            }
            // Older sessions: each Session_/Tabs_ pair (same timestamp) is its own world (tab ids restart), so parse the
            // pairs separately and merge only the titles. Closed tabs count: they are weak evidence.
            let rest = all.filter { f in !chosen.contains { $0.0 == f.0 } }
            var byStamp: [String: [URL]] = [:]
            for f in rest { byStamp[String(f.0.lastPathComponent.drop { $0 != "_" }), default: []].append(f.0) }
            let stamps = byStamp.keys.sorted(by: >).prefix(6)
            let oldSig = "old|" + stamps.joined(separator: ",") + "|" + sig
            if let c = cache["old|" + p.dir], c.signature == oldSig { older[p.dir] = c.snap } else if !stamps.isEmpty {
                var merged = SessionSnapshot()
                for st in stamps { let sn = parse(byStamp[st]!, includeClosed: true); merged.anyTitles.formUnion(sn.anyTitles); merged.entryCount += sn.entryCount }
                cache["old|" + p.dir] = (oldSig, merged); older[p.dir] = merged
            }
        }
        let r = Result(live: live, older: older, files: used, openFiles: open.values.reduce(0) { $0 + $1.count }, loaded: Set(open.keys))
        last = r
        return r
    }
}

/// Lists Chrome windows. Only titles, geometry and window ids are read; no page content.
final class WindowSource {
    static let shared = WindowSource()
    private let snapshotLock = NSLock()
    private lazy var cacheURL = Paths.support.appendingPathComponent("window-profiles.json")
    private lazy var windowProfiles: ProfileCache = (try? Data(contentsOf: cacheURL)).flatMap { try? JSONDecoder().decode(ProfileCache.self, from: $0) } ?? ProfileCache()
    private var profileCache: [String: (Date, [ProfileInfo])] = [:]

    private struct Owner { var def: BrowserDef; var kind: WindowKind; var name: String; var bundleID: String }

    private func owners() -> [Int32: Owner] {
        var out: [Int32: Owner] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated && app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier else { continue }
            if let d = BrowserDef.all.first(where: { $0.bundleID == id }) {
                out[app.processIdentifier] = Owner(def: d, kind: .browser, name: d.name, bundleID: id)
            } else if let d = BrowserDef.all.first(where: { id.hasPrefix($0.appBundlePrefix) }) {
                let n = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? ""
                out[app.processIdentifier] = Owner(def: d, kind: .app, name: n.isEmpty ? "Chrome app" : n, bundleID: id)
            }
        }
        return out
    }

    func profiles(for def: BrowserDef) -> [ProfileInfo] {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(def.supportDir)/Local State")
        let mtime = (try? base.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        if let c = profileCache[def.bundleID], c.0 == mtime { return c.1 }
        let list = (try? Data(contentsOf: base)).map { ProfileMetadata.parse(localState: $0) } ?? []
        profileCache[def.bundleID] = (mtime, list)
        return list
    }

    private struct AXInfo { var title: String; var minimized: Bool; var standard: Bool; var element: AXUIElement? = nil }

    private func info(_ w: AXUIElement) -> (UInt32, AXInfo)? {
        var id: CGWindowID = 0
        guard _AXUIElementGetWindow(w, &id) == .success, id != 0 else { return nil }
        func str(_ a: String) -> String? { var r: CFTypeRef?; return AXUIElementCopyAttributeValue(w, a as CFString, &r) == .success ? r as? String : nil }
        var m: CFTypeRef?
        let min = AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &m) == .success && (m as? Bool) == true
        return (id, AXInfo(title: str(kAXTitleAttribute) ?? "", minimized: min, standard: str(kAXSubroleAttribute) == (kAXStandardWindowSubrole as String), element: w))
    }

    private func axWindows(pid: pid_t) -> [UInt32: AXInfo] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success,
              let wins = ref as? [AXUIElement] else { return [:] }
        var out: [UInt32: AXInfo] = [:]
        for w in wins { if let (id, i) = info(w) { out[id] = i } }
        return out
    }

    /// Windows on other Spaces are not returned by kAXWindows. Their elements can still be reached by probing
    /// element ids through a remote token (the technique AltTab uses). Found ids are remembered per window.
    private var remoteIDs: [UInt32: UInt64] = [:]
    private var remoteMiss: [UInt32: Date] = [:]
    private let sessionReader = SessionReader()
    private var sessionMatches: [String: SessionMatch.Detailed] = [:]
    private var lastLoaded: Set<String> = []
    var loadedProfiles: Set<String> { lastLoaded }
    private var lastLoadedAt = Date.distantPast     // window id + title -> result
    private var toolbarProfile: [UInt32: String] = [:]     // window id -> profile dir found from the avatar button
    private func remoteWindows(pid: pid_t, missing: Set<UInt32>, budget: TimeInterval = 0.3) -> [UInt32: AXInfo] {
        var found: [UInt32: AXInfo] = [:]
        func element(_ eid: UInt64) -> AXUIElement? {
            var d = Data()
            withUnsafeBytes(of: Int32(pid)) { d.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(0)) { d.append(contentsOf: $0) }
            withUnsafeBytes(of: Int32(0x636f_636f)) { d.append(contentsOf: $0) }
            withUnsafeBytes(of: eid) { d.append(contentsOf: $0) }
            return _AXUIElementCreateWithRemoteToken(d as CFData)?.takeRetainedValue()
        }
        for (wid, eid) in remoteIDs where missing.contains(wid) {
            if let el = element(eid), let (id, i) = info(el), id == wid { found[wid] = i }
        }
        let deadline = Date().addingTimeInterval(budget)
        var eid: UInt64 = 0
        while found.count < missing.count, eid < 12000, Date() < deadline {
            defer { eid += 1 }
            guard let el = element(eid) else { continue }
            var role: CFTypeRef?
            AXUIElementSetMessagingTimeout(el, 0.05)
            guard AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role) == .success, (role as? String) == (kAXWindowRole as String),
                  let (id, i) = info(el), missing.contains(id), found[id] == nil else { continue }
            found[id] = i; remoteIDs[id] = eid
        }
        for id in missing where found[id] == nil { remoteMiss[id] = Date() }
        return found
    }

    /// AX window elements of one app by CG window id (kAXWindows plus remembered remote-token elements).
    func axElements(pid: pid_t) -> [UInt32: AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        var ref: CFTypeRef?
        var out: [UInt32: AXUIElement] = [:]
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success, let wins = ref as? [AXUIElement] {
            for w in wins { var id: CGWindowID = 0; if _AXUIElementGetWindow(w, &id) == .success, id != 0 { out[id] = w } }
        }
        return out
    }

    func snapshot(probeOtherSpaces: Bool = true) -> Snapshot {
        snapshotLock.lock(); defer { snapshotLock.unlock() }
        var snap = Snapshot()
        snap.screenRecording = Permissions.screenRecording
        snap.screenLocked = Self.consoleLocked()
        snap.accessibility = Permissions.accessibility
        let own = owners()
        snap.profiles[BrowserDef.all[0].bundleID] = profiles(for: BrowserDef.all[0])    // chips work even when Chrome is closed
        snap.chromeRunning = !own.isEmpty
        guard !own.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return snap }
        snap.titlesAvailable = snap.screenRecording || snap.accessibility

        var ax: [Int32: [UInt32: AXInfo]] = [:]
        if snap.accessibility {
            for pid in own.keys { ax[pid] = axWindows(pid: pid) }
            // CG windows that look like real windows but are not in the AX list: other Spaces
            for (pid, o) in own where o.kind == .browser {
                var missing = Set<UInt32>()
                for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
                    guard let id = w[kCGWindowNumber as String] as? UInt32, ax[pid]?[id] == nil,
                          probeOtherSpaces, remoteMiss[id].map({ Date().timeIntervalSince($0) > 120 }) ?? true,
                          let b = w[kCGWindowBounds as String] as? [String: Any],
                          ((b["Width"] as? Double) ?? 0) >= 300, ((b["Height"] as? Double) ?? 0) >= 200,
                          !(((w[kCGWindowName as String] as? String) ?? "").isEmpty && snap.screenRecording) else { continue }
                    missing.insert(id)
                }
                if !missing.isEmpty { for (id, i) in remoteWindows(pid: pid, missing: missing) { ax[pid, default: [:]][id] = i } }
            }
        }
        for o in own.values where o.kind == .browser { snap.profiles[o.def.bundleID] = profiles(for: o.def) }

        var z = 0
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32, let o = own[pid],
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? UInt32,
                  let b = w[kCGWindowBounds as String] as? [String: Any] else { continue }
            let frame = CGRect(x: (b["X"] as? Double) ?? 0, y: (b["Y"] as? Double) ?? 0,
                               width: (b["Width"] as? Double) ?? 0, height: (b["Height"] as? Double) ?? 0)
            let onScreen = (w[kCGWindowIsOnscreen as String] as? Bool) ?? false
            let info = ax[pid]?[id]
            // The AX title carries the profile suffix; the CG title does not.
            var title = info?.title ?? ""
            if title.isEmpty, snap.screenRecording { title = (w[kCGWindowName as String] as? String) ?? "" }
            if title.isEmpty, o.kind == .app, info != nil || (onScreen && frame.width >= 300 && frame.height >= 200) {
                title = o.name       // a Chrome app window with no title still shows under the app's name
            }
            if title.isEmpty {
                // Without a title macOS gives no way to tell real windows from helper surfaces, except by size.
                if snap.titlesAvailable || !onScreen || frame.width < 400 || frame.height < 250 { continue }
                title = "Window"
            }
            if frame.width < 120 || frame.height < 80 { continue }
            if let info, !info.standard && o.kind == .browser && !info.title.isEmpty && frame.width < 300 { continue }  // popups

            let profs = snap.profiles[o.def.bundleID] ?? []
            var item = WindowItem(id: id, pid: pid, browserID: o.def.bundleID, kind: o.kind, appName: o.name, rawTitle: title,
                                  pageTitle: title, profileDir: nil, profileLabel: nil,
                                  minimized: info?.minimized ?? false, onScreen: onScreen, zIndex: z, tabCount: nil, frame: frame,
                                  ownerBundleID: o.bundleID)
            if o.kind == .browser {
                let p = TitleParser.parse(title, profiles: profs, browserNames: o.def.titleNames)
                item.pageTitle = p.page
                item.profileLabel = p.label
                item.profileDir = TitleParser.resolve(p, profiles: profs)
                if item.profileDir == nil && item.profileLabel == nil {
                    // The title carries the profile only while several profiles have windows open. The avatar button
                    // in the toolbar always names it, so ask the toolbar.
                    if let cached = toolbarProfile[id] { item.profileDir = cached }
                    else if profs.count > 1, let el = info?.element {
                        let r = TabSource.profileFromToolbarDetailed(window: el, profiles: profs)
                        if let d = r.dir { toolbarProfile[id] = d; item.profileDir = d }
                        else if let sp = r.special { item.profileLabel = sp }          // Incognito or Guest window
                        else { item.profileNote = r.why }
                    } else if profs.count > 1 {
                        item.profileNote = !snap.accessibility ? "needs Accessibility" : (snap.screenLocked ? "screen is locked: Accessibility cannot read windows" : "other Space: not visible to Accessibility")
                    }
                }
            }
            if let el = info?.element { snap.axWindows[id] = el }
            snap.windows.append(item)
            z += 1
        }
        updateProfileCache(&snap, probe: probeOtherSpaces)
        return snap
    }

    /// Resolution order: title suffix / toolbar (exact), then what was remembered for this very window, then session
    /// data, then a ranked candidate list. Every result is remembered; a weaker result never replaces a stronger one.
    private func updateProfileCache(_ snap: inout Snapshot, probe: Bool) {
        let browsers = snap.windows.indices.filter { snap.windows[$0].kind == .browser }
        var changed = false
        let alive = Set(browsers.map { ProfileCache.key(pid: snap.windows[$0].pid, window: snap.windows[$0].id) })
        // 1. exact results are remembered
        for i in browsers where snap.windows[i].profileDir != nil {
            let w = snap.windows[i]
            if windowProfiles.record(ProfileCache.key(pid: w.pid, window: w.id), dir: w.profileDir!, strength: .exact, source: "title or toolbar") { changed = true }
        }
        // 2. windows still unresolved: use the cache
        for i in browsers where snap.windows[i].profileDir == nil && snap.windows[i].profileLabel == nil {
            let w = snap.windows[i]
            if let e = windowProfiles.entries[ProfileCache.key(pid: w.pid, window: w.id)] {
                snap.windows[i].profileDir = e.dir; snap.windows[i].profileRemembered = true; snap.windows[i].profileMatchWeak = e.strength == .weak; snap.windows[i].profileNote = nil
            }
        }
        // 3. session data for what is left
        applySessionMatches(&snap, probe: probe)
        for i in browsers where snap.windows[i].profileFromSession && !snap.windows[i].profileRemembered {
            let w = snap.windows[i]
            if windowProfiles.record(ProfileCache.key(pid: w.pid, window: w.id), dir: w.profileDir!, strength: w.profileMatchWeak ? .weak : .session, source: "session data") { changed = true }
        }
        // 4. still nothing: candidates from the profiles loaded in this Chrome, ranked
        if lastLoaded.isEmpty || Date().timeIntervalSince(lastLoadedAt) > 15,
           browsers.contains(where: { snap.windows[$0].profileDir == nil && snap.windows[$0].profileLabel == nil }),
           let pid = NSRunningApplication.runningApplications(withBundleIdentifier: BrowserDef.all[0].bundleID).first(where: { $0.activationPolicy == .regular })?.processIdentifier {
            lastLoaded = Set(SessionReader.openSessionFiles(pid: pid).keys)       // lsof only: which profiles have files open
            lastLoadedAt = Date()
        }
        let loaded = lastLoaded
        if loaded.count > 1 {
            let profs = snap.profiles[BrowserDef.all[0].bundleID] ?? []
            let resolved = snap.windows.filter { $0.kind == .browser && $0.profileDir != nil }.map { (title: $0.pageTitle, dir: $0.profileDir!) }
            for i in browsers where snap.windows[i].profileDir == nil && snap.windows[i].profileLabel == nil {
                let r = CandidateRanking.rank(title: snap.windows[i].pageTitle, pool: loaded.sorted(), resolved: resolved)
                func nm(_ d: String) -> String { profs.first { $0.dir == d }?.name ?? d }
                var note = r.candidates.map(nm).joined(separator: " or ") + " (loaded in Chrome)"
                if let l = r.likelier { note += "; likelier \(nm(l)) (weak): \(r.reason)" }
                if let old = snap.windows[i].profileNote, !old.isEmpty, old.hasPrefix("ambiguous") { continue }
                snap.windows[i].profileNote = note
            }
        }
        if windowProfiles.prune(alive: alive) { changed = true }
        if changed, let d = try? JSONEncoder().encode(windowProfiles) { try? d.write(to: cacheURL, options: .atomic) }
    }

    /// True while the login window / screen lock is up. Accessibility then reports no usable windows at all, so nothing
    /// read in that state may replace what was learned before.
    static func consoleLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    /// Called when the Space or the active app changes: a cheap pass that lets windows that just became readable
    /// fill the cache (never reads session files).
    @discardableResult
    func fillCache() -> (unresolved: Int, locked: Bool) {
        let s = snapshot(probeOtherSpaces: false)
        return (s.windows.filter { $0.kind == .browser && $0.profileDir == nil && $0.profileLabel == nil }.count, s.screenLocked)
    }

    /// For the state dump: does Accessibility work inside THIS process? (counts only)
    func axSelfCheck() -> String {
        var v: CFTypeRef?
        let r = AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &v)
        var perPid: [String] = []
        for (pid, o) in owners() where o.kind == .browser { perPid.append("pid \(pid): \(axWindows(pid: pid).count) AX windows") }
        return "AXIsProcessTrusted=\(AXIsProcessTrusted()) systemWide.focusedApplication error=\(r.rawValue) " + perPid.joined(separator: "; ")
    }

    /// Windows whose profile is still unknown (typically on another Space): match the title against the open tabs of
    /// each profile's session data. Reads files only on the background pass, and only when something is unresolved.
    private func applySessionMatches(_ snap: inout Snapshot, probe: Bool) {
        guard UserDefaults.standard.bool(Config.sessionMatchKey, default: true), ProcessInfo.processInfo.environment["CHROMESCOPE_NO_SESSION"] == nil else { return }
        let def = BrowserDef.all[0]
        let profs = snap.profiles[def.bundleID] ?? []
        guard profs.count > 1 else { return }
        let unresolved = snap.windows.indices.filter { snap.windows[$0].kind == .browser && snap.windows[$0].browserID == def.bundleID && snap.windows[$0].profileDir == nil && snap.windows[$0].profileLabel == nil }
        guard !unresolved.isEmpty else { return }
        var sessions: SessionReader.Result? = nil
        for i in unresolved {
            let w = snap.windows[i]
            let key = "\(w.id)|\(w.pageTitle)"
            var m = sessionMatches[key]
            if m == nil, probe {
                if sessions == nil { sessions = sessionReader.read(profiles: profs, def: def); lastLoaded = sessions!.loaded; lastLoadedAt = Date() }
                m = SessionMatch.detailed(windowTitle: w.pageTitle, sessions: SessionMatch.restrict(sessions!.live, to: sessions!.loaded), older: SessionMatch.restrict(sessions!.older, to: sessions!.loaded))
                sessionMatches[key] = m
            }
            guard let m else { continue }
            switch m.result {
            case .profile(let d): snap.windows[i].profileDir = d; snap.windows[i].profileFromSession = true; snap.windows[i].profileMatchWeak = m.tier == 3; snap.windows[i].profileNote = nil
            case .ambiguous(let dirs):
                let names = dirs.map { d in profs.first { $0.dir == d }?.name ?? d }
                snap.windows[i].profileNote = "ambiguous: " + names.joined(separator: ", ")
            case .none(let why): snap.windows[i].profileNote = why
            }
        }
        if sessionMatches.count > 400 { sessionMatches = [:] }
    }
}

/// Tab counts through Chrome's scripting dictionary. Titles and counts only; needs the Automation permission
/// and is never asked for implicitly.
enum TabCounts {
    private static var warmed = false
    static func status(bundleID: String) -> OSStatus {
        var target = AEDesc()
        let bytes = Array(bundleID.utf8)
        guard bytes.withUnsafeBufferPointer({ AECreateDesc(DescType(typeApplicationBundleID), $0.baseAddress, $0.count, &target) }) == noErr else { return -1 }
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
    }
    static func allowed(bundleID: String, ask: Bool) -> Bool {
        var target = AEDesc()
        let bytes = Array(bundleID.utf8)
        let ok = bytes.withUnsafeBufferPointer { AECreateDesc(DescType(typeApplicationBundleID), $0.baseAddress, $0.count, &target) } == noErr
        guard ok else { return false }
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask) == noErr
    }

    /// Returns [active tab title: [tab counts]] for one browser. Call off the main thread after `warmUp()`.
    static func fetch(bundleID: String) -> [(title: String, count: Int)] {
        let src = """
        with timeout of 3 seconds
        tell application id "\(bundleID)"
            set out to ""
            repeat with w in windows
                try
                    set out to out & (title of active tab of w) & (ASCII character 31) & (count of tabs of w) & linefeed
                end try
            end repeat
            return out
        end tell
        end timeout
        """
        var err: NSDictionary?
        guard let s = NSAppleScript(source: src), let r = Optional(s.executeAndReturnError(&err)), err == nil, let text = r.stringValue else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\u{1F}", omittingEmptySubsequences: false)
            guard f.count == 2, let n = Int(f[1]) else { return nil }
            return (String(f[0]), n)
        }
    }

    /// NSAppleScript hangs if its first use happens off the main thread.
    static func warmUp() {
        func go() { guard !warmed else { return }; warmed = true; var e: NSDictionary?; _ = NSAppleScript(source: "return 1")?.executeAndReturnError(&e) }
        if Thread.isMainThread { go() } else { DispatchQueue.main.sync(execute: go) }
    }

    /// Matches fetched (title, count) pairs to windows by page title; duplicates are matched in order.
    static func apply(_ counts: [(title: String, count: Int)], to items: inout [WindowItem], browserID: String) {
        var pool = counts
        for i in items.indices where items[i].browserID == browserID && items[i].kind == .browser {
            if let k = pool.firstIndex(where: { $0.title == items[i].pageTitle }) {
                items[i].tabCount = pool[k].count
                pool.remove(at: k)
            }
        }
    }
}
