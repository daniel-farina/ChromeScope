import Foundation

// Pure onboarding state machine and view model. No AppKit: unit tested by scripts/test.sh.
//
// The current step is always DERIVED from the live permission snapshot plus a few persisted facts
// (what was requested and when, which optional steps were passed, whether a restart is pending).
// That is what makes resume after a restart exact: nothing about "where we were" has to be remembered
// except those facts.

enum Perm: String, Codable, CaseIterable { case fullDiskAccess, accessibility, screenRecording }

enum RDStatus: Equatable {
    case off, noPortFile, ready, connecting
    case connected(tabs: Int, profiles: Int)
    case failed(String)
}

struct PermSnapshot: Equatable {
    var accessibility = false
    var accessibilityUsable: Bool? = nil     // trusted but the Accessibility API still refuses: stale entry
    var screenRecording = false
    var screenRecordingUsable: Bool? = nil   // preflight true but a test capture found nothing: needs a restart
    var chromeInstalled = true
    var launchAtLogin = false
    var automation = false
    var remoteDebugging = RDStatus.off
    var chromeDataReadable = true             // Full Disk Access probe: Local State can be read (profile names, session data, history)
    var probes: [String: String] = [:]        // exact result of each functional probe, keyed by row id
}

struct OnboardingState: Codable, Equatable {
    var finished = false                    // the user pressed Done once
    var previewsSkipped = false             // "Continue without previews"
    var extrasSeen = false                  // passed the optional step
    var awaitingRestart = false             // a restart was triggered from onboarding
    var restartFor: String? = nil
    var requested: [String: Double] = [:]   // Perm.rawValue -> time of the last request
}

enum OnboardingStep: Int, Comparable, Codable {
    case fullDiskAccess, accessibility, screenRecording, extras, allSet
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

enum RowStatus: Equatable {
    case granted
    case notAsked
    case waiting          // asked, not granted yet
    case stuck            // asked a while ago and still not granted: restart / re-add entry
    case needsRestart     // reported granted but not effective in this process
}

enum Onboarding {
    static let stuckAfter: [Perm: Double] = [.screenRecording: 4, .accessibility: 10, .fullDiskAccess: 4]

    static func satisfied(_ p: Perm, _ s: PermSnapshot) -> Bool {
        switch p {
        case .fullDiskAccess: return s.chromeDataReadable
        case .accessibility: return s.accessibility && s.accessibilityUsable != false
        case .screenRecording: return s.screenRecording && s.screenRecordingUsable != false
        }
    }

    static func status(_ p: Perm, _ s: PermSnapshot, _ st: OnboardingState, now: Double) -> RowStatus {
        if satisfied(p, s) { return .granted }
        let granted = p == .accessibility ? s.accessibility : (p == .screenRecording ? s.screenRecording : false)
        if granted { return .needsRestart }                // granted on paper, not usable in this process
        guard let t = st.requested[p.rawValue] else { return .notAsked }
        return now - t >= (stuckAfter[p] ?? 8) ? .stuck : .waiting
    }

    static func currentStep(_ s: PermSnapshot, _ st: OnboardingState) -> OnboardingStep {
        if !satisfied(.fullDiskAccess, s) { return .fullDiskAccess }
        if !satisfied(.accessibility, s) { return .accessibility }
        if !satisfied(.screenRecording, s) && !st.previewsSkipped { return .screenRecording }
        if !st.extrasSeen { return .extras }
        return .allSet
    }

    /// Required permissions that are missing right now.
    static func missingRequired(_ s: PermSnapshot, _ st: OnboardingState) -> [Perm] {
        var m: [Perm] = []
        if !satisfied(.fullDiskAccess, s) { m.append(.fullDiskAccess) }
        if !satisfied(.accessibility, s) { m.append(.accessibility) }
        if !satisfied(.screenRecording, s) && !st.previewsSkipped { m.append(.screenRecording) }
        return m
    }

    /// Show the window at launch? Yes until the user has finished once, after a restart it triggered,
    /// and whenever a required permission is missing (a regression after finishing included).
    static func shouldShowAtLaunch(_ s: PermSnapshot, _ st: OnboardingState) -> Bool {
        st.awaitingRestart || !st.finished || !missingRequired(s, st).isEmpty
    }

    /// At panel open: only an Accessibility regression after the user finished sends them back to setup
    /// (without Accessibility the panel cannot group or raise). Screen Recording falls back to the card.
    static func panelNeedsSetup(_ s: PermSnapshot, _ st: OnboardingState) -> Bool {
        st.finished && (!satisfied(.accessibility, s) || !satisfied(.fullDiskAccess, s))
    }

