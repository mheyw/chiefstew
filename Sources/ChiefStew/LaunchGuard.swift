import AppKit
import Foundation

/// Checks run before the app starts anything, so a stray launch never becomes a second menu-bar
/// copy: one watching the same repos would double every notification.
enum LaunchGuard {
    static func run() {
        handleArguments(Array(CommandLine.arguments.dropFirst()))
        exitIfAlreadyRunning()
    }

    /// This binary is the menu-bar app, not the CLI: someone running it with `--help` (an agent
    /// looking for options, say) wants the CLI. Single-dash arguments are left alone: AppKit and
    /// macOS pass those (`-NSDocumentRevisionsDebugMode`, `-psn_…`).
    static func handleArguments(_ args: [String]) {
        guard let arg = args.first(where: { $0.hasPrefix("--") || $0 == "-h" || $0 == "help" }) else { return }
        let cli = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/chiefstew").path
        let help = """
            This is Chief Stew's menu-bar app; it takes no arguments. The command-line tool is
            \(cli)
            (run it with --help). The app is started by macOS at login, or with: open -a "Chief Stew"
            """
        if ["--help", "-h", "help"].contains(arg) {
            print(help)
            exit(0)
        }
        FileHandle.standardError.write(Data("✗ unknown argument \(arg)\n\(help)\n".utf8))
        exit(64)
    }

    /// One copy at a time. Waits up to 2 s for another copy to finish quitting (an update or the
    /// demo quits the old copy, then starts the new one straight away) before giving up.
    static func exitIfAlreadyRunning() {
        // A bare `swift run` binary has no bundle ID: nothing to compare.
        guard let id = Bundle.main.bundleIdentifier else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        func others() -> [NSRunningApplication] {
            NSRunningApplication.runningApplications(withBundleIdentifier: id).filter {
                $0.processIdentifier != me && !$0.isTerminated && kill($0.processIdentifier, 0) == 0
            }
        }
        for _ in 0..<20 {
            if others().isEmpty { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard let other = others().first else { return }
        FileHandle.standardError.write(Data("Chief Stew is already running (pid \(other.processIdentifier)); this copy quits.\n".utf8))
        exit(0)
    }
}
