import Foundation

// Chrome DevTools Protocol client (browser-level WebSocket), Foundation only.
//
// Two ways to reach it:
//  * Chrome 144+: chrome://inspect/#remote-debugging, "Allow remote debugging for this browser instance". Chrome then
//    writes DevToolsActivePort (port and browser websocket path) into the user-data directory and shows an approval
//    prompt for every WebSocket connection. Opt-in, started by the user.
//  * A Chrome launched with --remote-debugging-port and a non-default --user-data-dir (used by the tests).
// Only target metadata is read (titles, URLs, window bounds). No page is attached to except for the optional JS heap
// figure, and no page script is ever run.

struct CDPTarget: Equatable {
    var id: String
    var title: String
    var url: String
    var contextID: String
    var windowID: Int?
    var frame: CGRect
    var windowState: String
}

enum CDPError: Error, Equatable { case notConnected, timeout, closed, protocolError(String) }

final class CDPClient: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private let lock = NSLock()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var openWaiter: CheckedContinuation<Void, Error>?
    private(set) var isOpen = false
    var onEvent: ((String, [String: Any]) -> Void)?
    var onClose: (() -> Void)?

    override init() {
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 120          // the approval prompt holds the handshake until the user answers
        cfg.waitsForConnectivity = false
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    // MARK: connection

    /// Reads port and path from a DevToolsActivePort file (two lines). Nothing else in the data directory is touched.
    static func endpoint(fromActivePortFile url: URL) -> URL? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count >= 2, let port = Int(lines[0].trimmingCharacters(in: .whitespaces)), (1...65535).contains(port),
              lines[1].hasPrefix("/devtools/browser/") else { return nil }
        return URL(string: "ws://127.0.0.1:\(port)\(lines[1].trimmingCharacters(in: .whitespaces))")
    }

    /// Resolves once the WebSocket is open (after the user approved Chrome's prompt, when there is one).
    func connect(to url: URL, timeout: TimeInterval = 90) async throws {
        guard url.host == "127.0.0.1" || url.host == "localhost" else { throw CDPError.protocolError("only localhost") }
        let t = session.webSocketTask(with: url)
        t.maximumMessageSize = 32 << 20
        task = t
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { [self] in
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    lock.lock(); openWaiter = c; lock.unlock()
                    t.resume()
                }
            }
            group.addTask { try await Task.sleep(nanoseconds: UInt64(timeout * 1e9)); throw CDPError.timeout }
            do { try await group.next(); group.cancelAll() } catch { group.cancelAll(); t.cancel(with: .goingAway, reason: nil); throw error }
        }
        receiveLoop(t)
    }

    func urlSession(_ s: URLSession, webSocketTask t: URLSessionWebSocketTask, didOpenWithProtocol p: String?) {
        lock.lock(); isOpen = true; let w = openWaiter; openWaiter = nil; lock.unlock()
        w?.resume()
    }
    func urlSession(_ s: URLSession, task t: URLSessionTask, didCompleteWithError e: Error?) {
        lock.lock(); let w = openWaiter; openWaiter = nil; isOpen = false; let p = pending; pending = [:]; lock.unlock()
        w?.resume(throwing: e ?? CDPError.closed)
        p.values.forEach { $0.resume(throwing: CDPError.closed) }
        onClose?()
    }
    func urlSession(_ s: URLSession, webSocketTask t: URLSessionWebSocketTask, didCloseWith code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        lock.lock(); isOpen = false; let p = pending; pending = [:]; lock.unlock()
        p.values.forEach { $0.resume(throwing: CDPError.closed) }
        onClose?()
    }

    func close() { task?.cancel(with: .goingAway, reason: nil); isOpen = false }

    private func receiveLoop(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure: return
            case .success(let msg):
                var data: Data?
                switch msg { case .string(let s): data = s.data(using: .utf8); case .data(let d): data = d; @unknown default: break }
                if let data, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    if let id = obj["id"] as? Int {
                        self.lock.lock(); let c = self.pending.removeValue(forKey: id); self.lock.unlock()
                        if let err = obj["error"] as? [String: Any] { c?.resume(throwing: CDPError.protocolError((err["message"] as? String) ?? "error")) }
                        else { c?.resume(returning: (obj["result"] as? [String: Any]) ?? [:]) }
                    } else if let m = obj["method"] as? String {
                        self.onEvent?(m, (obj["params"] as? [String: Any]) ?? [:])
                    }
                }
                self.receiveLoop(t)
            }
        }
    }

    // MARK: calls

    func call(_ method: String, _ params: [String: Any] = [:], sessionID: String? = nil, timeout: TimeInterval = 10) async throws -> [String: Any] {
        guard isOpen, let t = task else { throw CDPError.notConnected }
        return try await withThrowingTaskGroup(of: [String: Any].self) { group in
            group.addTask { [self] in
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<[String: Any], Error>) in
                    lock.lock(); let id = nextID; nextID += 1; pending[id] = c; lock.unlock()
                    var msg: [String: Any] = ["id": id, "method": method, "params": params]
                    if let sessionID { msg["sessionId"] = sessionID }
                    guard let data = try? JSONSerialization.data(withJSONObject: msg), let s = String(data: data, encoding: .utf8) else {
                        lock.lock(); pending[id] = nil; lock.unlock(); c.resume(throwing: CDPError.protocolError("encode")); return
                    }
                    t.send(.string(s)) { [self] err in
                        if err != nil { lock.lock(); let cc = pending.removeValue(forKey: id); lock.unlock(); cc?.resume(throwing: CDPError.closed) }
                    }
                }
            }
            group.addTask { try await Task.sleep(nanoseconds: UInt64(timeout * 1e9)); throw CDPError.timeout }
            defer { group.cancelAll() }
            return try await group.next() ?? [:]
        }
    }
}

