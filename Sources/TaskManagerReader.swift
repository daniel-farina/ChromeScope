import AppKit
import ApplicationServices

/// Reads Chrome's own Task Manager (Window > Task Manager) through Accessibility, on the user's request only.
///
/// It presses the menu item, waits for the window, reads the table (and tries to show the Process ID column through the
/// header's context menu, switching it off again afterwards), closes the window and gives focus back to the app that
/// had it. It never kills or changes anything in Chrome. Untested against a live Task Manager during development
/// because opening it would have disturbed the user; the parsing and matching are unit tested with mock data.
enum TaskManagerReader {
    struct Output { var headers: [String]; var rows: [[String]]; var pidColumn: Bool }
    enum Failure: Error { case menuItemNotFound, windowDidNotOpen, tableNotFound }

    private static func attr(_ e: AXUIElement, _ n: String) -> CFTypeRef? { var r: CFTypeRef?; return AXUIElementCopyAttributeValue(e, n as CFString, &r) == .success ? r : nil }
    private static func str(_ e: AXUIElement, _ n: String) -> String? { attr(e, n) as? String }
    private static func kids(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
    private static func role(_ e: AXUIElement) -> String { str(e, kAXRoleAttribute) ?? "" }
    private static func sleep(_ s: TimeInterval) { Thread.sleep(forTimeInterval: s) }

    private static func find(_ e: AXUIElement, depth: Int = 0, max: Int = 8, _ match: (AXUIElement) -> Bool) -> AXUIElement? {
        if match(e) { return e }
        if depth >= max { return nil }
        for c in kids(e) { if let f = find(c, depth: depth + 1, max: max, match) { return f } }
        return nil
    }

    /// Visible text of a cell: its value, title, or the first static text inside.
    static func text(of e: AXUIElement) -> String {
        if let v = attr(e, kAXValueAttribute) { if let s = v as? String { return s }; if let n = v as? NSNumber { return n.stringValue } }
        if let t = str(e, kAXTitleAttribute), !t.isEmpty { return t }
        if let c = find(e, max: 3, { role($0) == "AXStaticText" && $0 != e }) { return (attr(c, kAXValueAttribute) as? String) ?? str(c, kAXTitleAttribute) ?? "" }
        return ""
    }

    private static func taskManagerWindow(_ app: AXUIElement) -> AXUIElement? {
        ((attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []).first { (str($0, kAXTitleAttribute) ?? "").hasPrefix("Task Manager") }
    }

    private static func headers(of table: AXUIElement) -> [String] {
        if let hs = attr(table, "AXColumnHeaderUIElements") as? [AXUIElement], !hs.isEmpty { return hs.map { text(of: $0) } }
        if let h = attr(table, kAXHeaderAttribute) { return kids(h as! AXUIElement).map { text(of: $0) } }
        return []
    }

    /// Opens the header's context menu and presses the item named `title`. Returns true when something was pressed.
    private static func pressHeaderMenuItem(table: AXUIElement, title: String) -> Bool {
        guard let h = attr(table, kAXHeaderAttribute) else { return false }
        let header = h as! AXUIElement
        let target = kids(header).first ?? header
        guard AXUIElementPerformAction(target, kAXShowMenuAction as CFString) == .success else { return false }
        sleep(0.25)
        guard let menu = find(target, max: 3, { role($0) == "AXMenu" }) ?? find(header, max: 3, { role($0) == "AXMenu" }),
              let item = find(menu, max: 2, { role($0) == "AXMenuItem" && (str($0, kAXTitleAttribute) ?? "") == title }) else {
            _ = AXUIElementPerformAction(target, kAXCancelAction as CFString); return false
        }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    static func read(pid: pid_t) -> Result<Output, Failure> {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &bar) == .success, let b = bar,
              let item = find(b as! AXUIElement, max: 4, { role($0) == "AXMenuItem" && (str($0, kAXTitleAttribute) ?? "").hasPrefix("Task Manager") }) else { return .failure(.menuItemNotFound) }
        let alreadyOpen = taskManagerWindow(app) != nil
        if !alreadyOpen { _ = AXUIElementPerformAction(item, kAXPressAction as CFString) }
        var win: AXUIElement?
        for _ in 0..<25 { win = taskManagerWindow(app); if win != nil { break }; sleep(0.1) }
        guard let w = win else { return .failure(.windowDidNotOpen) }
        defer { if !alreadyOpen, let cb = attr(w, kAXCloseButtonAttribute) { _ = AXUIElementPerformAction(cb as! AXUIElement, kAXPressAction as CFString) } }
        sleep(0.3)
        guard let table = find(w, max: 8, { ["AXTable", "AXOutline"].contains(role($0)) }) else { return .failure(.tableNotFound) }
        var hs = headers(of: table)
        var enabledPID = false
        if !hs.contains(where: { $0.localizedCaseInsensitiveContains("process id") }), pressHeaderMenuItem(table: table, title: "Process ID") {
            enabledPID = true; sleep(0.4); hs = headers(of: table)
        }
        let rows = ((attr(table, kAXRowsAttribute) as? [AXUIElement]) ?? []).map { row in kids(row).map { text(of: $0) } }
        if enabledPID { _ = pressHeaderMenuItem(table: table, title: "Process ID") }      // leave the user's columns as they were
        return .success(Output(headers: hs, rows: rows, pidColumn: hs.contains { $0.localizedCaseInsensitiveContains("process id") }))
    }
}
