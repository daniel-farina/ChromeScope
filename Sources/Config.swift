import AppKit
import Carbon.HIToolbox

enum Config {
    static let appName = "ChromeScope"
    static let bundleID = "local.dan.ChromeScope"

    // Global hotkey: ctrl + opt + cmd + C. Change the key code / modifiers here and rebuild.
    static let hotKeyCode: UInt32 = UInt32(kVK_ANSI_C)
    static let hotKeyModifiers: UInt32 = UInt32(controlKey | optionKey | cmdKey)
    static let hotKeyLabel = "⌃⌥⌘C"

    // Previews: cache by memory size
    static let previewCacheBytes = 160 * 1024 * 1024
    static let previewMaxAge: TimeInterval = 15 * 60
    static let minCardWidth: CGFloat = 210
    static let cardSpacing: CGFloat = 16

    // UserDefaults keys
    static let panelSizeKey = "panelSize"        // full | large | compact
    static let previewSizeKey = "previewSize"    // s | m | l
    static let sessionMatchKey = "sessionMatch"     // identify other-Space windows from Chrome's session data (default on)
    static let historyFeaturesKey = "historyFeatures"   // Recently closed, Most visited, History (reads Chrome's history locally; default on)
    static let colourIconKey = "colourIcon"
    static let tabCountsKey = "tabCounts"
    static let dismissedScreenRecordingKey = "dismissedScreenRecordingCard"
    static let dismissedAccessibilityKey = "dismissedAccessibilityCard"
}

extension UserDefaults {
    func bool(_ key: String, default d: Bool) -> Bool { object(forKey: key) == nil ? d : bool(forKey: key) }
}

enum Permissions {
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }
    static var accessibility: Bool { AXIsProcessTrusted() }

    /// Can this process read Chrome's Local State? macOS can block other apps' data for an app without Full Disk
    /// Access; the CLI run from a terminal may work while the installed app does not.
    static var chromeDataReadable: Bool {
        let u = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Google/Chrome/Local State")
        guard FileManager.default.fileExists(atPath: u.path) else { return true }
        return (try? Data(contentsOf: u)) != nil
    }

    static func openSettings(_ pane: String) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(u) }
    }
    /// Explicit user action only. Shows the system prompt once; afterwards opens the settings pane.
    static func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() { openSettings("Privacy_ScreenCapture") }
    }
    static func requestAccessibility(openPane: Bool = true) {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(opts) && openPane { openSettings("Privacy_Accessibility") }
    }
}

enum PanelSize: String { case full, large, compact }
enum PreviewSize: String {
    case s, m, l
    var maxCardWidth: CGFloat { self == .s ? 300 : (self == .m ? 440 : 720) }
}
extension UserDefaults {
    var panelSize: PanelSize { PanelSize(rawValue: string(forKey: Config.panelSizeKey) ?? "") ?? .full }
    var previewSize: PreviewSize { PreviewSize(rawValue: string(forKey: Config.previewSizeKey) ?? "") ?? .l }
}

enum Paths {
    static var support: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ChromeScope")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}