// MARK: - Browser-level operations

final class CDPBrowser {
    let client: CDPClient
    init(client: CDPClient) { self.client = client }

    /// Every page target of every browser context (profile), with its window id and bounds.
    func targets() async throws -> [CDPTarget] {
        let r = try await client.call("Target.getTargets")
        let infos = (r["targetInfos"] as? [[String: Any]]) ?? []
        let pages = infos.filter { ($0["type"] as? String) == "page" }
        var out: [CDPTarget] = []
        // window lookups, 12 at a time
        var idx = 0
        while idx < pages.count {
            let chunk = Array(pages[idx..<min(idx + 12, pages.count)])
            idx += 12
            let part: [CDPTarget] = await withTaskGroup(of: CDPTarget?.self) { g in
                for info in chunk {
                    g.addTask { [client] in
                        guard let id = info["targetId"] as? String else { return nil }
                        var t = CDPTarget(id: id, title: (info["title"] as? String) ?? "", url: (info["url"] as? String) ?? "",
                                          contextID: (info["browserContextId"] as? String) ?? "default", windowID: nil, frame: .zero, windowState: "normal")
                        if let w = try? await client.call("Browser.getWindowForTarget", ["targetId": id]) {
                            t.windowID = w["windowId"] as? Int
                            if let b = w["bounds"] as? [String: Any] {
                                func d(_ k: String) -> Double { (b[k] as? NSNumber)?.doubleValue ?? 0 }
                                t.frame = CGRect(x: d("left"), y: d("top"), width: d("width"), height: d("height"))
                                t.windowState = (b["windowState"] as? String) ?? "normal"
                            }
                        }
                        return t
                    }
                }
                var res: [CDPTarget] = []
                for await t in g { if let t { res.append(t) } }
                return res
            }
            out += part
        }
        // keep Chrome's own order
        let order = Dictionary(uniqueKeysWithValues: pages.enumerated().compactMap { i, p in (p["targetId"] as? String).map { ($0, i) } })
        return out.filter { $0.windowID != nil }.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
    }

    func activate(_ targetID: String) async throws { _ = try await client.call("Target.activateTarget", ["targetId": targetID]) }

    @discardableResult
    func close(_ targetID: String) async throws -> Bool {
        let r = try await client.call("Target.closeTarget", ["targetId": targetID])
        return (r["success"] as? Bool) ?? true
    }

    /// JS heap used by the page, in MB. This is only the JavaScript heap, not the tab's memory. Attaches to the target
    /// for one call and detaches again.
    func jsHeapMB(_ targetID: String) async -> Double? {
        guard let a = try? await client.call("Target.attachToTarget", ["targetId": targetID, "flatten": true]),
              let sid = a["sessionId"] as? String else { return nil }
        defer { Task { _ = try? await client.call("Target.detachFromTarget", ["sessionId": sid]) } }
        guard let h = try? await client.call("Runtime.getHeapUsage", [:], sessionID: sid), let used = (h["usedSize"] as? NSNumber)?.doubleValue else { return nil }
        return used / 1_048_576
    }

    /// Groups targets into windows (one per browser context and window id) in the shape the merge works with.
    static func windows(from t: [CDPTarget]) -> [ExtWindow] {
        var order: [String] = [], map: [String: ExtWindow] = [:]
        for x in t {
            guard let wid = x.windowID else { continue }
            let key = "\(x.contextID)/\(wid)"
            if map[key] == nil {
                order.append(key)
                map[key] = ExtWindow(instance: x.contextID, id: wid, frame: x.frame, state: x.windowState, type: "normal", incognito: false, tabs: [])
            }
            map[key]!.tabs.append(ExtTab(id: x.id, index: map[key]!.tabs.count, title: x.title, url: x.url))
        }
        return order.compactMap { map[$0] }
    }
}