    // MARK: transitions

    static func markRequested(_ st: inout OnboardingState, _ p: Perm, now: Double) { st.requested[p.rawValue] = now }

    static func beginRestart(_ st: inout OnboardingState, for p: Perm?) {
        st.awaitingRestart = true
        st.restartFor = p?.rawValue
    }

    /// Called at launch. Returns true when this launch is the continuation of a restart.
    @discardableResult
    static func resumeAfterLaunch(_ st: inout OnboardingState) -> Bool {
        let was = st.awaitingRestart
        st.awaitingRestart = false
        st.restartFor = nil
        return was
    }

    static func skipPreviews(_ st: inout OnboardingState) { st.previewsSkipped = true }
    static func passExtras(_ st: inout OnboardingState) { st.extrasSeen = true }
    static func finish(_ st: inout OnboardingState) { st.finished = true }

    /// A permission that was skipped or finished earlier but is now absent counts as a regression:
    /// forget the "skipped" choice only if the user grants it later, never silently.
    static func normalise(_ st: inout OnboardingState, _ s: PermSnapshot) {
        if st.previewsSkipped && satisfied(.screenRecording, s) { st.previewsSkipped = false }
    }

    // MARK: view model

    enum ButtonKind: String {
        case requestAX, requestSR, openAXPane, openSRPane, restart, skipPreviews, enableLogin, askAutomation, continueExtras, done
        case openChromeSwitch, connectRD, disableRD, openFullDiskAccess
    }
    struct ButtonVM: Equatable { var kind: ButtonKind; var title: String; var enabled = true; var prominent = false }
    enum RowState: Equatable { case granted, active, locked, optionalOff, warning }
    struct RowVM: Equatable {
        var id: String
        var title: String
        var why: String
        var required: Bool
        var state: RowState
        var statusText: String
        var hint: String?
        var buttons: [ButtonVM]
        var detail: String? = nil          // the exact probe result
    }
    struct VM: Equatable {
        var step: OnboardingStep
        var title: String
        var subtitle: String
        var rows: [RowVM]
        var primary: ButtonVM?
        var secondary: ButtonVM?
    }

    static let reAddHint = "Switched on in System Settings but still not working? Restart ChromeScope. If it stays that way, select the old ChromeScope entry, press − to remove it, then add ChromeScope again with +."
    static let restartHint = "Switched on. macOS applies this permission only after the app restarts."

