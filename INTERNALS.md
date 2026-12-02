# ChromeScope internals

A menu bar utility for macOS 14+ (Apple Silicon) that shows every Google Chrome window on the Mac as a card with a preview, grouped by Chrome profile. Think of it as a small Mission Control just for Chrome. Click the icon (or press **⌃⌥⌘C**), pick a window, and that exact window comes to the front.

Written in Swift and AppKit, built with `swiftc` (no Xcode project). Screenshots below use mock data.

![Panel, dark](screenshots/panel-dark.png)
![Panel, light](screenshots/panel-light.png)

## Use

- **Click the menu bar icon**, or press **⌃⌥⌘C** (constant `hotKeyCode` / `hotKeyModifiers` in `Sources/Config.swift`). The panel opens on the display the pointer is on and, by default, uses the whole display (below the menu bar and Dock) over a dimmed, translucent backdrop. Esc or a click on the backdrop closes it.
- **Right-click** (or ctrl-click) the icon for the menu: Panel size (Full screen / Large / Compact), Preview size (Small / Medium / Large), Colour icon, Show tab URLs, Launch at login, Manage hidden previews, Show all previews, permission status, Quit.
- Keys: arrows or Tab / Shift-Tab move, **Return** opens the selected window, **Esc** clears the filter, then closes. **1-9** open the first nine windows (while the filter is empty). **Cmd-1..9** use the first nine profile chips (**Cmd-Option-n** opens a new window in that profile). Just start typing to filter by page title, profile name or app name. Other Cmd keys do nothing: the panel only selects, it never closes anything.
- Groups: one per Chrome profile (avatar colour and initial from Chrome's own profile list), "Incognito", "Apps" for Chrome app / PWA windows, and "Other windows" for windows whose profile could not be identified. Chrome Beta, Canary and Chromium are included if running. Groups are ordered by most recently used.
- Cards show the active tab title, an optional tab count, and "minimized" or "other Space" where relevant.

![Panel, dark](screenshots/panel-dark.png)
![Panel, light](screenshots/panel-light.png)

### Adaptive size

The cards scale to fill the display. With few windows they are large (up to the Preview size limit), with many they shrink to a minimum width and the panel scrolls. Small groups share a row, so a screen with 13 windows in six groups needs no scrolling. Previews are captured at the displayed pixel size (times the display's scale, 480 to 1800 px wide), so they are sharp when cards are big. The cache holds up to 160 MB of images.

![Large display](screenshots/panel-big.png)
![Few windows, large display](screenshots/panel-few-big.png)
![Many windows: minimum card size, scrolls; extra profiles in the +N chip](screenshots/panel-many.png)

### Profile chips

A row of chips at the top lists your Chrome profiles (name, colour and initial from Local State). Pinned profiles come first (the pin icon on a chip, or right-click, Pin / Unpin; pins persist), then the rest by how much you use them: every time you select a window of a profile or use its chip counts as one use, with a 14-day half-life so recent use wins. Only these counters are stored (`~/Library/Application Support/ChromeScope/usage.json`), no titles.

Click a chip to focus that profile's most recent window; if it has none, Chrome opens a new window in that profile (`/usr/bin/open -n -b com.google.Chrome --args --profile-directory=<dir>`, run with an argument array and only for directories listed in Local State). Option-click always opens a new window. If the row is too long for the panel the rest go into a **+N** menu.

### Chrome apps

Chrome app (PWA) windows show the app's own name and real icon on the card (name and icon come from the running app's bundle), with the window title as the second line. A window with an empty title falls back to the app name.

![Apps](screenshots/panel-apps.png)

### Hiding previews

Right-click a card, or use the eye button that appears on hover. **"Hide preview for this window only" is the default and affects exactly one window.** Hidden cards show the app icon (or the profile's initial) and are never captured at all (no ScreenCaptureKit call for them). Broader scopes are separate, explicit menu items, each saying how many open windows it would affect: "Hide previews for all windows of this site “mail” (2 open windows)", "Hide previews for this profile", "Hide previews for this app". "Manage hidden previews..." in the status menu lists every rule with its scope, how many open windows it matches, a Remove button and **Clear all**; "Show all previews" clears everything.

![Before: the old default hid every window of the same site and profile](screenshots/hide-before-old-default.png)
![After: only the chosen window is hidden](screenshots/hide-after-one-window.png)

How a window rule is identified:
- While the window is open: by its window id, so two windows can never collide. The rule follows the window when its title changes (navigation).
- Across relaunches: by a key made of browser, profile and the **full** normalised title (lower case, unread counts like "(12)" removed). While a window lives, its stored key is re-keyed to the current title, so after a relaunch the rule matches the title the window had last.
- If another open window has exactly the same key, a persistent rule would be ambiguous, so the rule is session-only and the menu says "Remembered for this session only: another window has the same title". A persisted rule is also ignored while two open windows share its key.
- Chrome apps use the app's bundle id; a profile rule uses browser + profile directory; a site rule uses profile + the last title segment after a separator (` - `, ` | `, ` · `).
- Rules written by older versions (they were all site-style and could hide several windows at once) are loaded as site rules, marked "Created by an older version" in Manage hidden previews, where you can remove them one by one or clear all.

![Filter](screenshots/panel-filter.png)

The status icon is a small cascade of windows whose title bars use muted versions of your profile colours (Menu: Colour icon off gives a monochrome template icon). Its position is remembered (`autosaveName`), so you can Command-drag it where you like.

![Icon on light and dark menu bars, colour and monochrome](screenshots/icon.png)

![Compact panel, medium previews](screenshots/panel-compact.png)

## How a window is matched to a profile

Tried on this machine (Chrome on macOS):

| Source | Has profile? |
|---|---|
| `CGWindowList` title (`kCGWindowName`) | No. Just the page title. |
| Chrome AppleScript (`windows`, `tabs`) | No profile property. |
| `--profile-directory` on the process command line | Per process, not per window. |
| **Accessibility title (`AXTitle`) of the window** | **Yes**: `<page title> - Google Chrome - <profile>` |

So the profile comes from the AX window title. The suffix is either the profile's name or, for signed-in profiles, `Given name (Profile name)`. ChromeScope reads only the profile names and avatar colours (plus the account's given name, which is how that suffix is built) from `~/Library/Application Support/Google/Chrome/Local State` (`profile.info_cache`), then matches the longest known name at the end of the title. That is unambiguous even when the page title itself contains " - ". Nothing else is read from that file, and no history, cookies, passwords or page content is touched.
The CG window id (`_AXUIElementGetWindow`) ties each AX window to the card, preview and raise action.

PWA windows are separate apps (`com.google.Chrome.app.<id>`) and are grouped as "Apps".

### Limits (honest list)

- **Needs Accessibility** to see profiles. Without it every window is under "Other windows".
- Windows on **other Spaces** are not returned by `kAXWindows`. ChromeScope finds most of them by probing AX element ids (the technique AltTab uses; it is private-API territory and can break in a future macOS). A window it still cannot reach is listed (the title comes from CGWindowList, which needs Screen Recording) but shows under "Other windows". On this Mac 2 of 9 windows were in that situation.
- Chrome windows opened with `--app` (not PWAs) look like normal windows and are not separated.
- If two profiles share a display name they cannot be told apart. A page title that ends with " - <some profile name>" in a profile that shows no suffix can be misattributed.
- Tab counts come from Chrome's AppleScript dictionary (titles and counts only) and are matched to windows by active tab title; identical titles are matched in order, so a count can be swapped between such windows. Off by default; enable in the menu (asks for Automation permission once).
- Raising a window on another Space, or a minimized one, relies on Accessibility (`AXRaise` + unminimize + activate) with an AppleScript fallback (needs Automation). Whether macOS then switches Space depends on your "When switching to an application, switch to a Space with open windows" setting.

## Tabs, closing, and memory

The header has a mode switch: **Windows | All tabs | Processes**.

### Tabs of one window
Each window card has a **Tabs (N)** pill (and a close button on hover). It opens that window's tabs as a list or a gallery (toggle remembered): title, site host when known, an "active" marker, pinned / audible / muted markers when Chrome reports them, and Chrome's memory figure per tab. Click a tab to switch to it (the tab is selected and its window raised); the checkbox, Space or Cmd-click select several; the **x** closes one tab. Esc or "Back to windows" returns.

![Tabs of one window, list](screenshots/tabs-window-list.png)
![Tabs of one window, gallery](screenshots/tabs-window-gallery.png)

### All tabs
Every tab of every Chrome window and profile in one scrollable list or gallery, with the filter (title, URL, profile), **Group** (profile / window / none) and **Sort** (memory, window order, title). It is drawn as one custom view, so only the visible rows are drawn and 500+ tabs stay smooth. The tab strips are re-read every 3 seconds while this view is open, off the main thread; nothing runs when the panel is closed.

![All tabs by memory](screenshots/tabs-all-list.png)
![All tabs, gallery, light](screenshots/tabs-all-gallery.png)

### Closing (safety first)
- A single tab: the x, or Delete / Backspace on the focused row (with an empty filter). No dialog; an **Undo** toast stays for 8 seconds (Undo, or Cmd-Z, raises that window and uses Chrome's own *Reopen Closed Tab*).
- Anything bigger always asks first, in a sheet that states exactly what closes (counts, a warning about unsaved forms and downloads), with the destructive button clearly labelled. **Return cancels**; confirming needs a click or Cmd-Return. The "..." menu has: Close selected, Close other tabs in this window, Close duplicate tabs, Close this window, Close all windows of a profile, and **Quit Chrome** (every running Chrome, Beta, Canary or Chromium).
- Nothing is forced. Tabs are closed by pressing Chrome's own tab close button, windows through the window's close button, and Chrome is quit with a normal quit request, so Chrome's unsaved-change prompts and "warn before quitting" still apply.

![Confirmation sheet](screenshots/confirm-sheet.png)
![Quit Chrome](screenshots/confirm-quit.png)
![Undo toast](screenshots/undo-toast.png)

### Memory: what is real and what is not
Probed on this machine (Chrome 157):
- **Per process (always available):** `proc_pid_rusage` physical footprint of every Chrome process, by type (browser, GPU, renderers, extensions, utility). Shown in the header and in the **Processes** view.
- **Per tab (available):** Chrome puts its own memory figure in the accessible name of each tab ("<title> - Memory usage - 115 MB", "High memory usage" above a threshold), the same number as its tab hover cards. ChromeScope reads that and strips it from the title. It is Chrome's number, not a measurement of ours; it can include memory shared with other tabs of the same site, and a tab without a figure simply shows none.
- **Not available:** mapping a renderer process to a tab (command lines carry no tab id; Chrome 136+ ignores `--remote-debugging-port` on the default profile; the `chrome.processes` API is Dev channel only). So the Processes view lists processes, not tabs, and says so.
- A window's memory is the sum of its tabs' figures; if some tabs have no figure it is shown as "≥ x" and never as a total. A window with no readable tab strip shows no number. If macOS returns no process memory at all, the header says "Memory: not available".

![Processes, identified](screenshots/processes.png)
![Processes before identifying](screenshots/processes-unidentified.png)

### Processes: which profile, window and tab?
Each row shows a type chip and the best name (tab title, extension name, site, "GPU process", "Network service"), a second line with `Profile · Window · Tab` when known (or why it is unknown), a profile chip in the profile's colour, a badge (**matched**, **probable**, **ambiguous**, **unknown**), and the pid on hover. Filter by name, profile or pid; **Group** by None / Profile / Window / Type, each group with its total. Click a tab row to jump to that tab; the x on a tab row closes only that tab (same rules as elsewhere). Processes are **never killed**.

How a process gets a name, in the order tried:
1. **Chrome's own Task Manager** (user-triggered: **Identify processes**). It already lists every process with names like "Tab: <title>", "Extension: <name>", "Subframe: <url>", "Utility: ...", and an optional Process ID column. ChromeScope presses Window > Task Manager through Accessibility, tries to show the Process ID column through the header's context menu (and switches it off again), reads the table, closes the window, and gives focus back to the app that had it. It never runs by itself. Rows with a Process ID are **matched** exactly; without that column rows are matched by name and memory and only marked **probable**. Tab rows are tied to a known tab, window and profile by exact (normalised) title: a title shared by several tabs is **ambiguous** and lists the candidates, never guessed. A process serving several tabs says so. The result is kept and its age shown (older than a minute is flagged). **Live status: untested.** Opening the Task Manager would have disturbed your screen during development, so this path was implemented and unit-tested against mock Task Manager tables (`TaskManagerTable.parse`, the matching and ambiguity logic) but never run against a real Task Manager. If Chrome's Task Manager turns out not to be readable through Accessibility, the button reports why and nothing else changes.
2. **Value matching** (automatic, local): a renderer process whose footprint is within a small tolerance of exactly one tab's Chrome memory figure (and vice versa) is shown as **probable**, with the numbers as the reason. On this Mac that identifies 4 of 42 renderer processes (15 tabs have a figure); the rest stay **unknown**, with a one-line explanation.
3. **Remote debugging (CDP):** checked on Chrome 157: the target info has only `targetId`, `type`, `title`, `url`, `browserContextId`, `attached` and `canAccessOpener`, and `SystemInfo.getProcessInfo` only `id`, `type` and `cpuTime`. There is no process id per target, so CDP cannot name processes; it is used for tab lists only.

![By type, light](screenshots/processes-by-type.png)

![Memory not available](screenshots/memory-unavailable.png)

The window grid has a **Sort** menu (Profile, Most recently used, Title, Memory high to low, Tab count), remembered.

### Where tab lists come from, coverage, and what each source can do

| Source | Needs | Covers | Gives |
|---|---|---|---|
| **Chrome's tab strip through Accessibility** (always) | Accessibility | every window of every profile that is visible to Accessibility: the current Space and minimized windows | titles, tab count, **Chrome's own per-tab memory figure**, order, active tab, pinned/audible/muted; select and close |
| **Chrome remote debugging** (CDP, optional, opt-in) | Chrome 144+ and one switch in Chrome | every page of every profile on **all Spaces** | titles, URLs, window ids and bounds; activate and close; no memory figure (JS heap only, labelled so), no tab order or active-tab flag |
| AppleScript (optional) | Automation | one profile only | URLs |

When both Accessibility and remote debugging see a window they are merged: remote debugging is the source of truth for the tab list, Accessibility supplies the memory figures, the tab order and the active tab. The header of the tab views says where the data came from ("from remote debugging + Accessibility"), and shows a **coverage line** per profile, for example `Personal: 23 tabs · Work: 3 tabs · Other windows: 2 windows not readable (other Space) — allow remote debugging in Chrome or switch Space · 2 app/popup windows without tabs`. A window whose tabs cannot be read is never silently dropped: it appears in All tabs as a row saying why, its card shows **Tabs ?**, and the **Refresh** button re-reads everything. Windows and All tabs use the same merged data, so their counts agree.


### Profile of a window
The profile comes from the window title suffix when it is there; but Chrome only adds it while several profiles have windows open. For every other window ChromeScope reads the **avatar button in the toolbar** (an Accessibility button labelled with the profile's display name, matched exactly against Local State; ambiguous names are not guessed). Windows with no toolbar (popups, app-style windows) and windows Accessibility cannot see stay under "Other windows" and the card says why ("profile: no toolbar: popup or app-style window", "profile: other Space: not visible to Accessibility"). With remote debugging connected, a window's profile is also learned from the browser context it belongs to (matched once through windows that do have a profile, then remembered).

### Windows on other Spaces: profile from session data
Accessibility cannot see windows on other Spaces, so their profile cannot come from the toolbar. For windows whose profile is still unknown, ChromeScope matches the window's title (from CGWindowList, needs Screen Recording) against the **titles of the open tabs** in each profile's session files. A single match sets the profile (the card says "profile via session data" and has a tooltip); several matches prefer the profile where that title is the selected tab of a window and otherwise are shown as **ambiguous** with the candidate profile names; no match keeps "not identified" with the precise reason. Results are cached per window and refreshed in the background (files are only re-read when they changed, at most every 15 seconds, never on the main thread).

Evidence levels, strongest first: (1) the current title of an open tab in the session files Chrome has open right now (found with `lsof` on Chrome's main process, falling back to the newest `Session_*` / `Tabs_*`), (2) any navigation title of an open tab in those files, (3) a title in the profile's older session files (weak, shown as "via older session data (weak)" because it may belong to a closed tab). Old session files are parsed one Session_/Tabs_ pair at a time (tab ids restart in every session), and tabs that were closed in an old session still count as weak evidence. Profiles that are not loaded in this Chrome (no session file open) are eliminated first, since they cannot own a window. Two profiles at the same level give an ambiguous list. `ChromeScope --debug-session [--titles]` prints, per profile, which files were used and how many tabs and titles they hold, and the candidates for each unresolved window.

Exactly what is read, in the open: for each profile listed in Local State, the newest `Sessions/Session_*` and `Sessions/Tabs_*` file (older layouts: `Current Session`, `Current Tabs`). Each file is **copied** to a temporary file (Chrome keeps it open), parsed in memory, and the copy is deleted immediately. From it only the current title of each open tab is kept, as normalised strings in memory. URLs are skipped by length and never turned into a value; page state, history, cookies, passwords and form data are not touched. Nothing is written to disk, logged or sent anywhere, and the files are never modified. It can be switched off in the status menu ("Identify other-Space windows from Chrome session data", on by default).

Limits and honesty:
- The parser was validated against a session file written by a throwaway headless Chrome (`scripts/session-format-test.sh`): the layout (header, commands, navigation pickle with tab id, index, URL, title) matches. In that headless profile Chrome had stored **empty titles**, so title matching itself could not be proven end to end there; synthetic files (`Tests/Tests.swift`) cover the parsing and matching rules.
- It has **not been run against the real profiles** during development. A session file is written a few seconds after a change, so a window whose title changed very recently may be "not found".
- Windows without a title (no Screen Recording), generic titles such as "New Tab", private windows and app windows are not matched.

**Why the app can disagree with the command line.** Run from a terminal, `ChromeScope --list` inherits the terminal's access to other apps' data. The installed app does not: on this Mac macOS refuses it Chrome's `Local State` (error 257, no permission), so it parsed 0 profiles and showed every window as "Other windows" while the CLI resolved 5 of 6. The panel now shows a banner and Setup has a row "Chrome's profile data" with a button to Privacy & Security > Full Disk Access; allow ChromeScope there and restart it. `kill -USR1 <pid>` makes the running app write `state-dump.txt` (ids and profile names only) with its own view of Accessibility, Local State and the window list.

**While the screen is locked** (or at the login window) Accessibility returns no usable windows at all and capture returns nothing, so every window looks like it is on another Space. ChromeScope detects this (`CGSSessionScreenIsLocked`), says "screen is locked: Accessibility cannot read windows" instead of guessing, and never lets a read made in that state replace what it learned earlier. What it learns while you use the Mac is kept per window (pid and window id) in `window-profiles.json`; Space changes, app activation, wake and unlock each trigger a cheap pass that lets newly readable windows fill that cache. Incognito and Guest windows are recognised from the avatar button. Windows still unplaced show the profiles loaded in Chrome as candidates ("Personal or Work").

### Chrome remote debugging (optional, opt-in, security relevant)
Researched for Chrome 144+ (this Mac has 157.0.8103.80):
- The old route, `--remote-debugging-port` on the default profile, is ignored since Chrome 136 on purpose.
- The newer route is Chrome's own switch: `chrome://inspect/#remote-debugging` > "Allow remote debugging for this browser instance". Chrome then writes `DevToolsActivePort` (a port and the browser websocket path) into the user-data directory and **asks for approval for every WebSocket connection**; the HTTP discovery endpoints answer 404, so clients read that file. Chrome's documentation says the permission must be given at the beginning of every new browser session, and shows a "controlled by automated test software" banner while it is on. Sharing one approved connection between several programs is deliberately discouraged by the Chrome team.
- ChromeScope never flips that switch and never connects on its own. In Setup, "Remote debugging (Chrome)" has a **Turn on...** button that opens `chrome://inspect/#remote-debugging` in Chrome (`open -a "Google Chrome" ...`, only when pressed). After you tick Chrome's checkbox, the row shows **Connect...**; pressing it opens one connection and Chrome shows its prompt. If Chrome is restarted or the connection drops, ChromeScope does not retry by itself: a banner in the panel and the status menu offer Connect again (one prompt per press).
- Honest security note, also shown in Setup: while Chrome's switch is on, any program on this Mac can ask Chrome for the same access (Chrome asks you each time, but a prompt is easy to approve). Leave it off if you do not need tabs on other Spaces. Only page titles, URLs and window bounds are requested; no page is attached to except for the optional JS heap figure, and no script is run in any page.
- What it exposes (verified against a throwaway headless Chrome with a temporary user-data directory, `scripts/cdp-test.sh`, never your browser): `Target.getTargets` lists the pages of every browser context with `browserContextId`; `Browser.getWindowForTarget` gives window id and bounds (used to match windows to the ones Accessibility knows); `Target.activateTarget` and `Target.closeTarget` activate and close exactly one page; `Runtime.getHeapUsage` (after attaching) gives the **JS heap only**, shown as "JS heap" and never as the tab's memory; `SystemInfo.getProcessInfo` returns only pid, type and CPU time, so there is still no process-to-tab mapping. The second-regular-profile case could not be tested headless (a second profile cannot be opened in a headless instance, and a visible Chrome would have disturbed the screen); separate browser contexts stand in for it, and the profile of a context is learned through matched windows.
- No browser-side extension is used: a companion extension was designed as the fallback and not built, because this route is viable.

### Why not root or other OS tricks?
Root does not help. Chrome is signed with the hardened runtime (`flags=0x12a00(kill,restrict,library-validation,runtime)`), has no `get-task-allow` entitlement, and System Integrity Protection is on, so `task_for_pid` and memory reads of Chrome's processes are refused even for root unless SIP is disabled or a private Apple entitlement is held ([HackTricks: macOS AMFI](https://hacktricks.wiki/en/macos-hardening/macos-security-and-privilege-escalation/macos-security-protections/macos-amfi-applemobilefileintegrity.html), [get-task-allow analysis](https://afine.com/to-allow-or-not-to-get-task-allow-that-is-the-question)). The missing windows on other Spaces are not a permission problem either: Accessibility simply does not expose them. Chrome also keeps session files on disk, but those and the profile databases (history, cookies, ...) are browsing data and are deliberately never read by ChromeScope.

### Other limits
- URLs are not in the tab strip. Chrome's AppleScript has them but only for one profile on this machine; with remote debugging connected they are available for all profiles. Without URLs "Close duplicate tabs" is disabled and nothing is guessed from titles.
- No favicons (Chrome's Favicons database is left alone; the gallery uses a coloured letter badge) and no tab thumbnails (Chrome offers none).
- Closing through remote debugging uses `Target.closeTarget`. Whether Chrome shows its beforeunload prompt for it was not verified; closing through the tab strip uses Chrome's own close button.
- Undo restores the last closed tab: through remote debugging it reopens the URL in the same profile (a new tab, not its history); through Accessibility it uses Chrome's *Reopen Closed Tab* menu item.

## Recently closed, Most visited, History

Three more tabs in the header (switch them off in the status menu: "History features"; on by default).

- **Closed**: tabs closed in each profile's current session (and tabs of windows that were closed), newest first, with title, site, a profile chip and "closed 5 min ago". Source: the live `Session_*` / `Tabs_*` files (the closed flag and close time in them). Click a row to reopen it in its own profile, the copy button (or Cmd-C) copies the URL.
- **Most visited**: the top 100 pages from Chrome's History (`urls`, `visits`), with a count per row. Time range: Today / 7 days / 30 days / All time (all time uses Chrome's stored counters and typed counts; ranges count rows in `visits`). **By visits** or **By time spent** (`visit_duration`), **By page** or **By site** (counts add up per host), profile filter, search.
- **History**: the latest 100 visits, newest first, with Older / Newer paging (keyset on the visit time, so it stays fast with big databases), **Go to...** (newest, yesterday, a week, a month, 3 months, a year ago), profile filter and search over the page shown. Subframe loads (ads, embeds) and hidden URLs are left out.

![Most visited](screenshots/most-visited.png)
![History](screenshots/history.png)
![Recently closed](screenshots/closed.png)

**What is read, exactly.** For each profile in Local State, a **copy** of `History` (and `History-wal`) in a temporary folder; the copy is opened with SQLite, queried, and deleted right away. The original is never opened or modified (a test asserts this). Session files are read the same way (copy, parse in memory, delete); URLs are kept only for the Recently closed view. Everything stays on this Mac: nothing is uploaded, logged, or written to disk by ChromeScope (results are cached in memory, keyed by the files' modification times). Reading Chrome's data needs the same access as profile names: if macOS blocks it, the views say so and point to Full Disk Access (Setup, "Chrome's profile data"). Rows open through `/usr/bin/open -n -b com.google.Chrome --args --profile-directory=<dir> <url>` (argument array; only http, https, file and chrome URLs).

Not done: favicons (letter tiles by site instead), and the History view searches only the page shown. The views were built against a synthetic History database in tests and mock data in renders; they have not been run against your real profiles by me.

## First run and permissions (onboarding)

At launch ChromeScope shows a small setup window whenever a required permission is missing (and always on the very first run). You can reopen it any time from the status menu: **Setup / Check permissions...**. It walks through the steps one at a time, so the system prompts appear from the step you are on, never all at once. Each row has a one-line reason and turns into a green check as soon as it works; the window polls once a second, so nothing needs refreshing.

0. **Full Disk Access** (required, first): everything reads Chrome's profile list, sessions and history, and macOS has no prompt API for it. The row explains why, one button opens Privacy & Security > Full Disk Access, the window polls a real probe (reads Chrome's `Local State` and lists its folder) and goes green when it works; if it stays blocked after you switched it on, it offers **Restart ChromeScope** (the grant applies to a freshly started app) and the remove-and-add-again fix, and resumes where you were after the restart. Setup also appears at launch, and when the panel opens, whenever this or Accessibility fails later (for example after an upgrade).
1. **Accessibility** (required): profile grouping and raising windows. The prompt is shown automatically when this step is reached; the button shows it again and opens the exact Settings pane.
2. **Screen Recording** (required for previews): same pattern. **Continue without previews** is allowed; cards then show icons.
3. **Launch at login** and 4. **Tab URLs** (Automation): optional, off by default.
5. **Google Chrome** installed: a check, not a blocker.

![Step 1: Accessibility](screenshots/onboarding-1-accessibility.png)
![Step 2: Screen Recording, with the restart option](screenshots/onboarding-4-restart.png)
![Optional extras](screenshots/onboarding-5-extras.png)
![All set](screenshots/onboarding-6-all-set.png)

**Restarts.** macOS often applies Screen Recording (and sometimes Accessibility) only to a freshly started process. When you have asked for a permission and it is still red after a few seconds, or the system says it is granted but a real ScreenCaptureKit query finds nothing (or the Accessibility API still refuses), the row offers **Restart ChromeScope**. Before relaunching, the progress is written to preferences (`onboardingState`; a readable copy in `onboardingStep` and `awaitingRestart`). The new process starts through a short detached `/bin/sh -c 'sleep 1; /usr/bin/open -n "$0"' <bundle path>` (argument array, no string interpolation), then the old one quits. The relaunched app reopens the setup window on the right step with the permission already green. When all required steps are satisfied it shows **All set**; **Done** opens the panel once. After that onboarding never appears again unless a required permission regresses.

![A permission that needs a restart or a stale entry](screenshots/onboarding-2-accessibility-stuck.png)

**Stale or regressed permissions.** If an old ChromeScope entry is switched on but does not work (for example after an ad-hoc signed build), the row says so and explains the fix: select the entry, press **-** to remove it, add ChromeScope again with **+**; **Open Settings** goes straight to the pane. If Accessibility is later switched off, opening the panel (or relaunching) brings the setup window back; a lost Screen Recording permission only shows the card in the panel. Moving or reinstalling the app keeps working because the signature's designated requirement is stable (see below).

**Probes.** Every row shows the exact result of a functional probe in a detail line, not just an API flag: Full Disk Access reads `Local State` and lists Chrome's folder (error 257 / EPERM = missing); Accessibility reads Chrome's `AXRole`; Screen Recording lists windows through ScreenCaptureKit; Automation calls `AEDeterminePermissionToAutomateTarget`; the login item reads `SMAppService`. The hotkey uses Carbon `RegisterEventHotKey`, which needs no permission (no Input Monitoring), and notifications are not used. `ChromeScope --permissions` prints all probes including a real 64 px window capture; run from a terminal it reports the terminal's access, so the installed app's own results are in its state dump (`kill -USR1 <pid>`, then `~/Library/Application Support/ChromeScope/state-dump.txt`).

Test hooks (development only): `CHROMESCOPE_ONBOARDING=force|skip` forces or suppresses the window at launch, `CHROMESCOPE_FAKE_PERMS="ax=1,sr=0,srusable=0,axusable=1,chrome=1,login=0,auto=0"` simulates permission states (and disables real prompts), `CHROMESCOPE_NO_PROMPTS=1` disables the system prompts only.

## Permissions

| Permission | Why | Without it |
|---|---|---|
| Accessibility | profile detection, minimized state, exact-window raise | one flat "Chrome windows" group and an always-visible card that opens the setup window; raising falls back to AppleScript |
| Screen Recording | window previews (ScreenCaptureKit, one window at a time) | cards show the icon and title |
| Automation (Chrome) | optional tab URLs, raise fallback | no tab URLs |
| Full Disk Access (Chrome's data) | profile names and groups, session titles, history | the panel shows an "Other windows" group and a banner explaining it |
| Chrome remote debugging | optional: tabs of every profile and Space | tabs of windows on other Spaces are listed as not readable |

The app is signed with the Apple Development identity (`build.sh` / `install.sh`), whose designated requirement is `identifier + certificate`, not a code hash, so grants given to one build keep applying to the next install. Grant them to the installed `/Applications/ChromeScope.app`, not to the terminal that ran a dev build.

![Accessibility card](screenshots/panel-accessibility.png)
![Screen Recording card](screenshots/panel-no-permission.png)

Previews are captured when the panel opens (up to six in parallel), kept in an in-memory cache of at most 160 MB (15 minutes), and shown instantly on the next open while fresh ones load. Minimized windows and windows on other Spaces often capture fine, but some come back blank; those cards fall back to the app icon.

## Performance

No timers and no background work while the panel is closed. On open: cached listing paints first (a quick synchronous CGWindowList read the first time), then a background refresh and preview capture. It handles 50+ windows (cards are single custom-drawn views). Window listing is a CGWindowList read plus Accessibility reads with short timeouts..

## Build, test, install

```
./scripts/test.sh        # unit tests for the pure logic (Sources/Models.swift)
./build.sh               # build/ChromeScope.app, signed with the Apple Development identity if present, else ad-hoc
./install.sh             # build, back up an existing /Applications/ChromeScope.app to ~/Backups, install
./install.sh --launch    # same, then launch
```

Signing with a stable identity keeps the Screen Recording and Accessibility grants across reinstalls.

Developer commands (none of them raise or click anything):

```
ChromeScope --list [--titles]   # what the panel would list, counts per profile
ChromeScope --previews          # also capture previews and report success counts
ChromeScope --render DIR        # offscreen PNGs with mock data
```

## Layout

- `Sources/Models.swift`, `Sources/Stores.swift` pure logic: profile metadata parsing, title parsing, grouping, filtering, adaptive grid layout, keyboard navigation, profile usage and pins, hidden-preview rules and keys, JSON persistence (tested in `Tests/Tests.swift`)
- `Sources/Onboarding.swift` pure onboarding state machine and view model (tested); `OnboardingUI.swift` the setup window, permission probing, restart
- `Manage.swift` the hidden-previews list window
- `WindowSource.swift` CGWindowList + Accessibility listing, `Capture.swift` previews, `Focus.swift` raising
- `Panel.swift` the overlay UI, `IconRenderer.swift` the status icon, `App.swift` status item and menu, `Hotkey.swift` Carbon hotkey
- `Render.swift` mock-data rendering
