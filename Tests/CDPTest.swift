import Foundation

// Integration test of the CDP client against a THROWAWAY Chrome (temporary user-data-dir, headless, started and killed
// by scripts/cdp-test.sh). Usage: CDPTest <DevToolsActivePort file>. Never run against the user's real browser.

var failures = 0
func check(_ ok: Bool, _ name: String) { if !ok { failures += 1 }; print((ok ? "PASS " : "FAIL ") + name) }

guard CommandLine.arguments.count > 1, let url = CDPClient.endpoint(fromActivePortFile: URL(fileURLWithPath: CommandLine.arguments[1])) else {
    print("FAIL no usable DevToolsActivePort file"); exit(1)
}

let sem = DispatchSemaphore(value: 0)
Task {
    let client = CDPClient()
    do { try await client.connect(to: url, timeout: 20) } catch { print("FAIL connect: \(error)"); exit(1) }
    check(client.isOpen, "connected to the browser websocket")
    let b = CDPBrowser(client: client)

    // a second browser context stands in for a second profile; each gets its own window with two tabs
    let ctx = (try? await client.call("Target.createBrowserContext"))?["browserContextId"] as? String
    check(ctx != nil, "second browser context created")
    func open(_ title: String, _ context: String?, newWindow: Bool) async -> String? {
        var p: [String: Any] = ["url": "data:text/html,<title>\(title)</title>hello", "newWindow": newWindow]
        if let context { p["browserContextId"] = context }
        return (try? await client.call("Target.createTarget", p))?["targetId"] as? String
    }
    let a1 = await open("A1", nil, newWindow: true); let a2 = await open("A2", nil, newWindow: false)
    let b1 = await open("B1", ctx, newWindow: true); let b2 = await open("B2", ctx, newWindow: false)
    check([a1, a2, b1, b2].allSatisfy { $0 != nil }, "four pages created")
    try? await Task.sleep(nanoseconds: 800_000_000)

    var ts = (try? await b.targets()) ?? []
    let mine = ts.filter { ["A1", "A2", "B1", "B2"].contains($0.title) }
    check(mine.count == 4, "targets() lists all four pages (found \(mine.count) of \(ts.count) pages)")
    check(Set(mine.map(\.contextID)).count == 2, "pages carry their browser context (\(Set(mine.map(\.contextID)).count) contexts)")
    check(mine.allSatisfy { $0.windowID != nil && $0.frame.width > 0 }, "every page has a window id and bounds")
    let wins = CDPBrowser.windows(from: ts)
    let aw = wins.first { $0.tabs.contains { $0.title == "A1" } }, bw = wins.first { $0.tabs.contains { $0.title == "B1" } }
    check(aw?.tabs.map(\.title).filter { $0.hasPrefix("A") } == ["A1", "A2"] && aw?.id == mine.first { $0.title == "A2" }?.windowID, "tabs of one window are grouped together")
    check(bw != nil && bw?.instance != aw?.instance && bw?.tabs.count == 2, "the other context is a separate window group")
    check(aw?.tabs.first { $0.title == "A1" }?.url?.hasPrefix("data:text/html") == true, "URLs are available")

    // merge against fake CG windows with the same bounds: matched by frame, profile voted
    if let aw, let bw {
        func item(_ id: UInt32, _ f: CGRect, dir: String?) -> WindowItem {
            WindowItem(id: id, pid: 1, browserID: "com.google.Chrome", kind: .browser, appName: "c", rawTitle: "x", pageTitle: "x", profileDir: dir, profileLabel: nil,
                       minimized: false, onScreen: true, zIndex: Int(id), tabCount: nil, frame: f)
        }
        let r = TabMerge.merge(ax: [:], windows: [item(1, aw.frame, dir: "Default"), item(2, bw.frame, dir: nil)], ext: [aw, bw])
        check(r.status[1] == .readable(aw.tabs.count, .helper) && r.status[2] == .readable(2, .helper), "merge: both windows readable through CDP")
        check(r.instanceProfile[aw.instance] == "Default", "merge: the profile of a context is learned from a window that has one")
        check(r.profileForWindow[2] == nil, "merge: unknown context stays unresolved (no guessing)")
    }

    // JS heap (the only per-tab memory figure CDP offers)
    if let id = a1 {
        let h = await b.jsHeapMB(id)
        check(h != nil && h! > 0, "jsHeapMB returns a figure (\(h.map { String(format: "%.1f MB", $0) } ?? "nil"))")
    }
    // activate and close
    if let id = a2 { do { try await b.activate(id); check(true, "activateTarget works") } catch { check(false, "activateTarget: \(error)") } }
    if let id = b2 {
        let ok = (try? await b.close(id)) ?? false
        try? await Task.sleep(nanoseconds: 500_000_000)
        ts = (try? await b.targets()) ?? []
        check(ok && !ts.contains { $0.id == id } && ts.contains { $0.title == "B1" }, "closeTarget closes exactly that page")
    }
    // processes
    let pi = try? await client.call("SystemInfo.getProcessInfo")
    let plist = (pi?["processInfo"] as? [[String: Any]]) ?? []
    print("INFO SystemInfo.getProcessInfo: \(plist.count) processes, keys: \(Set(plist.flatMap { $0.keys }).sorted())")
    if let any = try? await client.call("Target.getTargets"), let first = (any["targetInfos"] as? [[String: Any]])?.first { print("INFO targetInfo keys: \(first.keys.sorted())") }
    client.close()
    print(failures == 0 ? "all CDP checks passed" : "\(failures) CDP check(s) failed")
    exit(failures == 0 ? 0 : 1)
}
RunLoop.main.run()
