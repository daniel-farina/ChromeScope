import AppKit

let args = Array(CommandLine.arguments.dropFirst())
if args.contains("--help") || args.contains("-h") { print(CLI.help); exit(0) }
if args.contains("--list") || args.contains("--previews") {
    _ = NSApplication.shared
    CLI.list(titles: args.contains("--titles"), previews: args.contains("--previews"))
}
if let i = args.firstIndex(of: "--debug-session") { _ = NSApplication.shared; CLI.debugSession(titles: Array(args[(i + 1)...]).filter { !$0.hasPrefix("--") }, showTitles: args.contains("--titles")) }
if args.contains("--permissions") { _ = NSApplication.shared; CLI.permissions() }
if args.contains("--tabs") { _ = NSApplication.shared; CLI.tabs() }
if let i = args.firstIndex(of: "--render") {
    guard args.count > i + 1 else { print("--render needs a directory"); exit(2) }
    _ = NSApplication.shared
    Render.run(dir: args[i + 1])
    exit(0)
}
if !args.isEmpty { print("unknown option \(args[0])\n\n\(CLI.help)"); exit(2) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
