import AppKit
import ApplicationServices

/// Raises and focuses one exact window. Selection only: never closes or changes anything.
enum Focus {
    static func raise(_ w: WindowItem) {
        guard let app = NSRunningApplication(processIdentifier: w.pid) else { return }
        var done = false
        if Permissions.accessibility, let el = axWindow(pid: w.pid, id: w.id) {
            if let m = attr(el, kAXMinimizedAttribute), (m as? Bool) == true {
                AXUIElementSetAttributeValue(el, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            AXUIElementPerformAction(el, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(el, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            done = true
        }
        if !done && w.kind == .browser { appleScriptRaise(w) }      // other Space / no Accessibility
        app.activate(options: [])
        // If macOS refused the activation (it can, for background apps), fall back to Apple events.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != w.pid {
                run("tell application id \"\(app.bundleIdentifier ?? w.browserID)\" to activate")
            }
        }
    }

    /// Opens a new window in a profile (or focuses the profile's window if Chrome decides so).
    /// Arguments are passed as an array; nothing goes through a shell. `dir` must be a known profile directory.
    static func openProfile(bundleID: String, dir: String, url: String? = nil) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var args = ["-n", "-b", bundleID, "--args", "--profile-directory=\(dir)"]
        if let url, let u = URL(string: url), ["http", "https", "file", "chrome"].contains(u.scheme?.lowercased() ?? "") { args.append(url) }   // allow-listed schemes, one argument
        p.arguments = args
        try? p.run()
    }

    private static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var r: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &r) == .success ? r : nil
    }

    private static func axWindow(pid: pid_t, id: UInt32) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let wins = attr(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        for w in wins {
            var wid: CGWindowID = 0
            if _AXUIElementGetWindow(w, &wid) == .success, wid == id { return w }
        }
        return nil
    }

    private static func esc(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }

    /// Finds the window whose active tab has the same title and moves it to the front (Chrome's own scripting).
    private static func appleScriptRaise(_ w: WindowItem) {
        run("""
        tell application id "\(w.browserID)"
            repeat with i from 1 to count of windows
                try
                    if (title of active tab of window i) is "\(esc(w.pageTitle))" then
                        try
                            set minimized of window i to false
                        end try
                        set index of window i to 1
                        exit repeat
                    end if
                end try
            end repeat
            activate
        end tell
        """)
    }

    @discardableResult private static func run(_ src: String) -> Bool {
        var e: NSDictionary?
        TabCounts.warmUp()
        _ = NSAppleScript(source: src)?.executeAndReturnError(&e)
        return e == nil
    }
}