    static func viewModel(_ s: PermSnapshot, _ st: OnboardingState, now: Double, canRestart: Bool = true) -> VM {
        let step = currentStep(s, st)
        var rows: [RowVM] = []

        // 0 Full Disk Access (first: everything reads Chrome's data, and macOS has no prompt API for it)
        do {
            let status = Onboarding.status(.fullDiskAccess, s, st, now: now)
            let active = step == .fullDiskAccess
            var btn: [ButtonVM] = []
            var hint: String? = nil
            switch status {
            case .granted: break
            case .notAsked, .waiting:
                btn = [ButtonVM(kind: .openFullDiskAccess, title: status == .waiting ? "Open Settings again" : "Open Full Disk Access", enabled: true, prominent: true)]
                hint = status == .waiting ? "Waiting for you: switch ChromeScope on in Full Disk Access (add it with + if it is not listed). This updates by itself." : "macOS has no prompt for this one: the button opens the right Settings pane."
            case .stuck, .needsRestart:
                btn = (canRestart ? [ButtonVM(kind: .restart, title: "Restart ChromeScope", prominent: true)] : []) + [ButtonVM(kind: .openFullDiskAccess, title: "Open Settings")]
                hint = "Switched on but still blocked? Full Disk Access applies to a freshly started app: restart ChromeScope. If it stays blocked, remove the old ChromeScope entry with − and add it again with +."
            }
            rows.append(RowVM(id: "fullDiskAccess", title: "Full Disk Access", why: "Lets ChromeScope read Chrome's profile list, session titles and history. Without it every window is an \"Other window\".",
                              required: true, state: status == .granted ? .granted : (status == .stuck ? .warning : (active ? .active : .locked)),
                              statusText: status == .granted ? "Granted" : (status == .waiting ? "Waiting for you in System Settings" : (status == .stuck ? "Needs attention" : "Required")),
                              hint: hint, buttons: btn))
        }
        // 1 Accessibility
        do {
            let status = Onboarding.status(.accessibility, s, st, now: now)
            let active = step == .accessibility
            var btn: [ButtonVM] = []
            var hint: String? = nil
            switch status {
            case .granted: break
            case .notAsked, .waiting:
                btn = [ButtonVM(kind: .requestAX, title: status == .waiting ? "Open Settings again" : "Grant Accessibility…", enabled: active, prominent: true)]
                if status == .waiting { hint = "Waiting for you to switch ChromeScope on in System Settings. This updates by itself." }
            case .stuck:
                btn = [ButtonVM(kind: .openAXPane, title: "Open Settings", enabled: true)]
                if canRestart { btn.insert(ButtonVM(kind: .restart, title: "Restart ChromeScope", prominent: true), at: 0) }
                hint = reAddHint
            case .needsRestart:
                btn = canRestart ? [ButtonVM(kind: .restart, title: "Restart ChromeScope", prominent: true), ButtonVM(kind: .openAXPane, title: "Open Settings")] : [ButtonVM(kind: .openAXPane, title: "Open Settings")]
                hint = s.accessibilityUsable == false ? reAddHint : restartHint
            }
            rows.append(RowVM(id: "accessibility", title: "Accessibility", why: "Groups windows by profile and brings the one you pick to the front.",
                              required: true, state: status == .granted ? .granted : (status == .stuck || status == .needsRestart ? .warning : (active ? .active : .locked)),
                              statusText: status == .granted ? "Granted" : (status == .waiting ? "Waiting for you in System Settings" : (status == .notAsked ? (active ? "Required" : "Next") : "Needs attention")),
                              hint: hint, buttons: btn))
        }
        // 2 Screen Recording
        do {
            let status = Onboarding.status(.screenRecording, s, st, now: now)
            let reached = step >= .screenRecording
            let active = step == .screenRecording
            var btn: [ButtonVM] = []
            var hint: String? = nil
            switch status {
            case .granted: break
            case .notAsked, .waiting:
                btn = [ButtonVM(kind: .requestSR, title: status == .waiting ? "Open Settings again" : "Allow Screen Recording…", enabled: active, prominent: true)]
                if status == .waiting { hint = "Waiting for you to switch ChromeScope on in System Settings. This updates by itself." }
            case .stuck, .needsRestart:
                if canRestart { btn.append(ButtonVM(kind: .restart, title: "Restart ChromeScope", prominent: true)) }
                btn.append(ButtonVM(kind: .openSRPane, title: "Open Settings"))
                hint = status == .needsRestart ? restartHint : reAddHint
            }
            let skipped = st.previewsSkipped && status != .granted
            rows.append(RowVM(id: "screenRecording", title: "Screen Recording", why: "Shows a live preview of each window. Only window images are read, nothing is saved.",
                              required: !st.previewsSkipped, state: status == .granted ? .granted : (skipped ? .optionalOff : (status == .stuck || status == .needsRestart ? .warning : (active ? .active : .locked))),
                              statusText: status == .granted ? "Granted" : (skipped ? "Skipped: cards show icons" : (status == .waiting ? "Waiting for you in System Settings" : (reached ? (status == .notAsked ? "Needed for previews" : "Needs attention") : "Next"))),
                              hint: skipped ? nil : hint, buttons: skipped ? [ButtonVM(kind: .requestSR, title: "Allow Screen Recording…", enabled: active || step == .extras)] : btn))
        }
        // 3 Launch at login
        let extrasOn = step >= .extras
        rows.append(RowVM(id: "login", title: "Launch at login", why: "Keeps ChromeScope in the menu bar after a restart.", required: false,
                          state: s.launchAtLogin ? .granted : (extrasOn ? .optionalOff : .locked),
                          statusText: s.launchAtLogin ? "On" : "Optional",
                          hint: nil, buttons: s.launchAtLogin ? [] : [ButtonVM(kind: .enableLogin, title: "Turn on", enabled: extrasOn)]))
        // 4 Automation (tab counts)
        rows.append(RowVM(id: "automation", title: "Tab URLs (Automation)", why: "Adds each tab's address (host, hover, duplicate detection). Off by default; Chrome shares only titles and URLs.", required: false,
                          state: s.automation ? .granted : (extrasOn ? .optionalOff : .locked),
                          statusText: s.automation ? "Allowed" : "Optional",
                          hint: nil, buttons: s.automation ? [] : [ButtonVM(kind: .askAutomation, title: "Allow…", enabled: extrasOn && s.chromeInstalled)]))
        // 5 Remote debugging (opt-in, security relevant)
        do {
            let why = "Optional. Lists every tab of every profile, even on other Spaces. Chrome asks you to approve each connection; while it is switched on, any program on this Mac can ask Chrome for the same access."
            let how = "Chrome's switch is chrome://inspect/#remote-debugging: tick “Allow remote debugging for this browser instance”, then press Connect here and allow ChromeScope in Chrome's prompt."
            var state = RowState.optionalOff, text = "Off", hint: String? = nil
            var btn: [ButtonVM] = []
            switch s.remoteDebugging {
            case .off:
                btn = [ButtonVM(kind: .openChromeSwitch, title: "Turn on…", enabled: extrasOn && s.chromeInstalled)]
            case .noPortFile:
                state = .active; text = "Waiting for Chrome's switch"; hint = how
                btn = [ButtonVM(kind: .openChromeSwitch, title: "Open Chrome's switch", prominent: true), ButtonVM(kind: .disableRD, title: "Turn off")]
            case .ready:
                state = .active; text = "Ready to connect"; hint = "Chrome shows a prompt for this connection; allow ChromeScope there."
                btn = [ButtonVM(kind: .connectRD, title: "Connect…", prominent: true), ButtonVM(kind: .disableRD, title: "Turn off")]
            case .connecting:
                state = .active; text = "Approve in Chrome…"; hint = "Look for Chrome's “Allow remote debugging?” prompt and allow it."
                btn = [ButtonVM(kind: .disableRD, title: "Cancel")]
            case .connected(let tabs, let profiles):
                state = .granted; text = "Connected: \(tabs) tab\(tabs == 1 ? "" : "s"), \(profiles) profile\(profiles == 1 ? "" : "s")"
            case .failed(let why):
                state = .warning; text = "Not connected"; hint = why + ". " + how
                btn = [ButtonVM(kind: .connectRD, title: "Try again", prominent: true), ButtonVM(kind: .disableRD, title: "Turn off")]
            }
            rows.append(RowVM(id: "remoteDebugging", title: "Remote debugging (Chrome)", why: why, required: false, state: state, statusText: text, hint: hint, buttons: btn))
        }
        // 6 Chrome
        rows.append(RowVM(id: "chrome", title: "Google Chrome", why: "ChromeScope lists Chrome's windows and opens new ones in a profile.", required: false,
                          state: s.chromeInstalled ? .granted : .warning,
                          statusText: s.chromeInstalled ? "Installed" : "Not found in Applications",
                          hint: nil, buttons: []))
        var title = "Set up ChromeScope", subtitle = "A few permissions make it work. You are asked for one at a time."
        var primary: ButtonVM? = nil, secondary: ButtonVM? = nil
        switch step {
        case .fullDiskAccess:
            subtitle = "First: Full Disk Access, so ChromeScope can read Chrome's profile list, sessions and history."
        case .accessibility:
            subtitle = "First: Accessibility, so windows can be grouped by profile and raised."
        case .screenRecording:
            subtitle = "Next: Screen Recording for previews. You can skip it and still get titles and switching."
            secondary = ButtonVM(kind: .skipPreviews, title: "Continue without previews")
        case .extras:
            title = "Almost there"
            subtitle = "Two optional extras. You can change both later from the menu."
            primary = ButtonVM(kind: .continueExtras, title: "Continue", prominent: true)
        case .allSet:
            title = "All set"
            subtitle = "ChromeScope is ready. Press Done and the panel opens."
            primary = ButtonVM(kind: .done, title: "Done", prominent: true)
        }
        for i in rows.indices { rows[i].detail = s.probes[rows[i].id] }
        return VM(step: step, title: title, subtitle: subtitle, rows: rows, primary: primary, secondary: secondary)
    }

    // MARK: test hooks

    /// "ax=1,sr=0,srusable=0,axusable=1,chrome=1,login=0,auto=0" for simulating permission states.
    static func parseFake(_ text: String) -> PermSnapshot {
        var s = PermSnapshot()
        for kv in text.split(separator: ",") {
            let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
            guard p.count == 2 else { continue }
            let v = p[1] == "1"
            switch p[0] {
            case "ax": s.accessibility = v
            case "axusable": s.accessibilityUsable = v
            case "sr": s.screenRecording = v
            case "srusable": s.screenRecordingUsable = v
            case "chrome": s.chromeInstalled = v
            case "login": s.launchAtLogin = v
            case "auto": s.automation = v
            case "rd":
                switch p[1] {
                case "nopf": s.remoteDebugging = .noPortFile
                case "ready": s.remoteDebugging = .ready
                case "connecting": s.remoteDebugging = .connecting
                case "connected": s.remoteDebugging = .connected(tabs: 26, profiles: 3)
                case "failed": s.remoteDebugging = .failed("Chrome refused or closed the connection")
                default: s.remoteDebugging = .off
                }
            default: break
            }
        }
        return s
    }
}
