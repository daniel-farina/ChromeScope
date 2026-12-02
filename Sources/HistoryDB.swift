import Foundation
import SQLite3

/// Reads Chrome's History database through a temporary COPY (Chrome keeps the original locked and in WAL mode).
/// The original is never opened or modified; the copy is deleted right after the query. Runs off the main thread.
enum HistoryDB {
    struct Raw: Equatable { var time: Int64; var url: String; var title: String; var count: Int; var seconds: Double; var typed: Int }

    /// Chrome's page-transition core types 3 and 4 are subframes (ads, embeds): not visits the user made.
    private static let visible = "(v.transition & 255) NOT IN (3, 4) AND u.hidden = 0"

    private static func text(_ s: OpaquePointer?, _ i: Int32) -> String {
        guard let c = sqlite3_column_text(s, i) else { return "" }
        return String(cString: c)
    }

    private static func run(_ db: OpaquePointer, _ sql: String, _ binds: [Int64?], _ map: (OpaquePointer) -> Raw) -> [Raw] {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let s = st else { return [] }
        defer { sqlite3_finalize(s) }
        for (i, b) in binds.enumerated() { if let b { sqlite3_bind_int64(s, Int32(i + 1), b) } else { sqlite3_bind_null(s, Int32(i + 1)) } }
        var out: [Raw] = []
        while sqlite3_step(s) == SQLITE_ROW { out.append(map(s)) }
        return out
    }

    /// Opens a copy of `file` (and its -wal) and runs `body` on it. nil when the file is missing or cannot be copied.
    static func withCopy<T>(of file: URL, _ body: (OpaquePointer) -> T) -> T? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return nil }
        let dir = fm.temporaryDirectory.appendingPathComponent("cs-hist-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return nil }
        let copy = dir.appendingPathComponent("History")
        guard (try? fm.copyItem(at: file, to: copy)) != nil else { return nil }
        let wal = URL(fileURLWithPath: file.path + "-wal")
        if fm.fileExists(atPath: wal.path) { try? fm.copyItem(at: wal, to: URL(fileURLWithPath: copy.path + "-wal")) }
        var db: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let d = db else { sqlite3_close(db); return nil }   // writable only because it is OUR copy: lets SQLite replay the WAL
        defer { sqlite3_close(d) }
        sqlite3_exec(d, "PRAGMA query_only = 1", nil, nil, nil)
        return body(d)
    }

    /// Newest visits first, strictly before `before` (Chrome time) when given.
    static func recent(_ db: OpaquePointer, before: Int64?, limit: Int) -> [Raw] {
        run(db, "SELECT v.visit_time, u.url, u.title, 1, v.visit_duration, 0 FROM visits v JOIN urls u ON u.id = v.url WHERE (?1 IS NULL OR v.visit_time < ?1) AND \(visible) ORDER BY v.visit_time DESC LIMIT ?2",
            [before, Int64(limit)]) { s in
            Raw(time: sqlite3_column_int64(s, 0), url: text(s, 1), title: text(s, 2), count: 1, seconds: Double(sqlite3_column_int64(s, 4)) / 1_000_000, typed: 0)
        }
    }

    /// Pages ranked by visits (or by time spent) since `since` (Chrome time); all time uses the stored counters.
    static func visited(_ db: OpaquePointer, since: Int64?, byDuration: Bool, limit: Int) -> [Raw] {
        let order = byDuration ? "SUM(v.visit_duration) DESC, COUNT(*) DESC" : "COUNT(*) DESC"
        if since == nil && !byDuration {
            return run(db, "SELECT last_visit_time, url, title, visit_count, 0, typed_count FROM urls WHERE hidden = 0 AND visit_count > 0 ORDER BY visit_count DESC LIMIT ?1", [Int64(limit)]) { s in
                Raw(time: sqlite3_column_int64(s, 0), url: text(s, 1), title: text(s, 2), count: Int(sqlite3_column_int64(s, 3)), seconds: 0, typed: Int(sqlite3_column_int64(s, 5)))
            }
        }
        return run(db, "SELECT MAX(v.visit_time), u.url, u.title, COUNT(*), COALESCE(SUM(v.visit_duration), 0), u.typed_count FROM visits v JOIN urls u ON u.id = v.url WHERE (?1 IS NULL OR v.visit_time >= ?1) AND \(visible) GROUP BY u.id ORDER BY \(order) LIMIT ?2",
                   [since, Int64(limit)]) { s in
            Raw(time: sqlite3_column_int64(s, 0), url: text(s, 1), title: text(s, 2), count: Int(sqlite3_column_int64(s, 3)), seconds: Double(sqlite3_column_int64(s, 4)) / 1_000_000, typed: Int(sqlite3_column_int64(s, 5)))
        }
    }
}

/// Per-profile History reads with a small cache keyed by the files' modification times.
final class HistoryStore {
    private var cache: [String: (sig: String, rows: [HistoryDB.Raw])] = [:]
    private let lock = NSLock()

    private func signature(_ file: URL) -> String {
        [file.path, file.path + "-wal"].map { p -> String in
            guard let v = try? URL(fileURLWithPath: p).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return "-" }
            return "\(v.contentModificationDate?.timeIntervalSince1970 ?? 0)/\(v.fileSize ?? 0)"
        }.joined(separator: "|")
    }

    private func cached(_ key: String, file: URL, _ compute: () -> [HistoryDB.Raw]?) -> [HistoryDB.Raw] {
        let sig = signature(file)
        lock.lock(); let hit = cache[key]; lock.unlock()
        if let hit, hit.sig == sig { return hit.rows }
        let rows = compute() ?? []
        lock.lock(); cache[key] = (sig, rows); if cache.count > 200 { cache = [:] }; lock.unlock()
        return rows
    }

    private func file(_ base: URL, _ p: ProfileInfo) -> URL { base.appendingPathComponent(p.dir).appendingPathComponent("History") }

    static func base(_ def: BrowserDef) -> URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(def.supportDir)") }

    func recent(profiles: [ProfileInfo], def: BrowserDef, before: Int64?, limit: Int) -> [LinkRow] {
        let base = Self.base(def)
        var lists: [[LinkRow]] = []
        for p in profiles {
            let f = file(base, p)
            let raws = cached("r|\(p.dir)|\(before ?? 0)|\(limit)", file: f) { HistoryDB.withCopy(of: f) { HistoryDB.recent($0, before: before, limit: limit) } }
            lists.append(raws.map { LinkRow(title: $0.title, url: $0.url, profileDir: p.dir, profileName: p.name, date: WebKitTime.date($0.time), seconds: $0.seconds > 0 ? $0.seconds : nil) })
        }
        return HistoryLogic.mergeNewest(lists, limit: limit)
    }

    func visited(profiles: [ProfileInfo], def: BrowserDef, range: HistoryRange, mode: VisitedMode, now: Date = Date()) -> [LinkRow] {
        let base = Self.base(def)
        let since = range.since(now: now).map(WebKitTime.micros)
        var rows: [LinkRow] = []
        for p in profiles {
            let f = file(base, p)
            let raws = cached("v|\(p.dir)|\(range.rawValue)|\(mode.rawValue)|\(since.map { $0 / 60_000_000 } ?? 0)", file: f) { HistoryDB.withCopy(of: f) { HistoryDB.visited($0, since: since, byDuration: mode == .activity, limit: 400) } }
            rows += raws.map { LinkRow(title: $0.title, url: $0.url, profileDir: p.dir, profileName: p.name, date: WebKitTime.date($0.time), count: $0.count, seconds: $0.seconds, typed: $0.typed) }
        }
        return rows
    }
}
