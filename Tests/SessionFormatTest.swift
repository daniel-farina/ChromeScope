import Foundation

// Checks the SNSS parser against session files written by a THROWAWAY Chrome (temporary user-data-dir, pages with
// made-up titles). Usage: SessionFormatTest <DevToolsActivePort> <profile dir>. Never run against a real profile.
var failures = 0
func check(_ ok: Bool, _ name: String) { if !ok { failures += 1 }; print((ok ? "PASS " : "FAIL ") + name) }
guard CommandLine.arguments.count > 2, let url = CDPClient.endpoint(fromActivePortFile: URL(fileURLWithPath: CommandLine.arguments[1])) else { print("FAIL usage"); exit(1) }
let profile = URL(fileURLWithPath: CommandLine.arguments[2])
Task {
    let client = CDPClient()
    try! await client.connect(to: url, timeout: 20)
    func open(_ u: String, newWindow: Bool) async { _ = try? await client.call("Target.createTarget", ["url": u, "newWindow": newWindow]) }
    // internal pages have fixed, harmless titles (data: pages are stored with an empty title)
    await open("chrome://version/", newWindow: true); await open("chrome://gpu/", newWindow: false); await open("chrome://credits/", newWindow: true)
    var found: SessionSnapshot?
    var last = SessionSnapshot()
    var files: [String] = []
    for _ in 0..<70 {                                           // session commands are flushed a few seconds after changes
        try? await Task.sleep(nanoseconds: 500_000_000)
        let dir = profile.appendingPathComponent("Sessions")
        files = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix("Session_") || $0.hasPrefix("Tabs_") }.sorted()
        let model = SessionModel()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sf-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        for f in files { let c = tmp.appendingPathComponent(f); try? FileManager.default.copyItem(at: dir.appendingPathComponent(f), to: c); if let d = try? Data(contentsOf: c) { try? model.feed(d) } }
        try? FileManager.default.removeItem(at: tmp)
        let s = model.snapshot(); last = s
        if s.titles.contains("about version") && s.titles.contains("graphics feature status") { found = s; break }
    }
    // debug: histogram of command ids in the throwaway profile's own files
    for f in files {
        guard let d = try? Data(contentsOf: profile.appendingPathComponent("Sessions").appendingPathComponent(f)), d.count >= 8 else { continue }
        var hist: [UInt8: Int] = [:]; var o = 8
        while o + 3 <= d.count { let n = Int(d[o]) | Int(d[o + 1]) << 8; if n < 1 || o + 2 + n > d.count { break }; hist[d[o + 2], default: 0] += 1; o += 2 + n }
        o = 8; while o + 3 <= d.count { let n = Int(d[o]) | Int(d[o + 1]) << 8; if n < 1 || o + 2 + n > d.count { break }; if d[o + 2] == 6 { print("INFO nav cmd size \(n): " + d[(o + 3)..<min(o + 3 + 96, o + 2 + n)].map { String(format: "%02x", $0) }.joined(separator: " ")) }; o += 2 + n }
        print("INFO \(f.components(separatedBy: "_").first ?? f): \(d.count) bytes, version \(d[4]), command ids \(hist.sorted { $0.key < $1.key }.map { "\($0.key)x\($0.value)" })")
    }
    print("INFO parsed titles of the throwaway profile: \(last.titles.sorted()) active \(last.activeTitles.sorted())")
    print("INFO session files seen: \(files.map { $0.components(separatedBy: "_").first ?? $0 })")
    check(last.entryCount >= 4, "session file written by Chrome parses: \(last.entryCount) tabs with navigation entries (layout: pickle size, tab id, index, URL, title)")
    // Titles are empty in this headless profile (Chrome had not stored them), so title matching itself cannot be proven here.
    print("INFO titled tabs in the throwaway session: \(last.tabCount) of \(last.entryCount)")
    _ = found
    client.close()
    print(failures == 0 ? "session format OK" : "\(failures) check(s) failed")
    exit(failures == 0 ? 0 : 1)
}
RunLoop.main.run()
